#include <metal_stdlib>
using namespace metal;

// Oil on water, seen from above (step 3.41).
//
// The four ink slots hold the oil: a slot's density is the fraction of the cell filled with oil of
// that slot's colour, and their sum φ is the oil fraction (0 water, 1 oil). The ink advection moves
// the oil with the flow and its balance holds each slot's total, so oil volume is kept. Two passes
// here make it behave like oil:
//
// 1. Sharpening (oilSharpen, on the dye grid). Advection smears an interface a little every step.
//    We keep it sharp with the conservative phase-field equation of Chiu & Lin (2011),
//        ∂φ/∂τ = ∇·( ε∇φ − φ(1−φ) n̂ ),   n̂ = ∇φ̃ / |∇φ̃|  (φ̃: φ lightly smoothed),
//    run for a little pseudo-time τ each step. The compression term φ(1−φ)n̂ pushes oil up its own
//    gradient, into the interface; the diffusion term ε∇φ spreads it. They balance in the profile
//    φ = ½(1 + tanh(x / 2ε)), whose 10–90% width is 2ε·2·atanh(0.8) ≈ 4.4ε dye texels and whose
//    tail falls as e^(−x/ε) into the water. The update is written as fluxes through cell faces, each
//    face's flux computed the same way from both sides, so oil is only moved, never made or lost:
//    the scheme is conservative by construction. With central differences φ stays within 0...1 when
//    ε ≥ ½ texel. The compression flux carries the colour at the face (the mean of the two cells'),
//    so colours only move with oil; the diffusion flux is per slot, so where
//    oil meets oil the colours blend, and where oil meets water nothing but oil moves.
//
// 2. Surface tension (oilFraction + oilSurfaceTension, on the sim grid). The continuum surface force
//    of Brackbill et al. (1992), f = σ κ ∇φ, κ = −∇·n̂, on a smoothed copy of φ at sim resolution.
//    It pulls the interface toward constant curvature: oil gathers into round lenses, touching drops
//    pull their neck open and merge into one rounder lens, and ribbons too thin to hold their
//    curvature pull apart into drops. The pressure solve that follows removes the force's
//    gradient part, leaving the flow that rounds the shapes.

// Must match ShaderTypes.swift.
struct OilSharpenParams {
    float epsilon;   // ε, dye texels
    float dtau;      // pseudo-time per pass, dye texels
    uint seed;       // differs every pass, for the rounding below
    float padding0;
};

// Must match ShaderTypes.swift.
struct OilForceParams {
    float strength;  // σ × dt, in sim texels cubed per second
    float padding0;
    float padding1;
    float padding2;
};

// Ink is stored as half floats. Rounding each result to the nearest half is biased here: a full
// cell's small loss to a thin neighbour is often below half its spacing and rounds away, while the
// thin cell keeps its gain, so oil would be made from nothing and pile up just outside every drop.
// So each value rounds up or down at random, with the chance of rounding up equal to how far it lies
// toward the half above: on average every flux arrives whole.
static float oilHash(uint2 p, uint seed, uint channel)
{
    uint h = p.x * 0x8da6b343u ^ p.y * 0xd8163841u ^ seed * 0xcb1ab31fu ^ channel * 0x165667b1u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return float(h >> 8) * (1.0f / 16777216.0f);
}

static float stochasticHalf(float value, float random)
{
    half nearest = half(value);
    float stored = float(nearest);
    if (stored == value || !isfinite(stored)) {
        return stored;
    }
    half other = nextafter(nearest, stored < value ? half(INFINITY) : half(-INFINITY));
    float low = min(stored, float(other)), high = max(stored, float(other));
    return random < (value - low) / (high - low) ? high : low;
}

static float4 inkAt(texture2d<float, access::read> ink, int2 p, int2 size)
{
    return ink.read(uint2(clamp(p, int2(0), size - 1)));
}

// Step C5d (docs/16 section 4, option C): the field carries colour instead of four slots: rgb is
// the oil's absorbance times its amount (Σ K φᵢ) and a its amount φ. Off (the default): exactly
// the slot kernels. The sharpening's face flux needs no change: (ink_c + ink_n) / (φ_c + φ_n) is
// then the face's mean absorbance per unit of oil in rgb and 1 in a, so φ is compressed exactly as
// in slots and the colour moves with it.
constant bool OilCarriedConstant [[function_constant(21)]];
constant bool OilCarried = is_function_constant_defined(OilCarriedConstant) ? OilCarriedConstant : false;
// Step OL1: the diffusion carries the colour of the side the oil comes from (faceFlux). A constant,
// so the kernels without it are the kernels as they were.
constant bool OilLensFluxConstant [[function_constant(22)]];
constant bool OilLensFlux = is_function_constant_defined(OilLensFluxConstant) ? OilLensFluxConstant : false;

