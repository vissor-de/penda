// Liquid simulation: forces, vorticity, pressure projection and advection.
// Solver structure after WebGL-Fluid-Simulation by Pavel Dobryakov (MIT), as in prototype-web.
//
// Velocity grid layout (staggered, MAC): texel (i, j) stores
//   .x  the x velocity on the cell's left face, at (i, j + 0.5)
//   .y  the y velocity on the cell's top face,  at (i + 0.5, j)
// in sim texels per second, with rows running top to bottom (+y is down the screen).
// The faces on the walls of the container are always zero (free-slip closed box): the left and top
// wall faces are stored and kept at zero, the right and bottom wall faces are implied.

#include <metal_stdlib>
using namespace metal;

// Must match ShaderTypes.swift.
struct SimParams {
    float dt;
    float vorticity;
    float velocityFade;
    float inkFade;
    float jacobiWeight;
    float pressureScale;
    uint splatCount;
    uint step;         // steps since the start, for the ink fade's dithered rounding
};

struct Splat {
    float2 position;   // canvas 0...1, origin top left
    float radius;      // fraction of the canvas short side
    uint kind;
    float4 value;
};

// Must match ShaderTypes.swift.
struct ForceParams {
    float4 weights;        // per slot: weight × gravityScale × dt × gridScale
    float driftTime;       // simulation time × driftSpeed
    float driftStrength;   // drift speed scale, sim texels per second (see FluidSimulation.forceParams)
    float driftFrequency;  // noise features per canvas short side (material driftScale)
    uint flags;            // bit 0 drift, bit 1 buoyancy
};

// Must match ShaderTypes.swift.
struct SpreadParams {
    float4 alpha;          // per slot, in half-resolution texels squared; 0 = this slot does not spread
    float omega;           // over-relaxation
    float padding0;
    float padding1;
    float padding2;
};

constant uint SplatForce = 0;
constant uint SplatVortex = 1;
// Kinds 2 (ink, Gaussian) and 3 (ink disc) go to splatInk, one dispatch each.
constant uint SplatInkDisc = 3;
constant uint SplatDrag = 5;
// Oil on water (step 3.41): an oil drop, filled to an oil fraction of 1 (see splatInk).
constant uint SplatOilDisc = 9;
// Step OL1: an oil drop whose colour replaces the oil's under it (see splatInk).
constant uint SplatOilLens = 10;
// Splats are applied out to this many radii (must match FluidSimulation.splatReach).
constant float SplatReach = 3.5f;

using FieldIn = texture2d<float, access::read>;
using FieldOut = texture2d<float, access::write>;

// Step D1 (docs/16 section 6): the ink field carries absorbance and weight instead of four slot
// densities: rgb = sum of K × a, a = sum of w × a. Off (the default): exactly the slot kernels.
constant bool InkCarriedConstant [[function_constant(20)]];
constant bool InkCarried = is_function_constant_defined(InkCarriedConstant) ? InkCarriedConstant : false;
// Step C5d: oil on water carries colour too (rgb = Σ K φ, a = φ, set with InkCarried). Its balance
// holds each channel's total, as slots do (one scale from a let the advection's rounding move the
// oil's overall colour); a drop of oil fills up to its amount, a.
constant bool InkOilCarriedConstant [[function_constant(21)]];
constant bool InkOilCarried = is_function_constant_defined(InkOilCarriedConstant) ? InkOilCarriedConstant : false;

// MARK: - Half-float storage

// Ink is stored as half floats. Writing a float to a half-float texture truncates toward zero on
// this GPU, which removes a little ink on every write; converting first rounds to the nearest half.
static float4 roundedToHalf(float4 value)
{
    return float4(half4(value));
}

// A per-step ink fade is far smaller than half the spacing of half floats (Honey: 1.7e-5 of the
// value, a half step is 2.4e-4 to 4.9e-4), so rounding to the nearest half undoes it and still ink
// never fades; where ink moves it acts only when rounding happens to fall its way. With a fade,
// ink rounds up or down at random, with the chance of rounding up equal to how far the value lies
// towards the half above: on average the stored ink is exactly the faded value.
static float hashUnit(uint2 p, uint step, uint channel)
{
    uint h = p.x * 0x8da6b343u ^ p.y * 0xd8163841u ^ step * 0xcb1ab31fu ^ channel * 0x165667b1u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return float(h >> 8) * (1.0f / 16777216.0f);
}

static float ditheredHalf(float value, float random)
{
    half nearest = half(value);
    float stored = float(nearest);
    if (stored == value || !isfinite(stored)) {
        return stored;
    }
    // The neighbouring half on the other side of the value.
    half other = nextafter(nearest, stored < value ? half(INFINITY) : half(-INFINITY));
    float low = min(stored, float(other)), high = max(stored, float(other));
    return random < (value - low) / (high - low) ? high : low;
}

// Ink written after the fade: dithered when there is a fade, else rounded to the nearest half.
static float4 fadedInk(float4 ink, constant SimParams &params, uint2 gid)
{
    float4 faded = ink / (1.0f + params.inkFade * params.dt);
    // Carried colour (step D1) dithers without a fade too: rounding to the nearest half undoes a
    // slow flow's small changes in some channels and not others (by where each value lies within
    // its binade), which turns the ink's hue; dithered rounding is right on average in each.
    if (params.inkFade == 0.0f && !InkCarried) {
        return roundedToHalf(faded);
    }
    if (InkCarried) {
        // One random number for the texel's four channels: they round up and down together.
        float random = hashUnit(gid, params.step, 0);
        return float4(ditheredHalf(faded.x, random), ditheredHalf(faded.y, random),
                      ditheredHalf(faded.z, random), ditheredHalf(faded.w, random));
    }
    return float4(ditheredHalf(faded.x, hashUnit(gid, params.step, 0)),
                  ditheredHalf(faded.y, hashUnit(gid, params.step, 1)),
                  ditheredHalf(faded.z, hashUnit(gid, params.step, 2)),
                  ditheredHalf(faded.w, hashUnit(gid, params.step, 3)));
}

// MARK: - Staggered velocity access

struct SimGrid {
    int w;
    int h;
};

static SimGrid gridOf(FieldIn field)
{
    return SimGrid { int(field.get_width()), int(field.get_height()) };
}

static bool outside(uint2 gid, FieldOut out)
{
    return gid.x >= out.get_width() || gid.y >= out.get_height();
}

// x velocity on the left face of cell (i, j). Wall faces are zero; beyond the top and bottom
// rows the nearest row is used (free slip).
static float faceU(FieldIn velocity, SimGrid g, int i, int j)
{
    if (i <= 0 || i >= g.w) {
        return 0.0f;
    }
    return velocity.read(uint2(i, clamp(j, 0, g.h - 1))).x;
}

// y velocity on the top face of cell (i, j).
static float faceV(FieldIn velocity, SimGrid g, int i, int j)
{
    if (j <= 0 || j >= g.h) {
        return 0.0f;
    }
    return velocity.read(uint2(clamp(i, 0, g.w - 1), j)).y;
}