static float oilOf(float4 ink)
{
    if (OilCarried) {
        return ink.w;
    }
    return ink.x + ink.y + ink.z + ink.w;
}

// Carried colour rounds its four channels with one random number, so they round up and down
// together and a texel keeps its hue (as the carried liquids' advection does, step D1).
static uint oilChannel(uint channel)
{
    return OilCarried ? 0u : channel;
}

// Oil per slot flowing into cell c through its face with neighbour n (unit step d from c to n).
// `gd` is the smoothed φ's difference across the face and `gt` its difference along the face (both
// per texel): the interface normal comes from the smoothed field (oilSmooth), so that noise cannot
// turn it. With the raw field a bump of one texel, however small, pulls oil from all around it at
// full strength (the normal is a unit vector), and tails and edges wrinkle into specks.
// Flux into c = ε(ink_n − ink_c) − φ_f(1 − φ_f)(n̂·d) × the colour at the face,
// (ink_c + ink_n) / (φ_c + φ_n). With ε ≥ ½ texel and dτ ≤ ¼ every slot stays at or above 0: a slot
// on one side only loses at most (ε + ½) of itself per face and pseudo-time, and one coming in
// from the other side gains ε − (1 − φ_f)/2 ≥ 0 of it (Chiu & Lin's bound, per colour).
static float4 faceFlux(float4 inkC, float4 inkN, float gd, float gt, constant OilSharpenParams &p, float sC = 0.0f)
{
    float phiC = oilOf(inkC);
    float phiN = oilOf(inkN);
    float normal = gd * rsqrt(gd * gd + gt * gt + 1e-12f);
    float phiF = saturate(0.5f * (phiC + phiN));
    // Positive: oil leaves c toward n (it climbs toward n, where there is more oil).
    float compression = phiF * (1.0f - phiF) * normal;
    float4 colour = (inkC + inkN) / max(phiC + phiN, 1e-6f);
    if (OilLensFlux) {
        // Step OL1: oil moves in the colour of the side it comes from, so where oil meets oil of
        // another colour (no oil gradient) nothing crosses and each keeps its own: a drop inside a
        // drop stays its own lens. Same colours mix as before.
        // Step OL2: water trapped inside oil fills from the oil around it, by extra diffusion and
        // no compression, so two bodies merging leave no pockets along their seam to roll up into
        // a swirl. A pocket is a cell far emptier than the oil around it (its φ well under its
        // smoothed φ, which is high); along an edge φ and its smoothed value agree, so edges keep
        // their sharpening.
        float sN = sC + gd;
        float inside = smoothstep(0.09f, 0.2f, max(sC - phiC, sN - phiN));
        float4 donor = phiN > phiC ? inkN / max(phiN, 1e-6f) : inkC / max(phiC, 1e-6f);
        return (p.epsilon + 0.5f * inside) * (phiN - phiC) * donor - compression * (1.0f - inside) * colour;
    }
    return p.epsilon * (inkN - inkC) - compression * colour;
}

// The oil fraction smoothed by a 3 × 3 binomial filter, for the sharpening's normals.
kernel void oilSmooth(texture2d<float, access::read> ink [[texture(0)]],
                      texture2d<float, access::write> smooth [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]])
{
    int2 size = int2(ink.get_width(), ink.get_height());
    if (gid.x >= uint(size.x) || gid.y >= uint(size.y)) {
        return;
    }
    float sum = 0.0f;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float weight = float((2 - abs(dx)) * (2 - abs(dy)));
            sum += weight * oilOf(inkAt(ink, int2(gid) + int2(dx, dy), size));
        }
    }
    smooth.write(float4(sum / 16.0f), gid);
}

static float smoothAt(texture2d<float, access::read> smooth, int2 p, int2 size)
{
    return smooth.read(uint2(clamp(p, int2(0), size - 1))).x;
}

kernel void oilSharpen(texture2d<float, access::read> inkIn [[texture(0)]],
                       texture2d<float, access::write> inkOut [[texture(1)]],
                       texture2d<float, access::read> smooth [[texture(2)]],
                       constant OilSharpenParams &params [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]])
{
    int2 size = int2(inkIn.get_width(), inkIn.get_height());
    if (gid.x >= uint(size.x) || gid.y >= uint(size.y)) {
        return;
    }
    int2 c = int2(gid);
    float s[3][3];
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            s[dy + 1][dx + 1] = smoothAt(smooth, c + int2(dx, dy), size);
        }
    }
    float4 centre = inkIn.read(gid);
    float4 change = float4(0.0f);
    // Walls: no flux through the canvas edges. Along each face, the smoothed φ's difference is the
    // mean of the central differences of the two cells it separates.
    if (c.x + 1 < size.x) {
        change += faceFlux(centre, inkAt(inkIn, c + int2(1, 0), size), s[1][2] - s[1][1],
                           0.25f * (s[2][1] - s[0][1] + s[2][2] - s[0][2]), params, s[1][1]);
    }
    if (c.x > 0) {
        change += faceFlux(centre, inkAt(inkIn, c - int2(1, 0), size), s[1][0] - s[1][1],
                           0.25f * (s[2][1] - s[0][1] + s[2][0] - s[0][0]), params, s[1][1]);
    }
    if (c.y + 1 < size.y) {
        change += faceFlux(centre, inkAt(inkIn, c + int2(0, 1), size), s[2][1] - s[1][1],
                           0.25f * (s[1][2] - s[1][0] + s[2][2] - s[2][0]), params, s[1][1]);
    }
    if (c.y > 0) {
        change += faceFlux(centre, inkAt(inkIn, c - int2(0, 1), size), s[0][1] - s[1][1],
                           0.25f * (s[1][2] - s[1][0] + s[0][2] - s[0][0]), params, s[1][1]);
    }
    float4 next = max(centre + params.dtau * change, 0.0f);
    inkOut.write(float4(stochasticHalf(next.x, oilHash(gid, params.seed, oilChannel(0))),
                        stochasticHalf(next.y, oilHash(gid, params.seed, oilChannel(1))),
                        stochasticHalf(next.z, oilHash(gid, params.seed, oilChannel(2))),
                        stochasticHalf(next.w, oilHash(gid, params.seed, oilChannel(3)))), gid);
}

// Curvature on the dye grid, four times finer than the sim grid, where a drop of 25 px is 18
// texels across and the estimate is close to isotropic: κ = −∇·n̂ from the smoothed φ's normals at
// the four corners of each texel (1 / dye texels). Written with its weight w = |∇φ̃|, so the sim grid
// can average κ over each cell where the interface is (far from it κ means nothing).
static float2 smoothCornerNormal(texture2d<float, access::read> smooth, int2 p, int2 size)
{
    float a = smoothAt(smooth, p, size), b = smoothAt(smooth, p + int2(1, 0), size);
    float c = smoothAt(smooth, p + int2(0, 1), size), d = smoothAt(smooth, p + int2(1, 1), size);
    float2 g = 0.5f * float2(b + d - a - c, c + d - a - b);
    return g * rsqrt(dot(g, g) + 1e-10f);
}

// Step OL1: the corner normal from a 4 × 4 stencil: across the corner, the two cells on each side
// (−1, −1, 1, 1 over 4), weighted 1, 3, 3, 1 along it (the 2 × 2 one's weights are 0, 1, 1, 0 along
// and one cell each side across). Its error with the angle to the axes is far
// smaller, so a lone drop's κ is nearly the same all round and it is not pushed square.
static float2 roundCornerNormal(texture2d<float, access::read> smooth, int2 p, int2 size)
{
    const float t[4] = {1.0f, 3.0f, 3.0f, 1.0f};
    float2 g = float2(0.0f);
    for (int k = 0; k < 4; k++) {
        int o = k - 1;
        g.x += t[k] * (smoothAt(smooth, p + int2(1, o), size) + smoothAt(smooth, p + int2(2, o), size)
                     - smoothAt(smooth, p + int2(0, o), size) - smoothAt(smooth, p + int2(-1, o), size));
        g.y += t[k] * (smoothAt(smooth, p + int2(o, 1), size) + smoothAt(smooth, p + int2(o, 2), size)
                     - smoothAt(smooth, p + int2(o, 0), size) - smoothAt(smooth, p + int2(o, -1), size));
    }
    g *= 0.125f * 0.25f;
    return g * rsqrt(dot(g, g) + 1e-10f);
}