static float bilerp(float a, float b, float c, float d, float2 f)
{
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// x velocity anywhere, bilinear between the x faces. `p` is in sim texels from the top-left corner.
static float sampleU(FieldIn velocity, SimGrid g, float2 p)
{
    float2 q = p - float2(0.0f, 0.5f);
    float2 b = floor(q);
    int i = int(b.x);
    int j = int(b.y);
    return bilerp(faceU(velocity, g, i, j), faceU(velocity, g, i + 1, j),
                  faceU(velocity, g, i, j + 1), faceU(velocity, g, i + 1, j + 1), q - b);
}

// y velocity anywhere, bilinear between the y faces.
static float sampleV(FieldIn velocity, SimGrid g, float2 p)
{
    float2 q = p - float2(0.5f, 0.0f);
    float2 b = floor(q);
    int i = int(b.x);
    int j = int(b.y);
    return bilerp(faceV(velocity, g, i, j), faceV(velocity, g, i + 1, j),
                  faceV(velocity, g, i, j + 1), faceV(velocity, g, i + 1, j + 1), q - b);
}

static float2 velocityAt(FieldIn velocity, SimGrid g, float2 p)
{
    return float2(sampleU(velocity, g, p), sampleV(velocity, g, p));
}

// Velocity at the centre of a cell, with the cell index clamped to the grid.
static float2 cellVelocity(FieldIn velocity, SimGrid g, int i, int j)
{
    i = clamp(i, 0, g.w - 1);
    j = clamp(j, 0, g.h - 1);
    return 0.5f * float2(faceU(velocity, g, i, j) + faceU(velocity, g, i + 1, j),
                         faceV(velocity, g, i, j) + faceV(velocity, g, i, j + 1));
}

static float readClamped(FieldIn field, SimGrid g, int i, int j)
{
    return field.read(uint2(clamp(i, 0, g.w - 1), clamp(j, 0, g.h - 1))).x;
}

// MARK: - Clear

kernel void clearField(texture2d<float, access::write> field [[texture(0)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= field.get_width() || gid.y >= field.get_height()) {
        return;
    }
    field.write(float4(0.0f), gid);
}

// MARK: - Splats

// A splat's contribution to velocity at point p (sim texels from the top-left corner).
static float2 splatVelocityAt(Splat s, float2 p, SimGrid g)
{
    float shortSide = float(min(g.w, g.h));
    float2 d = (p - s.position * float2(g.w, g.h)) / shortSide;
    float r2 = s.radius * s.radius;
    float falloff = exp(-dot(d, d) / r2);
    if (s.kind == SplatForce) {
        return s.value.xy * falloff;
    }
    if (s.kind == SplatVortex) {
        // Counter-clockwise on screen for positive strength (+y is down).
        return s.value.x * float2(d.y, -d.x) / s.radius * falloff;
    }
    return float2(0.0f);
}

kernel void splatVelocity(FieldIn velocityIn [[texture(0)]],
                          FieldOut velocityOut [[texture(1)]],
                          device const Splat *splats [[buffer(0)]],
                          constant SimParams &params [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    float shortSide = float(min(g.w, g.h));
    float2 v = velocityIn.read(gid).xy;
    float2 uFace = float2(gid) + float2(0.0f, 0.5f);
    float2 vFace = float2(gid) + float2(0.5f, 0.0f);
    float2 centre = float2(gid) + 0.5f;
    for (uint n = 0; n < params.splatCount; ++n) {
        Splat s = splats[n];
        // Beyond 3.5 radii the falloff is below 1e-5: skip it.
        float reach = SplatReach * s.radius * shortSide + 1.0f;
        if (distance_squared(centre, s.position * float2(g.w, g.h)) > reach * reach) {
            continue;
        }
        v.x += splatVelocityAt(s, uFace, g).x;
        v.y += splatVelocityAt(s, vFace, g).y;
    }
    if (gid.x == 0) { v.x = 0.0f; }
    if (gid.y == 0) { v.y = 0.0f; }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// splatVelocity with drag splats (kind 5), for materials whose finger carries the liquid
// (stirDrag > 0). A separate kernel, so splatVelocity, and Water, stay exactly as they were.
kernel void splatVelocityDrag(FieldIn velocityIn [[texture(0)]],
                          FieldOut velocityOut [[texture(1)]],
                          device const Splat *splats [[buffer(0)]],
                          constant SimParams &params [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    float shortSide = float(min(g.w, g.h));
    float2 v = velocityIn.read(gid).xy;
    float2 uFace = float2(gid) + float2(0.0f, 0.5f);
    float2 vFace = float2(gid) + float2(0.5f, 0.0f);
    float2 centre = float2(gid) + 0.5f;
    for (uint n = 0; n < params.splatCount; ++n) {
        Splat s = splats[n];
        // Beyond 3.5 radii the falloff is below 1e-5: skip it.
        float reach = SplatReach * s.radius * shortSide + 1.0f;
        if (distance_squared(centre, s.position * float2(g.w, g.h)) > reach * reach) {
            continue;
        }
        if (s.kind == SplatDrag) {
            // Toward the finger's velocity, by value.z × the falloff at each face.
            float2 du = (uFace - s.position * float2(g.w, g.h)) / shortSide;
            float2 dv = (vFace - s.position * float2(g.w, g.h)) / shortSide;
            float r2 = s.radius * s.radius;
            v.x = mix(v.x, s.value.x, s.value.z * exp(-dot(du, du) / r2));
            v.y = mix(v.y, s.value.y, s.value.z * exp(-dot(dv, dv) / r2));
            continue;
        }
        v.x += splatVelocityAt(s, uFace, g).x;
        v.y += splatVelocityAt(s, vFace, g).y;
    }
    if (gid.x == 0) { v.x = 0.0f; }
    if (gid.y == 0) { v.y = 0.0f; }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// Adds one ink splat in place, over the splat's own bounding box starting at `origin`.
kernel void splatInk(texture2d<float, access::read_write> ink [[texture(0)]],
                     device const Splat &s [[buffer(0)]],
                     constant uint2 &origin [[buffer(1)]],
                     constant uint &seed [[buffer(2)]],
                     uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= ink.get_width() || texel.y >= ink.get_height()) {
        return;
    }
    float2 size = float2(ink.get_width(), ink.get_height());
    float shortSide = min(size.x, size.y);
    float2 d = (float2(texel) + 0.5f - s.position * size) / shortSide;
    if (s.kind == SplatOilLens) {
        // As SplatOilDisc for the amount (filled to the disc's cover, never past it); the colour per
        // unit of oil becomes the drop's over the disc, so a drop of another colour inside a body is
        // its own lens, and over oil of its own colour nothing changes.
        float cover = saturate(0.5f + 0.5f * (s.radius - length(d)) * shortSide);
        if (cover <= 0.0f) {
            return;
        }
        float4 here = ink.read(texel);
        float amount = InkOilCarried ? here.w : here.x + here.y + here.z + here.w;
        float4 own = amount > 1e-4f ? here / amount : s.value;
        ink.write(roundedToHalf(mix(own, s.value, cover) * max(amount, cover)), texel);
        return;
    }
    if (s.kind == SplatOilDisc) {
        // Oil fills the disc up to a fraction of 1: only what is missing is added, in the drop's slot.
        float cover = saturate(0.5f + 0.5f * (s.radius - length(d)) * shortSide);
        float4 here = ink.read(texel);
        float missing = max(cover - (InkOilCarried ? here.w : here.x + here.y + here.z + here.w), 0.0f);
        if (missing > 0.0f) {
            ink.write(roundedToHalf(here + s.value * missing), texel);
        }
        return;
    }
    float profile = s.kind == SplatInkDisc
        ? 1.0f - smoothstep(0.75f * s.radius, s.radius, length(d))
        : exp(-dot(d, d) / (s.radius * s.radius));
    float4 added = s.value * profile;
    if (InkCarried) {
        // Carried colour (step D1): rounded with advection's dither (see fadedInk), not truncated
        // (see roundedToHalf), so every channel keeps its share and the ink its hue.
        float4 sum = ink.read(texel) + added;
        ink.write(float4(ditheredHalf(sum.x, hashUnit(texel, seed, 0)), ditheredHalf(sum.y, hashUnit(texel, seed, 1)),
                         ditheredHalf(sum.z, hashUnit(texel, seed, 2)), ditheredHalf(sum.w, hashUnit(texel, seed, 3))), texel);
        return;
    }
    ink.write(ink.read(texel) + added, texel);
}

// MARK: - Vorticity

// Curl at cell centres: dv/dx - du/dy.
kernel void computeCurl(FieldIn velocity [[texture(0)]],
                 FieldOut curlOut [[texture(1)]],
                 uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, curlOut)) {
        return;
    }
    SimGrid g = gridOf(velocity);
    int i = int(gid.x);
    int j = int(gid.y);
    float dvdx = 0.5f * (cellVelocity(velocity, g, i + 1, j).y - cellVelocity(velocity, g, i - 1, j).y);
    float dudy = 0.5f * (cellVelocity(velocity, g, i, j + 1).x - cellVelocity(velocity, g, i, j - 1).x);
    curlOut.write(float4(dvdx - dudy), gid);
}

// Confinement force at a cell centre: epsilon × curl × (N.y, -N.x), N = normalised gradient of |curl|.
static float2 confinement(FieldIn curl, SimGrid g, int i, int j, float strength)
{
    float left = fabs(readClamped(curl, g, i - 1, j));
    float right = fabs(readClamped(curl, g, i + 1, j));
    float up = fabs(readClamped(curl, g, i, j - 1));
    float down = fabs(readClamped(curl, g, i, j + 1));
    float centre = readClamped(curl, g, i, j);
    float2 n = 0.5f * float2(right - left, down - up);
    n /= length(n) + 0.0001f;
    return strength * centre * float2(n.y, -n.x);
}

kernel void vorticity(FieldIn velocityIn [[texture(0)]],
                      FieldIn curl [[texture(1)]],
                      FieldOut velocityOut [[texture(2)]],
                      constant SimParams &params [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;
    float2 here = confinement(curl, g, i, j, params.vorticity);
    // Each face takes the average force of the two cells it separates.
    float fx = 0.5f * (here.x + confinement(curl, g, i - 1, j, params.vorticity).x);
    float fy = 0.5f * (here.y + confinement(curl, g, i, j - 1, params.vorticity).y);
    v = clamp(v + params.dt * float2(fx, fy), -1000.0f, 1000.0f);
    if (i == 0) { v.x = 0.0f; }
    if (j == 0) { v.y = 0.0f; }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// MARK: - Projection

// Net outflow of each cell.
kernel void computeDivergence(FieldIn velocity [[texture(0)]],
                       FieldOut divergenceOut [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, divergenceOut)) {
        return;
    }
    SimGrid g = gridOf(velocity);
    int i = int(gid.x);
    int j = int(gid.y);
    float div = faceU(velocity, g, i + 1, j) - faceU(velocity, g, i, j)
              + faceV(velocity, g, i, j + 1) - faceV(velocity, g, i, j);
    divergenceOut.write(float4(div), gid);
}

// One damped Jacobi iteration of laplacian(p) = divergence, with zero pressure gradient across walls.
kernel void jacobi(FieldIn pressureIn [[texture(0)]],
                   FieldIn divergence [[texture(1)]],
                   FieldOut pressureOut [[texture(2)]],
                   constant SimParams &params [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, pressureOut)) {
        return;
    }
    SimGrid g = gridOf(pressureIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float sum = 0.0f;
    float count = 0.0f;
    if (i > 0)       { sum += pressureIn.read(uint2(i - 1, j)).x; count += 1.0f; }
    if (i < g.w - 1) { sum += pressureIn.read(uint2(i + 1, j)).x; count += 1.0f; }
    if (j > 0)       { sum += pressureIn.read(uint2(i, j - 1)).x; count += 1.0f; }
    if (j < g.h - 1) { sum += pressureIn.read(uint2(i, j + 1)).x; count += 1.0f; }
    float centre = pressureIn.read(gid).x * params.pressureScale;
    float solved = (sum * params.pressureScale - divergence.read(gid).x) / count;
    pressureOut.write(float4(mix(centre, solved, params.jacobiWeight)), gid);
}

// Removes the pressure gradient, leaving the velocity divergence free.
kernel void subtractGradient(FieldIn pressure [[texture(0)]],
                             FieldIn velocityIn [[texture(1)]],
                             FieldOut velocityOut [[texture(2)]],
                             uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;
    float p = pressure.read(gid).x;
    v.x = i > 0 ? v.x - (p - pressure.read(uint2(i - 1, j)).x) : 0.0f;
    v.y = j > 0 ? v.y - (p - pressure.read(uint2(i, j - 1)).x) : 0.0f;
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// MARK: - Advection

// Semi-Lagrangian: each face looks back along the flow and takes the velocity found there.
kernel void advectVelocity(FieldIn velocityIn [[texture(0)]],
                           FieldOut velocityOut [[texture(1)]],
                           FieldIn flowIn [[texture(2)]],
                           constant SimParams &params [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float2 bounds = float2(g.w, g.h);
    float keep = 1.0f / (1.0f + params.velocityFade * params.dt);

    float u = 0.0f;
    if (i > 0) {
        float2 p = float2(i, j + 0.5f);
        float2 flow = float2(faceU(flowIn, g, i, j),
                             0.25f * (faceV(flowIn, g, i - 1, j) + faceV(flowIn, g, i, j)
                                    + faceV(flowIn, g, i - 1, j + 1) + faceV(flowIn, g, i, j + 1)));
        u = sampleU(velocityIn, g, clamp(p - params.dt * flow, float2(0.0f), bounds)) * keep;
    }

    float v = 0.0f;
    if (j > 0) {
        float2 p = float2(i + 0.5f, j);
        float2 flow = float2(0.25f * (faceU(flowIn, g, i, j - 1) + faceU(flowIn, g, i + 1, j - 1)
                                    + faceU(flowIn, g, i, j) + faceU(flowIn, g, i + 1, j)),
                             faceV(flowIn, g, i, j));
        v = sampleV(velocityIn, g, clamp(p - params.dt * flow, float2(0.0f), bounds)) * keep;
    }

    velocityOut.write(float4(u, v, 0.0f, 0.0f), gid);
}
// MARK: - Ink balance

// Neither ink advection keeps the amount of ink exactly: as ink spreads thin, interpolation removes
// a little every step and MacCormack's sharpening and limiter add a little (in Water's drift from 2
// to 20 s, semi-Lagrangian loses 25% and MacCormack gains 63%; in its stir MacCormack gains 98%). The final advection pass therefore sums each slot before and after the step, and the
// next step scales its result so each slot's total is what it was, less the ink fade. Layout of a
// balance buffer: before[4], after[4], the scale its step used[4], written by reduceInkBalance.
struct InkBalanceParams {
    uint enabled;      // 0: no scaling (MacCormack's forward pass, which only feeds the correction; tests)
    float fadeFactor;  // 1 / (1 + inkFade × dt): what a step's total should be, relative to before
    float padding0;
    float padding1;
};

constant float InkBalanceLimit = 0.05f;   // the most a step's scale moves from 1

// Bilinear sampling at `uv` (normalized, clamped to the edge). Slots: the sampler. Carried colour
// (step D1): four reads mixed in float, because the sampler filters half floats with its own
// rounding, whose error depends on where each channel's value lies within its binade: in slots that
// changes only an ink's amount, in carried colour it turns its hue.
static float4 inkSample(texture2d<float, access::sample> field, float2 uv)
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge, coord::normalized);
    if (!InkCarried) {
        return field.sample(linearClamp, uv);
    }
    float2 size = float2(field.get_width(), field.get_height());
    float2 p = uv * size - 0.5f;
    float2 cell = floor(p);
    float2 f = p - cell;
    int2 last = int2(size) - 1;
    int2 i0 = clamp(int2(cell), int2(0), last), i1 = clamp(int2(cell) + 1, int2(0), last);
    float4 a = field.read(uint2(i0.x, i0.y)), b = field.read(uint2(i1.x, i0.y));
    float4 c = field.read(uint2(i0.x, i1.y)), d = field.read(uint2(i1.x, i1.y));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// The scale this step applies: the last step's, corrected by how far that step's total missed.
static float4 inkBalanceScale(const device float *previous, constant InkBalanceParams &balance)
{
    float4 scale = float4(1.0f);
    if (balance.enabled == 0) {
        return scale;
    }
    if (InkCarried && !InkOilCarried) {
        // Carried colour: one scale for r, g, b and a, from the absorbance's summed totals. A
        // scale per channel would turn every ink's hue (its K's direction) a little each step, and
        // a's own total may be near zero or negative (rising and sinking inks).
        float before = previous[0] + previous[1] + previous[2], after = previous[4] + previous[5] + previous[6];
        float used = previous[8] > 0.0f ? previous[8] : 1.0f;
        if (before > 1e-3f && after > 1e-3f) {
            scale = float4(clamp(used * before * balance.fadeFactor / after, 1.0f - InkBalanceLimit, 1.0f + InkBalanceLimit));
        }
        return scale;
    }
    for (int c = 0; c < 4; c++) {
        float before = previous[c], after = previous[4 + c];
        float used = previous[8 + c] > 0.0f ? previous[8 + c] : 1.0f;
        if (before > 1e-3f && after > 1e-3f) {
            scale[c] = clamp(used * before * balance.fadeFactor / after, 1.0f - InkBalanceLimit, 1.0f + InkBalanceLimit);
        }
    }
    return scale;
}

// Writes this threadgroup's ink before and after, and each slot's largest density after (step
// C5b: a liquid's free colour takes a slot whose ink is gone), into its own slot of `partials` (3
// float4 a group, in row order). reduceInkBalance then adds the slots in a fixed order, so the
// totals, and with them the picture, are the same on every run (atomic adds would sum in whatever
// order groups finish); a maximum is the same in any order.
static void addInkBalance(float4 before, float4 after, uint index, uint simdIndex, uint lane,
                          uint2 group, uint2 groups, threadgroup float4 *sums, device float4 *partials)
{
    if (index < 24) {
        sums[index] = float4(0.0f);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float4 b = simd_sum(before), a = simd_sum(after), m = simd_max(max(after, 0.0f));
    if (lane == 0) {
        sums[simdIndex] = b;
        sums[8 + simdIndex] = a;
        sums[16 + simdIndex] = m;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (index == 0) {
        float4 totalBefore = float4(0.0f), totalAfter = float4(0.0f), most = float4(0.0f);
        for (int k = 0; k < 8; k++) {
            totalBefore += sums[k];
            totalAfter += sums[8 + k];
            most = max(most, sums[16 + k]);
        }
        uint slot = group.y * groups.x + group.x;
        partials[3 * slot] = totalBefore;
        partials[3 * slot + 1] = totalAfter;
        partials[3 * slot + 2] = most;
    }
}

constant uint InkBalanceReduceThreads = 1024;

// Adds every group's slot into `current` (before, after) in a fixed order, and records the scale
// the step used (the same as the advection computed from `previous`). One threadgroup. Step C5b:
// each slot's largest density after the step goes into `peak` (not state: read back by the host).
[[max_total_threads_per_threadgroup(InkBalanceReduceThreads)]]
kernel void reduceInkBalance(const device float4 *partials [[buffer(0)]],
                             const device float *previous [[buffer(1)]],
                             device float *current [[buffer(2)]],
                             constant InkBalanceParams &balance [[buffer(3)]],
                             constant uint &slots [[buffer(4)]],
                             device float4 *peak [[buffer(5)]],
                             uint lane [[thread_index_in_threadgroup]],
                             uint simdIndex [[simdgroup_index_in_threadgroup]],
                             uint simdLane [[thread_index_in_simdgroup]])
{
    threadgroup float4 before[InkBalanceReduceThreads];
    threadgroup float4 after[InkBalanceReduceThreads];
    float4 b = float4(0.0f), a = float4(0.0f), m = float4(0.0f);
    for (uint slot = lane; slot < slots; slot += InkBalanceReduceThreads) {
        b += partials[3 * slot];
        a += partials[3 * slot + 1];
        m = max(m, partials[3 * slot + 2]);
    }
    // The largest density first, through `after` as scratch (threadgroup memory is full).
    m = simd_max(m);
    if (simdLane == 0) {
        after[simdIndex] = m;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (lane == 0) {
        float4 largest = float4(0.0f);
        for (uint k = 0; k < InkBalanceReduceThreads / 32; k++) {
            largest = max(largest, after[k]);
        }
        peak[0] = largest;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    before[lane] = b;
    after[lane] = a;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = InkBalanceReduceThreads / 2; stride > 0; stride /= 2) {
        if (lane < stride) {
            before[lane] += before[lane + stride];
            after[lane] += after[lane + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (lane == 0) {
        float4 scale = inkBalanceScale(previous, balance);
        for (int c = 0; c < 4; c++) {
            current[c] = before[0][c];
            current[4 + c] = after[0][c];
            current[8 + c] = scale[c];
        }
    }
}

// Step C5d: carried oil's totals after the sharpening replace the step's "after" totals, so the next
// step's scale holds each channel across the sharpening's rounding too (the oil's overall colour,
// Σ rgb / Σ a, would otherwise wander with it). Per group, as the advection's partials.
kernel void inkFieldPartials(texture2d<float, access::read> ink [[texture(0)]],
                             device float4 *partials [[buffer(0)]],
                             uint2 position [[thread_position_in_grid]],
                             uint2 group [[threadgroup_position_in_grid]],
                             uint2 groups [[threadgroups_per_grid]],
                             uint index [[thread_index_in_threadgroup]],
                             uint simdIndex [[simdgroup_index_in_threadgroup]],
                             uint lane [[thread_index_in_simdgroup]])
{
    threadgroup float4 sums[24];
    bool inside = position.x < ink.get_width() && position.y < ink.get_height();
    float4 value = inside ? ink.read(position) : float4(0.0f);
    addInkBalance(value, value, index, simdIndex, lane, group, groups, sums, partials);
}

// Adds the groups' totals in a fixed order (as reduceInkBalance) into the step's "after" totals.
[[max_total_threads_per_threadgroup(InkBalanceReduceThreads)]]
kernel void reduceInkFieldAfter(const device float4 *partials [[buffer(0)]],
                                device float *current [[buffer(1)]],
                                constant uint &slots [[buffer(2)]],
                                uint lane [[thread_index_in_threadgroup]])
{
    threadgroup float4 after[InkBalanceReduceThreads];
    float4 a = float4(0.0f);
    for (uint slot = lane; slot < slots; slot += InkBalanceReduceThreads) {
        a += partials[3 * slot + 1];
    }
    after[lane] = a;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = InkBalanceReduceThreads / 2; stride > 0; stride /= 2) {
        if (lane < stride) {
            after[lane] += after[lane + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (lane == 0) {
        for (int c = 0; c < 4; c++) {
            current[4 + c] = after[0][c];
        }
    }
}

// Semi-Lagrangian ink advection on the dye grid, with bilinear filtering.
kernel void advectInk(texture2d<float, access::sample> inkIn [[texture(0)]],
                      FieldIn velocity [[texture(1)]],
                      FieldOut inkOut [[texture(2)]],
                      constant SimParams &params [[buffer(0)]],
                      constant InkBalanceParams &balance [[buffer(1)]],
                      const device float *previousBalance [[buffer(2)]],
                      device float4 *balancePartials [[buffer(3)]],
                      uint2 gid [[thread_position_in_grid]],
                      uint2 group [[threadgroup_position_in_grid]],
                      uint2 groups [[threadgroups_per_grid]],
                      uint index [[thread_index_in_threadgroup]],
                      uint simdIndex [[simdgroup_index_in_threadgroup]],
                      uint lane [[thread_index_in_simdgroup]])
{
    threadgroup float4 sums[24];
    bool inside = !outside(gid, inkOut);
    SimGrid g = gridOf(velocity);
    float2 dyeSize = float2(inkOut.get_width(), inkOut.get_height());
    float2 dyeToSim = float2(g.w, g.h) / dyeSize;

    float2 p = float2(gid) + 0.5f;
    float2 flow = velocityAt(velocity, g, p * dyeToSim);   // sim texels per second
    float2 back = p - params.dt * flow / dyeToSim;          // dye texels
    float4 ink = inkSample(inkIn, back / dyeSize);
    if (balance.enabled == 0) {
        if (inside) {
            inkOut.write(fadedInk(ink, params, gid), gid);
        }
        return;
    }
    float4 scale = inkBalanceScale(previousBalance, balance);
    float4 stored = fadedInk(ink * scale, params, gid);
    if (inside) {
        inkOut.write(stored, gid);
    }
    addInkBalance(inside ? inkIn.read(gid) : float4(0.0f), inside ? stored : float4(0.0f),
                  index, simdIndex, lane, group, groups, sums, balancePartials);
}


// MARK: - Body forces: drift and buoyancy

// Value noise, as the prototype's NOISE (shaders.ts).
static float hash13(float3 p)
{
    p = fract(p * 0.1031f);
    p += dot(p, p.zyx + 31.32f);
    return fract((p.x + p.y) * p.z);
}

static float noise3(float3 x)
{
    float3 i = floor(x);
    float3 f = fract(x);
    f = f * f * (3.0f - 2.0f * f);
    return mix(mix(mix(hash13(i), hash13(i + float3(1, 0, 0)), f.x),
                   mix(hash13(i + float3(0, 1, 0)), hash13(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(hash13(i + float3(0, 0, 1)), hash13(i + float3(1, 0, 1)), f.x),
                   mix(hash13(i + float3(0, 1, 1)), hash13(i + float3(1, 1, 1)), f.x), f.y),
               f.z);
}

// The drift's stream function at grid node (i, j), the corner between four cells. The noise is laid
// out as the prototype's: frequency per short side, y up, slowly moving through its third axis.
static float driftStream(SimGrid g, int i, int j, constant ForceParams &params)
{
    float scale = params.driftFrequency / float(g.h);
    return noise3(float3(float(i) * scale, float(g.h - j) * scale, params.driftTime));
}

// Mean ink density over one sim cell: four bilinear taps at the quadrant centres (a box filter
// over the dye texels the cell covers).
static float4 cellInk(texture2d<float, access::sample> ink, SimGrid g, int i, int j)
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 size = float2(g.w, g.h);
    float2 base = float2(i, j);
    float4 sum = ink.sample(linearClamp, (base + float2(0.25f, 0.25f)) / size)
               + ink.sample(linearClamp, (base + float2(0.75f, 0.25f)) / size)
               + ink.sample(linearClamp, (base + float2(0.25f, 0.75f)) / size)
               + ink.sample(linearClamp, (base + float2(0.75f, 0.75f)) / size);
    return max(sum * 0.25f, 0.0f);
}

// Drift: the curl of the stream function, taken across each face from the nodes at its ends, so the
// force is exactly divergence free on the staggered grid and costs the pressure solve nothing.
// Buoyancy: each top face gets the mean ink of the two cells it separates, weighted per slot (+y down).
kernel void bodyForces(FieldIn velocityIn [[texture(0)]],
                       texture2d<float, access::sample> ink [[texture(1)]],
                       FieldOut velocityOut [[texture(2)]],
                       texture2d<float, access::sample> scatter [[texture(3)]],
                       constant ForceParams &params [[buffer(0)]],
                       constant float4 &scatterWeights [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;

    if ((params.flags & 2u) && j > 0) {
        float4 density = 0.5f * (cellInk(ink, g, i, j - 1) + cellInk(ink, g, i, j));
        v.y += dot(density, params.weights);
        if (InkCarried) {
            // Carried (step D1): weights is (0, 0, 0, scale), so the line above adds the carried
            // weight; each scattering slot adds its own (one slot: x only, as before; four from
            // step D2).
            if (any(scatterWeights.yzw != 0.0f)) {
                v.y += dot(0.5f * (cellInk(scatter, g, i, j - 1) + cellInk(scatter, g, i, j)), scatterWeights);
            } else {
                v.y += 0.5f * (cellInk(scatter, g, i, j - 1).x + cellInk(scatter, g, i, j).x) * scatterWeights.x;
            }
        }
    }

    v = clamp(v, -1000.0f, 1000.0f);
    if (i == 0) { v.x = 0.0f; }
    if (j == 0) { v.y = 0.0f; }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// The velocity that moves things: the liquid's velocity plus the drift, a slow divergence-free
// flow from the curl of a noise stream function (driftStrength: its speed scale in sim texels per
// second, driftFrequency: noise features per short side). The drift is never part of the velocity
// field itself, so vorticity confinement never sees it and cannot amplify it into fine noise.
kernel void driftFlow(FieldIn velocityIn [[texture(0)]],
                      FieldOut flowOut [[texture(1)]],
                      constant ForceParams &params [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, flowOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;

    if (params.flags & 1u) {
        float texelsPerNoiseUnit = float(g.h) / params.driftFrequency;
        float corner = driftStream(g, i, j, params);
        float below = driftStream(g, i, j + 1, params);
        float right = driftStream(g, i + 1, j, params);
        // velocity = (dpsi/dy_up, -dpsi/dx) in noise units; y_up runs opposite to the rows.
        if (i > 0) { v.x += -(below - corner) * texelsPerNoiseUnit * params.driftStrength; }
        if (j > 0) { v.y += (right - corner) * texelsPerNoiseUnit * params.driftStrength; }
    }
    flowOut.write(float4(v, 0.0f, 0.0f), gid);
}

// MARK: - Ink advection: MacCormack with clamp

// advectInk (above) is the semi-Lagrangian step: on its own, or as MacCormack's forward pass.

// MacCormack correction, the second of two passes. The first pass (advectInk with no fade) wrote
// the forward result to `forwardField`. Here that result is carried back one step (an interpolation
// of the forward field at the point one step ahead), which measures the blur the forward step added;
// half of it is put back. The result is clamped per channel to the four texels of the original ink
// around the backtraced point, so it never overshoots or goes negative. Then the ink fades.
// Largest share of the MacCormack correction given up where it flips sign against every neighbour.
constant float MacCormackFlipBlend = 0.3f;
// How far, in dye texels, a step's round trip along the flow may miss its start with the MacCormack
// correction in full, and from how far on there is none.
constant float MacCormackFullTrustMiss = 0.5f;
constant float MacCormackNoTrustMiss = 1.0f;

kernel void correctInkMacCormack(texture2d<float, access::sample> inkIn [[texture(0)]],
                                 texture2d<float, access::sample> forwardField [[texture(1)]],
                                 FieldIn velocity [[texture(2)]],
                                 FieldOut inkOut [[texture(3)]],
                                 constant SimParams &params [[buffer(0)]],
                                 constant InkBalanceParams &balance [[buffer(1)]],
                                 const device float *previousBalance [[buffer(2)]],
                                 device float4 *balancePartials [[buffer(3)]],
                                 uint2 position [[thread_position_in_grid]],
                                 uint2 group [[threadgroup_position_in_grid]],
                                 uint2 groups [[threadgroups_per_grid]],
                                 uint index [[thread_index_in_threadgroup]],
                                 uint simdIndex [[simdgroup_index_in_threadgroup]],
                                 uint lane [[thread_index_in_simdgroup]])
{
    threadgroup float4 sums[24];
    bool inside = !outside(position, inkOut);
    // Threads past the edge work on the last texel, so every thread reaches the balance's barriers.
    uint2 gid = min(position, uint2(inkOut.get_width() - 1, inkOut.get_height() - 1));
    SimGrid g = gridOf(velocity);
    float2 dyeSize = float2(inkOut.get_width(), inkOut.get_height());
    float2 dyeToSim = float2(g.w, g.h) / dyeSize;
    float2 stepScale = params.dt / dyeToSim;   // sim texels per second → dye texels per step

    float2 p = float2(gid) + 0.5f;
    float2 flow = velocityAt(velocity, g, p * dyeToSim);
    float2 back = p - flow * stepScale;
    float2 ahead = p + flow * stepScale;

    float4 forward = forwardField.read(gid);
    float4 roundTrip = inkSample(forwardField, ahead / dyeSize);
    float4 correction = 0.5f * (inkIn.read(gid) - roundTrip);

    // Where the correction flips sign against its neighbours it is grid-scale noise, which builds
    // up into speckle in old ink: blend toward semi-Lagrangian there, by up to MacCormackFlipBlend
    // when all four neighbours flip. The flow varies on the sim grid, 4 dye texels per cell, so
    // each neighbour's round trip uses this texel's flow.
    int2 last = int2(dyeSize) - 1;
    float4 flips = float4(0.0f);
    const int2 offsets[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
    for (int n = 0; n < 4; n++) {
        int2 neighbour = clamp(int2(gid) + offsets[n], int2(0), last);
        float4 neighbourTrip = inkSample(forwardField, (ahead + float2(offsets[n])) / dyeSize);
        float4 neighbourCorrection = 0.5f * (inkIn.read(uint2(neighbour)) - neighbourTrip);
        flips += select(float4(0.0f), float4(1.0f), correction * neighbourCorrection < 0.0f);
        if (InkCarried) {
            // Carried colour: one test for every channel, on the absorbance's mean.
            float own = correction.x + correction.y + correction.z;
            float theirs = neighbourCorrection.x + neighbourCorrection.y + neighbourCorrection.z;
            flips = float4(flips.x - (correction.x * neighbourCorrection.x < 0.0f ? 1.0f : 0.0f)
                           + (own * theirs < 0.0f ? 1.0f : 0.0f));
        }
    }
    // The correction is only worth having where the round trip along the flow nearly comes back to
    // its start. Where the flow changes a lot over one step's travel (under a fast finger) the trip
    // misses by texels, its error is the flow's variation rather than the advection's, and the
    // limiter turned that into a veil of new ink (Water's stir gained +134% in 8 s). There the
    // correction fades out: all of it while the trip misses by under half a texel, none past one.
    float2 returned = ahead - velocityAt(velocity, g, ahead * dyeToSim) * stepScale;
    float miss = length(returned - p);
    float trust = saturate((MacCormackNoTrustMiss - miss) / (MacCormackNoTrustMiss - MacCormackFullTrustMiss));
    float4 corrected = forward + correction * trust * (1.0f - MacCormackFlipBlend * 0.25f * flips);

    int2 base = int2(floor(back - 0.5f));
    float4 a = inkIn.read(uint2(clamp(base, int2(0), last)));
    float4 b = inkIn.read(uint2(clamp(base + int2(1, 0), int2(0), last)));
    float4 c = inkIn.read(uint2(clamp(base + int2(0, 1), int2(0), last)));
    float4 d = inkIn.read(uint2(clamp(base + int2(1, 1), int2(0), last)));
    float4 lowest = min(min(a, b), min(c, d)), highest = max(max(a, b), max(c, d));
    if (InkCarried) {
        // Carried colour: one limiter for the vector. The step blends from the semi-Lagrangian
        // value (a mix of these four texels) toward the corrected one only as far as every channel
        // stays within its bounds, so a texel stays a mix of its neighbours' colours. Clamping
        // each channel alone would take each channel's bound from a different texel at a peak and
        // turn the ink's hue a little each step.
        float4 change = corrected - forward;
        float reach = 1.0f;
        for (int k = 0; k < 4; k++) {
            if (change[k] > 0.0f && forward[k] + change[k] > highest[k]) {
                reach = min(reach, max(highest[k] - forward[k], 0.0f) / change[k]);
            } else if (change[k] < 0.0f && forward[k] + change[k] < lowest[k]) {
                reach = min(reach, max(forward[k] - lowest[k], 0.0f) / -change[k]);
            }
        }
        corrected = forward + change * reach;
    } else {
        corrected = clamp(corrected, lowest, highest);
    }

    float4 scale = inkBalanceScale(previousBalance, balance);
    float4 stored = fadedInk(corrected * scale, params, gid);
    if (inside) {
        inkOut.write(stored, gid);
    }
    addInkBalance(inside ? inkIn.read(gid) : float4(0.0f), inside ? stored : float4(0.0f),
                  index, simdIndex, lane, group, groups, sums, balancePartials);
}

// MARK: - Ink spread (half resolution)

// Spread is slow and soft, so it is solved at half the dye resolution, all in one dispatch. Each
// threadgroup owns a SpreadTile × SpreadTile tile of half-resolution cells (2 × SpreadTile full
// texels square) and:
// 1. box filters the spreading slots 2×2 from the full ink into threadgroup memory (source b),
//    for its tile and a SpreadHalo border;
// 2. solves (1 - alpha × Laplacian) x = b with red-black Gauss-Seidel and over-relaxation,
//    starting from x = b;
// 3. upsamples the change x - b bilinearly and adds it to its full-resolution texels, for the
//    spreading slots only, writing the other ink texture. Adding the change, not the result, keeps
//    the fine detail of the ink; slots that do not spread are copied exactly.
// Values at the edge of the loaded region are wrong (their outer neighbours are missing), and each
// half-pass carries that error one cell further in. The halo is two cells per iteration plus the
// one ring the upsampling reads, so every value used is exactly what a global red-black sweep gives.
constant int SpreadTile = 24;                            // must match FluidSimulation.spreadTile
constant int SpreadIterations = 4;                       // must match FluidSimulation.spreadIterations
constant int SpreadHalo = 2 * SpreadIterations + 1;      // 9
constant int SpreadRegion = SpreadTile + 2 * SpreadHalo; // 42
constant int SpreadPairsPerRow = SpreadRegion / 2;       // 21
constant int SpreadThreads = SpreadPairsPerRow * SpreadRegion / 2;  // 441: two pairs each; must match FluidSimulation.spreadThreads

// The 2×2 box-filtered ink of half-resolution cell `cell`, spreading slots only, rounded to half.
static half4 spreadSource(texture2d<float, access::sample> ink, int2 cell, int w, int h,
                          constant SpreadParams &params)
{
    if (cell.x < 0 || cell.y < 0 || cell.x >= w || cell.y >= h) {
        return 0.0h;
    }
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge, coord::normalized);
    // One bilinear tap at the shared corner of the 2×2 block is its average.
    float2 inkSize = float2(ink.get_width(), ink.get_height());
    float4 mean = ink.sample(linearClamp, (float2(cell) * 2.0f + 1.0f) / inkSize);
    return half4(select(float4(0.0f), mean, params.alpha > 0.0f));
}

// One cell of the red-black solve, kept in registers by the thread that owns it.
struct SpreadCell {
    half4 source;        // b
    float4 scaledSource; // b / (1 + alpha × n)
    float4 scaledAlpha;  // alpha / (1 + alpha × n), n = neighbours inside the grid
    int reach;           // updated in passes < reach: its distance from the region's edge, -1 outside the grid
    int index;           // in threadgroup memory
};

static SpreadCell makeSpreadCell(texture2d<float, access::sample> ink, int lx, int ly, int2 origin,
                                 int w, int h, constant SpreadParams &params)
{
    SpreadCell cell;
    int2 position = origin + int2(lx, ly);
    bool inside = position.x >= 0 && position.y >= 0 && position.x < w && position.y < h;
    cell.source = spreadSource(ink, position, w, h, params);
    float count = float(position.x > 0) + float(position.x < w - 1) + float(position.y > 0) + float(position.y < h - 1);
    float4 scale = 1.0f / (1.0f + params.alpha * count);
    cell.scaledSource = float4(cell.source) * scale;
    cell.scaledAlpha = params.alpha * scale;
    cell.reach = inside ? min(min(lx, ly), min(SpreadRegion - 1 - lx, SpreadRegion - 1 - ly)) : -1;
    cell.index = ly * SpreadRegion + lx;
    return cell;
}

// One Gauss-Seidel update with over-relaxation. A cell is updated only while its value can still
// reach a cell that is used (see above), so its four neighbours are always in the loaded region.
// Neighbours outside the grid hold zero and are never updated, so summing all four is exact;
// they do not count in n (closed edges).
static void relax(threadgroup half4 *x, thread const SpreadCell &cell, int pass, float omega)
{
    if (cell.reach <= pass) {
        return;
    }
    int k = cell.index;
    float4 sum = float4(x[k - 1]) + float4(x[k + 1]) + float4(x[k - SpreadRegion]) + float4(x[k + SpreadRegion]);
    float4 solved = fma(cell.scaledAlpha, sum, cell.scaledSource);
    x[k] = half4(mix(float4(x[k]), solved, omega));
}

[[max_total_threads_per_threadgroup(SpreadThreads)]]
kernel void spreadInk(texture2d<float, access::sample> ink [[texture(0)]],
                      FieldOut result [[texture(1)]],
                      constant SpreadParams &params [[buffer(0)]],
                      uint2 group [[threadgroup_position_in_grid]],
                      uint lane [[thread_index_in_threadgroup]])
{
    threadgroup half4 x[SpreadRegion * SpreadRegion];

    int fullWidth = int(ink.get_width());
    int fullHeight = int(ink.get_height());
    int w = (fullWidth + 1) / 2;
    int h = (fullHeight + 1) / 2;
    // origin.x + origin.y is even, so a cell's colour, (cell.x + cell.y) & 1, is (lx + ly) & 1.
    int2 origin = int2(group) * SpreadTile - SpreadHalo;

    // Each thread owns two horizontal pairs of cells in the same columns, half the region apart.
    // Each pair has one red and one black cell, so every lane updates two cells per half-pass.
    int pairX = int(lane % SpreadPairsPerRow) * 2;
    int row0 = int(lane / SpreadPairsPerRow);
    int row1 = row0 + SpreadRegion / 2;
    // The red cell of each pair (colour 0) is the one at pairX + ((pairX + row) & 1).
    int red0 = (pairX + row0) & 1;
    int red1 = (pairX + row1) & 1;
    SpreadCell redCell0 = makeSpreadCell(ink, pairX + red0, row0, origin, w, h, params);
    SpreadCell blackCell0 = makeSpreadCell(ink, pairX + 1 - red0, row0, origin, w, h, params);
    SpreadCell redCell1 = makeSpreadCell(ink, pairX + red1, row1, origin, w, h, params);
    SpreadCell blackCell1 = makeSpreadCell(ink, pairX + 1 - red1, row1, origin, w, h, params);
    x[redCell0.index] = redCell0.source;
    x[blackCell0.index] = blackCell0.source;
    x[redCell1.index] = redCell1.source;
    x[blackCell1.index] = blackCell1.source;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (int pass = 0; pass < 2 * SpreadIterations; pass += 2) {
        relax(x, redCell0, pass, params.omega);
        relax(x, redCell1, pass, params.omega);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        relax(x, blackCell0, pass + 1, params.omega);
        relax(x, blackCell1, pass + 1, params.omega);
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    // The change, in place of the solution, rounded to half so an unchanged cell has exactly zero.
    x[redCell0.index] = half4(float4(x[redCell0.index]) - float4(redCell0.source));
    x[blackCell0.index] = half4(float4(x[blackCell0.index]) - float4(blackCell0.source));
    x[redCell1.index] = half4(float4(x[redCell1.index]) - float4(redCell1.source));
    x[blackCell1.index] = half4(float4(x[blackCell1.index]) - float4(blackCell1.source));
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Full-resolution texel f lies at half-resolution position f / 2 - 0.25: in the 2×2 block of
    // cell c, the even texel takes 1/4 of cell c - 1 and 3/4 of c, the odd one 3/4 of c and 1/4 of
    // c + 1, in each direction. Cells outside the grid clamp to the edge.
    int2 tileOrigin = int2(group) * SpreadTile;
    for (int k = int(lane); k < SpreadTile * SpreadTile; k += SpreadThreads) {
        int2 cell = tileOrigin + int2(k % SpreadTile, k / SpreadTile);
        if (cell.x >= w || cell.y >= h) {
            continue;
        }
        int2 before = max(cell - 1, int2(0)) - origin;
        int2 own = cell - origin;
        int2 after = min(cell + 1, int2(w - 1, h - 1)) - origin;
        float4 n[3][3];
        int columns[3] = { before.x, own.x, after.x };
        int rows[3] = { before.y, own.y, after.y };
        for (int j = 0; j < 3; j++) {
            for (int i = 0; i < 3; i++) {
                n[j][i] = float4(x[rows[j] * SpreadRegion + columns[i]]);
            }
        }
        for (int dy = 0; dy < 2; dy++) {
            for (int dx = 0; dx < 2; dx++) {
                int2 f = cell * 2 + int2(dx, dy);
                if (f.x >= fullWidth || f.y >= fullHeight) {
                    continue;
                }
                // Rows and columns dy, dy + 1 and dx, dx + 1 of the 3×3 neighbourhood.
                float4 change = 0.0625f * (n[dy][dx] * (dx == 0 ? 1.0f : 3.0f) + n[dy][dx + 1] * (dx == 0 ? 3.0f : 1.0f)) * (dy == 0 ? 1.0f : 3.0f)
                              + 0.0625f * (n[dy + 1][dx] * (dx == 0 ? 1.0f : 3.0f) + n[dy + 1][dx + 1] * (dx == 0 ? 3.0f : 1.0f)) * (dy == 0 ? 3.0f : 1.0f);
                float4 value = ink.read(uint2(f));
                // A coarse change can ask a texel for more ink than it holds; it stops at zero.
                float4 spread = roundedToHalf(max(value + change, 0.0f));
                result.write(select(value, spread, params.alpha > 0.0f), uint2(f));
            }
        }
    }
}

// MARK: - Free colour in liquids (step C5b)

// Merges slot `which.x` into slot `which.y` (y below 0: only empties x): the merged slot's ink is
// added to the other's and the slot is left empty, every texel, so the totals stay. Reads the
// field's read side and writes its other side (the host swaps them).
kernel void mergeInkSlots(texture2d<float, access::read> inkIn [[texture(0)]],
                          texture2d<float, access::write> inkOut [[texture(1)]],
                          constant int2 &which [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= inkIn.get_width() || gid.y >= inkIn.get_height()) {
        return;
    }
    float4 ink = inkIn.read(gid);
    if (which.y >= 0) {
        ink[which.y] += ink[which.x];
    }
    ink[which.x] = 0.0f;
    inkOut.write(ink, gid);
}

// The ink balance after a merge: the merged slot's totals join the other's (its scale weighted by
// its total after), and the merged slot starts over (no totals: scale 1).
kernel void mergeInkBalance(device float *balance [[buffer(0)]],
                            constant int2 &which [[buffer(1)]],
                            uint gid [[thread_position_in_grid]])
{
    if (gid != 0) {
        return;
    }
    int j = which.x, k = which.y;
    if (k >= 0) {
        float afterJ = balance[4 + j], afterK = balance[4 + k];
        float usedJ = balance[8 + j] > 0.0f ? balance[8 + j] : 1.0f;
        float usedK = balance[8 + k] > 0.0f ? balance[8 + k] : 1.0f;
        float after = afterJ + afterK;
        balance[k] += balance[j];
        balance[4 + k] = after;
        balance[8 + k] = after > 0.0f ? (usedJ * afterJ + usedK * afterK) / after : usedK;
    }
    balance[j] = 0.0f;
    balance[4 + j] = 0.0f;
    balance[8 + j] = 0.0f;
}

// MARK: - Carried colour (step D1)

// Must match CarriedConversion in FluidSimulation.swift: per slot its absorption (zero for a
// scattering ink), its weight (zero for a scattering ink) and 1 where the slot scatters.
struct CarriedConversion {
    float4 absorption[4];
    float4 weights;
    float4 scatters;
    // Step D2: per scatter slot, the ink slots it takes (one slot: `scatters` in x, zero beyond).
    float4 channels[4];
};

// Slots to carried, every texel: rgb the absorbing slots' K × a, a their w × a; the scattering
// slots' density into the scatter field (one slot: bit for bit).
kernel void convertInkToCarried(texture2d<float, access::read> inkIn [[texture(0)]],
                                texture2d<float, access::write> inkOut [[texture(1)]],
                                texture2d<float, access::write> scatterOut [[texture(2)]],
                                constant CarriedConversion &c [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= inkIn.get_width() || gid.y >= inkIn.get_height()) {
        return;
    }
    float4 a = inkIn.read(gid);
    float3 absorbance = a.x * c.absorption[0].rgb + a.y * c.absorption[1].rgb
                      + a.z * c.absorption[2].rgb + a.w * c.absorption[3].rgb;
    inkOut.write(roundedToHalf(float4(absorbance, dot(a, c.weights))), gid);
    if (c.channels[1].x + c.channels[1].y + c.channels[1].z + c.channels[1].w
        + c.channels[2].x + c.channels[2].y + c.channels[2].z + c.channels[2].w
        + c.channels[3].x + c.channels[3].y + c.channels[3].z + c.channels[3].w > 0.0f) {
        // Four scatter slots (step D2): each takes its own ink slots, bit for bit when one does.
        scatterOut.write(float4(dot(a, c.channels[0]), dot(a, c.channels[1]), dot(a, c.channels[2]), dot(a, c.channels[3])), gid);
    } else {
        scatterOut.write(float4(dot(a, c.scatters)), gid);
    }
}

// Step D2: the one-slot scatter field (r16Float) into the four-slot one (rgba16Float), its ink in
// slot 0 bit for bit.
kernel void widenScatterField(texture2d<float, access::read> narrow [[texture(0)]],
                              texture2d<float, access::write> wide [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= wide.get_width() || gid.y >= wide.get_height()) {
        return;
    }
    wide.write(float4(narrow.read(gid).x, 0.0f, 0.0f, 0.0f), gid);
}

// Step D2: the balance at a conversion into four scatter slots: the ink field's starts over; each
// scatter slot takes the totals of the ink slots it takes (`channels`, one ink slot each) and
// their scale.
kernel void convertInkBalanceWide(device float *ink [[buffer(0)]],
                                  device float *scatter [[buffer(1)]],
                                  constant float4 *channels [[buffer(2)]],
                                  uint gid [[thread_position_in_grid]])
{
    if (gid != 0) {
        return;
    }
    float before[4], after[4], used[4];
    for (int s = 0; s < 4; s++) {
        before[s] = dot(float4(ink[0], ink[1], ink[2], ink[3]), channels[s]);
        after[s] = dot(float4(ink[4], ink[5], ink[6], ink[7]), channels[s]);
        float most = -1.0f;
        used[s] = 0.0f;
        for (int c = 0; c < 4; c++) {
            if (channels[s][c] > 0.0f && ink[c] > most) {
                most = ink[c];
                used[s] = ink[8 + c];
            }
        }
    }
    for (int c = 0; c < 12; c++) {
        ink[c] = 0.0f;
    }
    for (int s = 0; s < 4; s++) {
        scatter[s] = before[s];
        scatter[4 + s] = after[s];
        scatter[8 + s] = used[s];
    }
}

// The balance at a conversion: the ink field's starts over (its totals were of the slots); the
// scatter field's channel 0 takes the scattering slot's totals and scale, so its ink is held as it
// was. Every scattering slot adds in (one in every library material). Also clears a field's
// balance (all of `scatters` zero, `ink` and `scatter` the same buffer).
kernel void convertInkBalance(device float *ink [[buffer(0)]],
                              device float *scatter [[buffer(1)]],
                              constant float4 &scatters [[buffer(2)]],
                              uint gid [[thread_position_in_grid]])
{
    if (gid != 0) {
        return;
    }
    float before = dot(float4(ink[0], ink[1], ink[2], ink[3]), scatters);
    float after = dot(float4(ink[4], ink[5], ink[6], ink[7]), scatters);
    // The scale the slot holding most of the scattering ink used (milk in tea: four milk slots).
    float used = 0.0f, most = -1.0f;
    for (int c = 0; c < 4; c++) {
        if (scatters[c] > 0.0f && ink[c] > most) {
            most = ink[c];
            used = ink[8 + c];
        }
    }
    for (int c = 0; c < 12; c++) {
        ink[c] = 0.0f;
        scatter[c] = 0.0f;
    }
    scatter[0] = before;
    scatter[4] = after;
    scatter[8] = used;
}

// MARK: - Ripples

// Must match FluidSimulation.encodeWaveStep.
struct WaveParams {
    float c2;            // squared wave speed, in cells per step (0.25: half a cell per step, stable)
    float damping;       // height kept per step
    float sponge;        // extra damping at the very edge
    float spongeCells;   // width of the absorbing border
};

// Ripple splats: a smooth bump added to the current and previous height, so it starts at rest.
kernel void splatRipple(texture2d<float, access::read_write> current [[texture(0)]],
                        texture2d<float, access::read_write> previous [[texture(1)]],
                        device const Splat &s [[buffer(0)]],
                        constant uint2 &origin [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= current.get_width() || texel.y >= current.get_height()) {
        return;
    }
    float2 size = float2(current.get_width(), current.get_height());
    float2 d = (float2(texel) + 0.5f - s.position * size) / min(size.x, size.y);
    float r = length(d);
    if (r >= s.radius) {
        return;
    }
    float added = s.value.x * 0.5f * (1.0f + cos(M_PI_F * r / s.radius));
    current.write(current.read(texel) + added, texel);
    previous.write(previous.read(texel) + added, texel);
}

// One step of the wave equation, h_next = (2h - h_prev + c² ∇²h) × damping, written over the
// previous height. Walls reflect (neighbours clamp at the edge), but a sponge border damps more
// toward the edge, so waves fade there instead of bouncing back.
kernel void waveStep(texture2d<float, access::read> current [[texture(0)]],
                     texture2d<float, access::read_write> previous [[texture(1)]],
                     constant WaveParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]])
{
    int w = int(current.get_width());
    int h = int(current.get_height());
    int i = int(gid.x);
    int j = int(gid.y);
    if (i >= w || j >= h) {
        return;
    }
    float here = current.read(gid).r;
    float left = current.read(uint2(max(i - 1, 0), j)).r;
    float right = current.read(uint2(min(i + 1, w - 1), j)).r;
    float up = current.read(uint2(i, max(j - 1, 0))).r;
    float down = current.read(uint2(i, min(j + 1, h - 1))).r;
    float laplacian = left + right + up + down - 4.0f * here;

    float damping = p.damping;
    float edge = float(min(min(i, j), min(w - 1 - i, h - 1 - j)));
    if (edge < p.spongeCells) {
        float ramp = (p.spongeCells - edge) / p.spongeCells;
        damping *= 1.0f - p.sponge * ramp * ramp;
    }
    float next = (2.0f * here - previous.read(gid).r + p.c2 * laplacian) * damping;
    previous.write(float4(next), gid);
}

// MARK: - Viscosity

// Must match FluidSimulation.encodeViscosity.
struct ViscosityParams {
    float alpha;    // viscosity × dt, in sim texels squared
    uint parity;    // which colour this sweep updates: (i + j) & 1
    float padding0;
    float padding1;
};

kernel void copyVelocity(FieldIn velocityIn [[texture(0)]],
                         FieldOut velocityOut [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    velocityOut.write(velocityIn.read(gid), gid);
}

// One red or black half sweep of Gauss-Seidel for implicit diffusion, (1 - alpha ∇²) v = source,
// on each staggered component's own faces. Faces on a wall stay 0 (normal to the wall, so the
// neighbour across a wall counts as 0); along a wall the liquid slips (no neighbour there).
// Cells of the other colour are copied, so the sweep can ping-pong between two textures.
kernel void viscositySweep(FieldIn velocityIn [[texture(0)]],
                           FieldIn source [[texture(1)]],
                           FieldOut velocityOut [[texture(2)]],
                           constant ViscosityParams &p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]])
{
    if (outside(gid, velocityOut)) {
        return;
    }
    SimGrid g = gridOf(velocityIn);
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;
    if (uint((i + j) & 1) == p.parity) {
        float2 s = source.read(gid).xy;
        if (i > 0) {
            // u: the left neighbour face may be the left wall (0); past the right edge is the right wall (0).
            float sum = velocityIn.read(uint2(i - 1, j)).x;
            float count = 2.0f;
            if (i + 1 < g.w) { sum += velocityIn.read(uint2(i + 1, j)).x; }
            if (j > 0) { sum += velocityIn.read(uint2(i, j - 1)).x; count += 1.0f; }
            if (j + 1 < g.h) { sum += velocityIn.read(uint2(i, j + 1)).x; count += 1.0f; }
            v.x = (s.x + p.alpha * sum) / (1.0f + p.alpha * count);
        }
        if (j > 0) {
            // v: the same with rows and columns swapped.
            float sum = velocityIn.read(uint2(i, j - 1)).y;
            float count = 2.0f;
            if (j + 1 < g.h) { sum += velocityIn.read(uint2(i, j + 1)).y; }
            if (i > 0) { sum += velocityIn.read(uint2(i - 1, j)).y; count += 1.0f; }
            if (i + 1 < g.w) { sum += velocityIn.read(uint2(i + 1, j)).y; count += 1.0f; }
            v.y = (s.y + p.alpha * sum) / (1.0f + p.alpha * count);
        }
    }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// The same solve, fused: up to ViscosityTileIterations full sweeps per dispatch, in threadgroup
// memory, as the ink spread does (step 3.5). Each threadgroup loads its tile plus a halo of
// 2 × iterations + 1 cells and only updates a cell while its value can still reach the tile, so
// the tile ends exactly as after the same sweeps over the whole grid.
constant int ViscosityTile = 24;                                    // must match FluidSimulation.viscosityTile
constant int ViscosityTileIterations = 4;                           // must match FluidSimulation.viscosityTileIterations
constant int ViscosityHalo = 2 * ViscosityTileIterations + 1;       // 9
constant int ViscosityRegion = ViscosityTile + 2 * ViscosityHalo;   // 42
constant int ViscosityBlocks = ViscosityRegion / 2;                 // 21
constant int ViscosityThreads = ViscosityBlocks * ViscosityBlocks;  // 441: a 2×2 block each; must match FluidSimulation.viscosityThreads

// One face pair of the solve, kept in registers by the thread that owns it.
struct ViscosityCell {
    float2 scaledSource;   // source / (1 + alpha × n), per component
    float2 scaledAlpha;    // alpha / (1 + alpha × n)
    bool2 active;          // false on a wall face (kept 0) and outside the grid
    int reach;             // updated in passes < reach; -1 outside the grid
    int index;             // in threadgroup memory
    int2 position;         // on the sim grid
};

static ViscosityCell makeViscosityCell(FieldIn velocity, FieldIn source, int lx, int ly, int2 origin, SimGrid g,
                                       float alpha, threadgroup half2 *x)
{
    ViscosityCell cell;
    int2 p = origin + int2(lx, ly);
    bool inside = p.x >= 0 && p.y >= 0 && p.x < g.w && p.y < g.h;
    float2 s = inside ? source.read(uint2(p)).xy : float2(0.0f);
    cell.index = ly * ViscosityRegion + lx;
    x[cell.index] = half2(inside ? velocity.read(uint2(p)).xy : float2(0.0f));
    // Neighbours counted as in viscositySweep: across a wall (outside the grid in the component's
    // own direction) they count and hold 0; along a wall they do not count.
    float countU = 2.0f + float(p.y > 0) + float(p.y < g.h - 1);
    float countV = 2.0f + float(p.x > 0) + float(p.x < g.w - 1);
    float2 scale = 1.0f / (1.0f + alpha * float2(countU, countV));
    cell.scaledSource = s * scale;
    cell.scaledAlpha = alpha * scale;
    cell.active = bool2(inside && p.x > 0, inside && p.y > 0);
    cell.reach = inside ? min(min(lx, ly), min(ViscosityRegion - 1 - lx, ViscosityRegion - 1 - ly)) : -1;
    cell.position = p;
    return cell;
}

static void relaxViscosity(threadgroup half2 *x, thread const ViscosityCell &cell, int pass)
{
    if (cell.reach <= pass) {
        return;
    }
    int k = cell.index;
    float2 sum = float2(x[k - 1]) + float2(x[k + 1]) + float2(x[k - ViscosityRegion]) + float2(x[k + ViscosityRegion]);
    float2 solved = fma(cell.scaledAlpha, sum, cell.scaledSource);
    x[k] = half2(select(float2(x[k]), solved, cell.active));
}

static void writeViscosityCell(threadgroup half2 *x, thread const ViscosityCell &cell, int2 tileOrigin, SimGrid g,
                               FieldOut result)
{
    int2 t = cell.position - tileOrigin;
    if (t.x < 0 || t.y < 0 || t.x >= ViscosityTile || t.y >= ViscosityTile || cell.position.x >= g.w || cell.position.y >= g.h) {
        return;
    }
    result.write(float4(float2(x[cell.index]), 0.0f, 0.0f), uint2(cell.position));
}

// p.parity holds the number of full sweeps, 1 to ViscosityTileIterations.
[[max_total_threads_per_threadgroup(ViscosityThreads)]]
kernel void viscosityTile(FieldIn velocity [[texture(0)]],
                          FieldIn source [[texture(1)]],
                          FieldOut result [[texture(2)]],
                          constant ViscosityParams &p [[buffer(0)]],
                          uint2 group [[threadgroup_position_in_grid]],
                          uint lane [[thread_index_in_threadgroup]])
{
    threadgroup half2 x[ViscosityRegion * ViscosityRegion];
    SimGrid g = gridOf(velocity);
    // origin.x + origin.y is even, so a cell's colour, (i + j) & 1, is (lx + ly) & 1.
    int2 tileOrigin = int2(group) * ViscosityTile;
    int2 origin = tileOrigin - ViscosityHalo;
    int bx = int(lane % ViscosityBlocks) * 2;
    int by = int(lane / ViscosityBlocks) * 2;
    ViscosityCell red0 = makeViscosityCell(velocity, source, bx, by, origin, g, p.alpha, x);
    ViscosityCell red1 = makeViscosityCell(velocity, source, bx + 1, by + 1, origin, g, p.alpha, x);
    ViscosityCell black0 = makeViscosityCell(velocity, source, bx + 1, by, origin, g, p.alpha, x);
    ViscosityCell black1 = makeViscosityCell(velocity, source, bx, by + 1, origin, g, p.alpha, x);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    int sweeps = min(int(p.parity), ViscosityTileIterations);
    for (int pass = 0; pass < 2 * sweeps; pass += 2) {
        relaxViscosity(x, red0, pass);
        relaxViscosity(x, red1, pass);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        relaxViscosity(x, black0, pass + 1);
        relaxViscosity(x, black1, pass + 1);
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    writeViscosityCell(x, red0, tileOrigin, g, result);
    writeViscosityCell(x, red1, tileOrigin, g, result);
    writeViscosityCell(x, black0, tileOrigin, g, result);
    writeViscosityCell(x, black1, tileOrigin, g, result);
}

// MARK: - Multigrid pressure solve

// The pressure equation on every level: sum over the in-grid neighbours n of (x_n - x_i) = b_i.
// Only in-grid neighbours count, so the walls are Neumann (zero pressure gradient across them,
// which keeps the wall faces at zero after the gradient is subtracted). On the finest level b is
// the divergence; on a coarser level of spacing H (in fine cells) the same stencil holds with b the
// restricted residual × 4 per level, as the stencil is H² × the Laplacian.

struct MultigridParams {
    uint parity;   // smoothing: which cells this sweep updates, (i + j) & 1
    float scale;   // mgScale: the warm start's factor
    float padding0;
    float padding1;
};

using LevelIn = texture2d<float, access::read>;
using LevelOut = texture2d<float, access::write>;
using LevelInOut = texture2d<float, access::read_write>;

static int2 levelSize(LevelInOut x) { return int2(x.get_width(), x.get_height()); }

// Neighbour sum and count of in-grid neighbours of cell c.
static float2 neighbourSum(LevelInOut x, int2 c, int2 n)
{
    float sum = 0.0f, count = 0.0f;
    if (c.x > 0)       { sum += x.read(uint2(c.x - 1, c.y)).x; count += 1.0f; }
    if (c.x < n.x - 1) { sum += x.read(uint2(c.x + 1, c.y)).x; count += 1.0f; }
    if (c.y > 0)       { sum += x.read(uint2(c.x, c.y - 1)).x; count += 1.0f; }
    if (c.y < n.y - 1) { sum += x.read(uint2(c.x, c.y + 1)).x; count += 1.0f; }
    return float2(sum, count);
}

// Multiplies the pressure by the warm start's factor.
kernel void mgScale(LevelInOut x [[texture(0)]],
                    constant MultigridParams &p [[buffer(0)]],
                    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= x.get_width() || gid.y >= x.get_height()) {
        return;
    }
    x.write(x.read(gid) * p.scale, gid);
}

// One colour of a red-black Gauss-Seidel sweep, in place: a cell of this colour reads only cells
// of the other colour.
kernel void mgSmooth(LevelInOut x [[texture(0)]],
                     LevelIn b [[texture(1)]],
                     constant MultigridParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]])
{
    int2 n = levelSize(x);
    int2 c = int2(gid);
    if (c.x >= n.x || c.y >= n.y || uint((c.x + c.y) & 1) != p.parity) {
        return;
    }
    float2 s = neighbourSum(x, c, n);
    x.write(float4((s.x - b.read(gid).x) / s.y), gid);
}

// r = b - A x.
kernel void mgResidual(LevelInOut x [[texture(0)]],
                       LevelIn b [[texture(1)]],
                       LevelOut r [[texture(2)]],
                       uint2 gid [[thread_position_in_grid]])
{
    int2 n = levelSize(x);
    int2 c = int2(gid);
    if (c.x >= n.x || c.y >= n.y) {
        return;
    }
    float2 s = neighbourSum(x, c, n);
    float ax = s.x - s.y * x.read(gid).x;
    r.write(float4(b.read(gid).x - ax), gid);
}

// Full weighting for cell-centred grids: coarse cell I takes fine cells 2I-1 ... 2I+2 with weights
// 1, 3, 3, 1 in each direction (/64), so every fine cell gives exactly 1/4 of itself to the coarse
// level and the right-hand side keeps its sum (zero, as a Neumann problem needs). Beyond a wall the
// ghost cell mirrors the edge cell. A fine level with an odd number of cells has no cell under half
// of its last coarse cell: that phantom cell gives nothing (mirroring it would count the edge cell
// twice, and the coarse problem would no longer sum to zero and drift). The result is × 4: the
// coarse stencil is (2h)² × the Laplacian.
static float2 restrictTap(int index, int n)
{
    // (index, weight factor): mirrored at the low wall and at an even high wall, dropped past an odd one.
    if (index < 0) { return float2(0.0f, 1.0f); }
    if (index < n) { return float2(float(index), 1.0f); }
    return (n & 1) == 0 ? float2(float(n - 1), 1.0f) : float2(0.0f, 0.0f);
}

kernel void mgRestrict(LevelIn fine [[texture(0)]],
                       LevelOut coarse [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= coarse.get_width() || gid.y >= coarse.get_height()) {
        return;
    }
    int2 n = int2(fine.get_width(), fine.get_height());
    const float w[4] = { 1.0f, 3.0f, 3.0f, 1.0f };
    float sum = 0.0f;
    for (int b = 0; b < 4; b++) {
        float2 y = restrictTap(int(gid.y) * 2 - 1 + b, n.y);
        for (int a = 0; a < 4; a++) {
            float2 x = restrictTap(int(gid.x) * 2 - 1 + a, n.x);
            sum += w[a] * w[b] * x.y * y.y * fine.read(uint2(uint(x.x), uint(y.x))).x;
        }
    }
    coarse.write(float4(sum * (4.0f / 64.0f)), gid);
}

// Bilinear prolongation of the coarse correction, added to the fine level. Fine cell i sits at
// coarse coordinate i / 2 - 0.25 (cell centres); coarse indices clamp at the walls.
kernel void mgProlong(LevelIn coarse [[texture(0)]],
                      LevelInOut fine [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= fine.get_width() || gid.y >= fine.get_height()) {
        return;
    }
    int2 n = int2(coarse.get_width(), coarse.get_height());
    float2 u = float2(gid) * 0.5f - 0.25f;
    int2 i0 = int2(floor(u));
    float2 f = u - float2(i0);
    int2 a = clamp(i0, int2(0), n - 1);
    int2 b = clamp(i0 + 1, int2(0), n - 1);
    float value = mix(mix(coarse.read(uint2(a.x, a.y)).x, coarse.read(uint2(b.x, a.y)).x, f.x),
                      mix(coarse.read(uint2(a.x, b.y)).x, coarse.read(uint2(b.x, b.y)).x, f.x), f.y);
    fine.write(fine.read(gid) + value, gid);
}

constant int MultigridCoarseCells = 1024;      // must hold the coarsest level (FluidSimulation.multigridCoarseLimit)
constant int MultigridCoarseSweeps = 30;       // must match FluidSimulation.multigridCoarseSweeps

// The coarsest level in one threadgroup, from zero: its right-hand side less its mean (a Neumann
// problem is solvable only then; the mean is a restriction rounding), then 30 red-black sweeps in
// threadgroup memory, over-relaxed with the optimal factor 2 / (1 + sin(π / N)) for its long side N.
// Plain Gauss-Seidel would shrink the smoothest error on 22 × 12 cells only to about half in 30
// sweeps; over-relaxed, to about 1e-4. One thread per cell.
[[max_total_threads_per_threadgroup(MultigridCoarseCells)]]
kernel void mgCoarseSolve(LevelIn b [[texture(0)]],
                          LevelOut x [[texture(1)]],
                          uint lane [[thread_index_in_threadgroup]],
                          uint lanes [[threads_per_threadgroup]])
{
    threadgroup float values[MultigridCoarseCells];
    threadgroup float partial[MultigridCoarseCells];
    int2 n = int2(b.get_width(), b.get_height());
    int count = n.x * n.y;
    int k = int(lane);
    bool active = k < count;
    int2 c = int2(k % n.x, k / n.x);
    float rhs = active ? b.read(uint2(c)).x : 0.0f;

    // Mean of b by a tree sum.
    partial[k] = rhs;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 1; stride < lanes; stride *= 2) {
        float other = (lane % (2 * stride) == 0 && lane + stride < lanes) ? partial[lane + stride] : 0.0f;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        partial[lane] += other;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    rhs -= partial[0] / float(count);
    values[k] = 0.0f;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float neighbours = float(c.x > 0) + float(c.x < n.x - 1) + float(c.y > 0) + float(c.y < n.y - 1);
    int colour = (c.x + c.y) & 1;
    float omega = 2.0f / (1.0f + sin(M_PI_F / float(max(n.x, n.y))));
    for (int sweep = 0; sweep < MultigridCoarseSweeps; sweep++) {
        for (int parity = 0; parity < 2; parity++) {
            if (active && colour == parity) {
                float sum = 0.0f;
                if (c.x > 0)       { sum += values[k - 1]; }
                if (c.x < n.x - 1) { sum += values[k + 1]; }
                if (c.y > 0)       { sum += values[k - n.x]; }
                if (c.y < n.y - 1) { sum += values[k + n.x]; }
                values[k] = mix(values[k], (sum - rhs) / neighbours, omega);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
    if (active) {
        x.write(float4(values[k]), uint2(c));
    }
}