kernel void oilCurvature(texture2d<float, access::read> smooth [[texture(0)]],
                         texture2d<float, access::write> curvatureOut [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]])
{
    int2 size = int2(smooth.get_width(), smooth.get_height());
    if (gid.x >= uint(size.x) || gid.y >= uint(size.y)) {
        return;
    }
    int2 p = int2(gid);
    float2 se = smoothCornerNormal(smooth, p, size);                 // corner (x + ½, y + ½)
    float2 sw = smoothCornerNormal(smooth, p - int2(1, 0), size);    // (x − ½, y + ½)
    float2 ne = smoothCornerNormal(smooth, p - int2(0, 1), size);    // (x + ½, y − ½)
    float2 nw = smoothCornerNormal(smooth, p - int2(1, 1), size);    // (x − ½, y − ½)
    float divergence = 0.5f * (se.x + ne.x - sw.x - nw.x) + 0.5f * (se.y + sw.y - ne.y - nw.y);
    float gx = 0.5f * (smoothAt(smooth, p + int2(1, 0), size) - smoothAt(smooth, p - int2(1, 0), size));
    float gy = 0.5f * (smoothAt(smooth, p + int2(0, 1), size) - smoothAt(smooth, p - int2(0, 1), size));
    float weight = sqrt(gx * gx + gy * gy);
    curvatureOut.write(float4(-divergence * weight, weight, 0.0f, 0.0f), gid);
}

// Step OL1: as oilCurvature, with the rounder corner normals (lone drops stay round).
kernel void oilCurvatureRound(texture2d<float, access::read> smooth [[texture(0)]],
                              texture2d<float, access::write> curvatureOut [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]])
{
    int2 size = int2(smooth.get_width(), smooth.get_height());
    if (gid.x >= uint(size.x) || gid.y >= uint(size.y)) {
        return;
    }
    int2 p = int2(gid);
    float2 se = roundCornerNormal(smooth, p, size);
    float2 sw = roundCornerNormal(smooth, p - int2(1, 0), size);
    float2 ne = roundCornerNormal(smooth, p - int2(0, 1), size);
    float2 nw = roundCornerNormal(smooth, p - int2(1, 1), size);
    float divergence = 0.5f * (se.x + ne.x - sw.x - nw.x) + 0.5f * (se.y + sw.y - ne.y - nw.y);
    float gx = 0.5f * (smoothAt(smooth, p + int2(1, 0), size) - smoothAt(smooth, p - int2(1, 0), size));
    float gy = 0.5f * (smoothAt(smooth, p + int2(0, 1), size) - smoothAt(smooth, p - int2(0, 1), size));
    float weight = sqrt(gx * gx + gy * gy);
    curvatureOut.write(float4(-divergence * weight, weight, 0.0f, 0.0f), gid);
}

// At sim resolution: r, the oil fraction smoothed over about two sim cells (an 8 × 8 box of dye
// texels from 16 bilinear samples); g, the curvature averaged over the same box, weighted by the
// interface (in 1 / sim texels).
kernel void oilFraction(texture2d<float, access::sample> ink [[texture(0)]],
                        texture2d<float, access::sample> curvature [[texture(1)]],
                        texture2d<float, access::write> phiOut [[texture(2)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= phiOut.get_width() || gid.y >= phiOut.get_height()) {
        return;
    }
    constexpr sampler linear(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 dyeSize = float2(ink.get_width(), ink.get_height());
    float2 uv = (float2(gid) + 0.5f) / float2(phiOut.get_width(), phiOut.get_height());
    float sum = 0.0f;
    float2 bent = float2(0.0f);
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            float2 at = uv + (float2(x, y) - 1.5f) / dyeSize;
            sum += oilOf(ink.sample(linear, at));
            bent += curvature.sample(linear, at).xy;
        }
    }
    float dyePerSim = dyeSize.y / float(phiOut.get_height());
    float kappa = bent.y > 1e-3f ? bent.x / bent.y * dyePerSim : 0.0f;
    phiOut.write(float4(sum / 16.0f, kappa, 0.0f, 0.0f), gid);
}

static float phiAt(texture2d<float, access::read> phi, int i, int j)
{
    int2 size = int2(phi.get_width(), phi.get_height());
    return phi.read(uint2(clamp(int2(i, j), int2(0), size - 1))).x;
}

static float curvature(texture2d<float, access::read> phi, int i, int j)
{
    int2 size = int2(phi.get_width(), phi.get_height());
    return phi.read(uint2(clamp(int2(i, j), int2(0), size - 1))).y;
}

// σ κ ∇φ on the staggered velocity: the x velocity on the left face of each cell and the y
// velocity on its top face, with κ averaged over the two cells the face separates.
kernel void oilSurfaceTension(texture2d<float, access::read> velocityIn [[texture(0)]],
                              texture2d<float, access::read> phi [[texture(1)]],
                              texture2d<float, access::write> velocityOut [[texture(2)]],
                              constant OilForceParams &params [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= velocityOut.get_width() || gid.y >= velocityOut.get_height()) {
        return;
    }
    int i = int(gid.x);
    int j = int(gid.y);
    float2 v = velocityIn.read(gid).xy;
    float here = phiAt(phi, i, j);
    float kappa = curvature(phi, i, j);
    if (i > 0) {
        float left = phiAt(phi, i - 1, j);
        v.x += params.strength * 0.5f * (kappa + curvature(phi, i - 1, j)) * (here - left);
    }
    if (j > 0) {
        float up = phiAt(phi, i, j - 1);
        v.y += params.strength * 0.5f * (kappa + curvature(phi, i, j - 1)) * (here - up);
    }
    v = clamp(v, -1000.0f, 1000.0f);
    if (i == 0) { v.x = 0.0f; }
    if (j == 0) { v.y = 0.0f; }
    velocityOut.write(float4(v, 0.0f, 0.0f), gid);
}

// MARK: - Two sharpening passes in one dispatch

// Most of the canvas is clean water, where the sharpening changes nothing (φ = 0 all around gives
// no flux). So it runs only on the 32 × 32 tiles that hold oil and the tiles next to them (oil moves
// at most one texel per pass, far less than a tile in a step's passes): oilTileFlags marks tiles
// with any oil, oilTileList lists each marked tile's neighbourhood for an indirect dispatch, and
// oilSharpenTwice runs two passes on each listed tile in threadgroup memory, from a 40 × 40 load (a
// halo of 4: each pass needs the smoothed φ one texel around and the ink two texels around), into a
// scratch field. The pairs alternate (step 3.61): the even ones read the ink and write the scratch
// field, the odd ones read the scratch field back (and, for an unlisted tile's cells in their halo,
// the ink, which no pass changes there) and write the ink. With an odd number of pairs,
// oilTileCommit copies the last pair's tiles back into the ink. Each pair reads exactly what it
// read when every pair's result was copied back (3.58 to 3.60), without the copies. Every cell's result is computed
// exactly as oilSmooth + oilSharpen would, including the clamped reads at the canvas edges and the
// per-cell random rounding, so tiles agree on their shared halos and the fluxes still cancel.
// Each pass's results wait in registers until every thread has read the pass's input, then replace
// it in the one ink tile (step 3.61): 16 KB of threadgroup memory (was 29 with a second ink tile),
// so two threadgroups fit on a GPU core at once.
constant int OilTile = 32;
constant int OilHalo = 4;
constant int OilLoad = OilTile + 2 * OilHalo;
// Cells of the load per thread, at the 16 × 16 threadgroups FluidSimulation dispatches.
constant int OilThreads = 256;
constant int OilPerThread = (OilLoad * OilLoad + OilThreads - 1) / OilThreads;

struct OilTileMemory {
    half4 ink[OilLoad][OilLoad];
    half smooth[OilLoad][OilLoad];
};

// Marks each tile holding any oil.
kernel void oilTileFlags(texture2d<float, access::read> ink [[texture(0)]],
                         device uchar *flags [[buffer(0)]],
                         uint2 group [[threadgroup_position_in_grid]],
                         uint2 groups [[threadgroups_per_grid]],
                         uint2 local [[thread_position_in_threadgroup]],
                         uint2 groupSize [[threads_per_threadgroup]])
{
    threadgroup atomic_uint any;
    if (local.x == 0 && local.y == 0) {
        atomic_store_explicit(&any, 0u, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    int2 size = int2(ink.get_width(), ink.get_height());
    int threads = int(groupSize.x * groupSize.y);
    int index = int(local.y * groupSize.x + local.x);
    bool found = false;
    for (int k = index; k < OilTile * OilTile && !found; k += threads) {
        int2 c = int2(group) * OilTile + int2(k % OilTile, k / OilTile);
        if (all(c < size) && oilOf(ink.read(uint2(c))) > 0.0f) {
            found = true;
        }
    }
    if (found) {
        atomic_store_explicit(&any, 1u, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (local.x == 0 && local.y == 0) {
        flags[group.y * groups.x + group.x] = uchar(atomic_load_explicit(&any, memory_order_relaxed));
    }
}

// Starts the list: no tiles, and the indirect dispatch's other two sizes 1.
kernel void oilTileReset(device atomic_uint *arguments [[buffer(0)]])
{
    atomic_store_explicit(&arguments[0], 0u, memory_order_relaxed);
    atomic_store_explicit(&arguments[1], 1u, memory_order_relaxed);
    atomic_store_explicit(&arguments[2], 1u, memory_order_relaxed);
}

// Lists every tile with oil in it or in a neighbouring tile; the count is the indirect dispatch's width.
kernel void oilTileList(device const uchar *flags [[buffer(0)]],
                        device atomic_uint *arguments [[buffer(1)]],
                        device uint2 *tiles [[buffer(2)]],
                        constant uint2 &count [[buffer(3)]],
                        device uchar *listed [[buffer(4)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= count.x || gid.y >= count.y) {
        return;
    }
    bool near = false;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 t = int2(gid) + int2(dx, dy);
            if (all(t >= 0) && all(t < int2(count)) && flags[uint(t.y) * count.x + uint(t.x)] != 0) {
                near = true;
            }
        }
    }
    listed[gid.y * count.x + gid.x] = uchar(near);
    if (near) {
        uint slot = atomic_fetch_add_explicit(&arguments[0], 1u, memory_order_relaxed);
        tiles[slot] = gid;
    }
}

// Copies the listed tiles from the scratch field back into the ink.
kernel void oilTileCommit(texture2d<float, access::read> scratch [[texture(0)]],
                          texture2d<float, access::write> ink [[texture(1)]],
                          device const uint2 *tiles [[buffer(0)]],
                          uint2 group [[threadgroup_position_in_grid]],
                          uint2 local [[thread_position_in_threadgroup]],
                          uint2 groupSize [[threads_per_threadgroup]])
{
    int2 size = int2(ink.get_width(), ink.get_height());
    int threads = int(groupSize.x * groupSize.y);
    int index = int(local.y * groupSize.x + local.x);
    int2 origin = int2(tiles[group.x]) * OilTile;
    for (int k = index; k < OilTile * OilTile; k += threads) {
        int2 c = origin + int2(k % OilTile, k / OilTile);
        if (all(c < size)) {
            ink.write(scratch.read(uint2(c)), uint2(c));
        }
    }
}

// `source` x: 1 when the pair reads the scratch field (inkIn) for listed tiles and inkOut, the ink,
// for the rest; y: tiles per row.
kernel void oilSharpenTwice(texture2d<float, access::read> inkIn [[texture(0)]],
                            texture2d<float, access::read_write> inkOut [[texture(1)]],
                            constant OilSharpenParams &params [[buffer(0)]],
                            device const uint2 *tiles [[buffer(1)]],
                            device const uchar *listed [[buffer(2)]],
                            constant uint2 &source [[buffer(3)]],
                            uint2 group [[threadgroup_position_in_grid]],
                            uint2 local [[thread_position_in_threadgroup]],
                            uint2 groupSize [[threads_per_threadgroup]])
{
    threadgroup OilTileMemory m;
    int2 size = int2(inkIn.get_width(), inkIn.get_height());
    int2 origin = int2(tiles[group.x]) * OilTile - OilHalo;
    int threads = int(groupSize.x * groupSize.y);
    int index = int(local.y * groupSize.x + local.x);
    // The tile cell holding global p's clamped neighbour: every read clamps to the canvas, as the
    // separate kernels' reads do.
    auto at = [&](int2 p) { return clamp(p, int2(0), size - 1) - origin; };

    for (int k = index; k < OilLoad * OilLoad; k += threads) {
        int2 cell = int2(k % OilLoad, k / OilLoad);
        uint2 from = uint2(clamp(origin + cell, int2(0), size - 1));
        uint2 tile = from / uint(OilTile);
        bool fresh = source.x == 0u || listed[tile.y * source.y + tile.x] != 0;
        m.ink[cell.y][cell.x] = half4(fresh ? inkIn.read(from) : inkOut.read(from));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (int pass = 0; pass < 2; pass++) {
        // The smoothed φ, one texel further in each pass.
        int lo = pass * 2 + 1, hi = OilLoad - 1 - (pass * 2 + 1);
        for (int k = index; k < OilLoad * OilLoad; k += threads) {
            int2 cell = int2(k % OilLoad, k / OilLoad);
            if (any(cell < lo) || any(cell > hi)) { continue; }
            int2 p = origin + cell;
            float sum = 0.0f;
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    int2 c = at(p + int2(dx, dy));
                    sum += float((2 - abs(dx)) * (2 - abs(dy))) * oilOf(float4(m.ink[c.y][c.x]));
                }
            }
            m.smooth[cell.y][cell.x] = half(sum / 16.0f);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // One sharpening pass on the cells whose neighbours' smoothed φ is known.
        int lo2 = lo + 1, hi2 = hi - 1;
        auto sharpened = [&](int2 cell) {
            int2 c = origin + cell;
            return all(cell >= lo2) && all(cell <= hi2) && all(c >= 0) && all(c < size);
        };
        half4 results[OilPerThread];
        for (int r = 0; r < OilPerThread; r++) {
            int k = index + r * threads;
            if (k >= OilLoad * OilLoad) { break; }
            int2 cell = int2(k % OilLoad, k / OilLoad);
            if (!sharpened(cell)) { continue; }
            int2 c = origin + cell;
            float s[3][3];
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    int2 q = at(c + int2(dx, dy));
                    s[dy + 1][dx + 1] = float(m.smooth[q.y][q.x]);
                }
            }
            auto inkAtTile = [&](int2 p) {
                int2 q = at(p);
                return float4(m.ink[q.y][q.x]);
            };
            float4 centre = inkAtTile(c);
            float4 change = float4(0.0f);
            if (c.x + 1 < size.x) {
                change += faceFlux(centre, inkAtTile(c + int2(1, 0)), s[1][2] - s[1][1],
                                   0.25f * (s[2][1] - s[0][1] + s[2][2] - s[0][2]), params, s[1][1]);
            }
            if (c.x > 0) {
                change += faceFlux(centre, inkAtTile(c - int2(1, 0)), s[1][0] - s[1][1],
                                   0.25f * (s[2][1] - s[0][1] + s[2][0] - s[0][0]), params, s[1][1]);
            }
            if (c.y + 1 < size.y) {
                change += faceFlux(centre, inkAtTile(c + int2(0, 1)), s[2][1] - s[1][1],
                                   0.25f * (s[1][2] - s[1][0] + s[2][2] - s[2][0]), params, s[1][1]);
            }
            if (c.y > 0) {
                change += faceFlux(centre, inkAtTile(c - int2(0, 1)), s[0][1] - s[1][1],
                                   0.25f * (s[1][2] - s[1][0] + s[0][2] - s[0][0]), params, s[1][1]);
            }
            float4 result = max(centre + params.dtau * change, 0.0f);
            uint seed = params.seed + uint(pass);
            uint2 g = uint2(c);
            result = float4(stochasticHalf(result.x, oilHash(g, seed, oilChannel(0))),
                            stochasticHalf(result.y, oilHash(g, seed, oilChannel(1))),
                            stochasticHalf(result.z, oilHash(g, seed, oilChannel(2))),
                            stochasticHalf(result.w, oilHash(g, seed, oilChannel(3))));
            results[r] = half4(result);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (int r = 0; r < OilPerThread; r++) {
            int k = index + r * threads;
            if (k >= OilLoad * OilLoad) { break; }
            int2 cell = int2(k % OilLoad, k / OilLoad);
            if (sharpened(cell)) {
                m.ink[cell.y][cell.x] = results[r];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    for (int k = index; k < OilTile * OilTile; k += threads) {
        int2 cell = int2(k % OilTile, k / OilTile) + OilHalo;
        int2 c = origin + cell;
        if (all(c >= 0) && all(c < size)) {
            inkOut.write(float4(m.ink[cell.y][cell.x]), uint2(c));
        }
    }
}
