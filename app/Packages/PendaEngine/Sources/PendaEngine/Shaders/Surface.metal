// Surfaces seen from above (step 3.15): paper with a thin layer of water on it, pigment carried in
// the water and pigment settled on the paper. After Curtis et al. 1997, "Computer-generated
// watercolor": a damped shallow-water flow confined to the wet area, pigment that settles where the
// water is shallow and the paper low, absorption into the paper, and evaporation that is faster at a
// wash's edge, so water and pigment flow outward and a dried wash is darker at its rim.
//
// Every field is on the dye grid. Water velocity is staggered: x is the velocity across a cell's
// right face, y across its bottom face, in cells per second. Water and pigment move as fluxes across
// faces (upwind), so what leaves one cell enters its neighbour exactly.

#include <metal_stdlib>
using namespace metal;

// Must match ShaderTypes.swift.
struct Splat {
    float2 position;
    float radius;
    uint kind;
    float4 value;
};

// Must match SurfaceParams in ShaderTypes.swift.
struct SurfaceParams {
    float dt;
    float gravity;          // cells/s² per unit of surface height difference between neighbours
    float damping;          // per second
    float maxSpeed;         // cells per second: at most a quarter of a cell's water leaves by one face per step
    float slope;            // surface height per unit of paper height
    float edgePush;         // surface height taken away where the wet area ends (blurred mask 0)
    float edgeEvaporation;  // extra evaporation at a wash's edge, as a multiple of the rate
    float absorbency;       // water soaked into the paper per second
    float capacity;         // water the paper holds when saturated
    float dryingRate;       // water evaporated per second
    float pinDepth;         // a wet edge moves on while the water next to it is deeper than this
    float wetThreshold;     // paper damper than this (0...1) counts as wet
    float capillary;        // dampness gained per second per unit of neighbouring water, across fibres
    float anisotropy;       // capillary bias along the fibres (x)
    float depositRate;      // per second
    float liftRate;         // per second
    float shallowDepth;     // pigment settles faster in water shallower than this
    float deepDepth;        // settled pigment lifts back in water deeper than this
    float granulation;      // paper height lowers settling by this much at the top of the tooth
    uint step;
    uint forceCount;
    float forceReach;       // force splats act out to this many radii
    float frontRoughness;   // how unevenly a wet edge moves on (log of its pinning depth's spread)
    float frontTexels;      // size of the paper's fixed unevenness for the wet edge, in cells
    float diffusion;        // share of the pigment difference crossing a face per pass, in deep water
    float dampSpread;       // the same into fully damp paper
    float rimSettle;        // settling is this many times faster at a wash's edge
    float backrun;          // backrun strength (step 3.23), 0 = none
    float4 granulates;      // 1 for each ink slot that granulates (step 3.22)
    float4 staining;        // share of what settles out of water that is fixed in the paper, per slot (step 3.24)
    float fibreWick;        // how much the long fibres (paper b) lower the wetting front's pinning depth (step 3.25)
    float fibreBase;        // fibre amount at which the pinning depth is unchanged: less holds the front back
    float wickRate;      // silk (step 3.39): damp wicking between wet cells, per second; 0 = paper
    float wickLevel;     // silk: neighbour damp that wets a dry cell
};

struct PaperGenParams {
    float featureTexels;    // tooth feature size, in dye texels
    float anisotropy;       // 0...1
    uint seed;
    float fibreLayer;       // 0...1: long fibres laid through the paper (step 3.25), 0 = none
    float fibreTexels;      // a long fibre's typical length, in dye texels
    float fibreWidth;       // its width, in dye texels
    float weaveTexels;      // silk (step 3.39): the plain weave's thread width in dye texels, 0 = paper
    float padding1;
};


constant uint SplatWetDisc = 6;
// Silk (step 3.39): a cell with more resist than this is a resist line: never wet, nothing lands on
// it, so water and pigment never cross it.
constant float ResistCell = 0.5f;
// The water flows over the cockle's broadest octave alone (step 3.17), round since 3.52.
// How fast a dab mixes its ink into water already on the paper, against the water it offers.
constant float BrushMix = 4.0f;

// MARK: - Half-float storage

// The same unbiased rounding as Fluid.metal: a value between two halves rounds up with the chance of
// how far it lies toward the upper one, so small per-step changes (evaporation, settling) are kept on
// average and totals of water and pigment do not drift.
static float hashUnit(uint2 p, uint step, uint channel)
{
    uint h = p.x * 0x8da6b343u ^ p.y * 0xd8163841u ^ step * 0xcb1ab31fu ^ channel * 0x165667b1u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return float(h >> 8) * (1.0f / 16777216.0f);
}

static float ditheredHalf(float value, float random)
{
    // Below the smallest normal half the GPU may flush to zero: dither between 0 and it instead, so
    // the thin tails of spreading pigment are kept on average too (step 3.16).
    constexpr float smallestNormal = 6.103515625e-5f;
    if (fabs(value) < smallestNormal) {
        return random < fabs(value) / smallestNormal ? copysign(smallestNormal, value) : 0.0f;
    }
    half nearest = half(value);
    float stored = float(nearest);
    if (stored == value || !isfinite(stored)) {
        return stored;
    }
    half other = nextafter(nearest, stored < value ? half(INFINITY) : half(-INFINITY));
    float low = min(stored, float(other)), high = max(stored, float(other));
    return random < (value - low) / (high - low) ? high : low;
}

static float4 ditheredHalf4(float4 value, uint2 gid, uint step, uint channel)
{
    return float4(ditheredHalf(value.x, hashUnit(gid, step, channel)),
                  ditheredHalf(value.y, hashUnit(gid, step, channel + 1)),
                  ditheredHalf(value.z, hashUnit(gid, step, channel + 2)),
                  ditheredHalf(value.w, hashUnit(gid, step, channel + 3)));
}

// MARK: - Paper

static float latticeHash(int2 p, uint seed)
{
    uint h = uint(p.x) * 0x8da6b343u ^ uint(p.y) * 0xd8163841u ^ seed * 0xcb1ab31fu;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return float(h >> 8) * (2.0f / 16777216.0f) - 1.0f;
}

static float valueNoise(float2 p, uint seed)
{
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    int2 c = int2(i);
    float a = latticeHash(c, seed), b = latticeHash(c + int2(1, 0), seed);
    float d = latticeHash(c + int2(0, 1), seed), e = latticeHash(c + int2(1, 1), seed);
    return mix(mix(a, b, u.x), mix(d, e, u.x), u.y);
}

static float fbm(float2 p, uint seed, uint octaves = 4)
{
    float sum = 0.0f, amplitude = 0.5f, norm = 0.0f;
    for (uint octave = 0; octave < octaves; octave++) {
        sum += amplitude * valueNoise(p, seed + octave * 17u);
        norm += amplitude;
        p = p * 2.03f + float2(17.1f, 9.3f);
        amplitude *= 0.5f;
    }
    return sum / norm;
}

static float2 rotated(float2 p, float angle)
{
    float c = cos(angle), s = sin(angle);
    return float2(c * p.x + s * p.y, -s * p.x + c * p.y);
}

// Value noise without the lattice's axes (step 3.52): the same lattice values as valueNoise,
// blended with a round Gaussian kernel over the 6 × 6 lattice points around p instead of the
// separable quintic, whose contours run along the grid's axes. Same layout of hills and hollows,
// round contours. RoundNoiseGain brings its spread back to valueNoise's.
constant float RoundNoiseSigma = 0.6f;
constant float RoundNoiseGain = 1.27f;
static float roundNoise(float2 p, uint seed)
{
    float2 base = floor(p);
    float sum = 0.0f;
    for (int y = -2; y <= 3; y++) {
        for (int x = -2; x <= 3; x++) {
            float2 c = base + float2(x, y);
            float2 d = p - c;
            sum += latticeHash(int2(c), seed) * exp(-dot(d, d) / (2.0f * RoundNoiseSigma * RoundNoiseSigma));
        }
    }
    return RoundNoiseGain * sum / (2.0f * M_PI_F * RoundNoiseSigma * RoundNoiseSigma);
}

// Long fibres (step 3.25, rice paper): thin, nearly straight, a few hundred pixels long, in every
// direction. Space is cut into cells one fibre long; each cell holds up to FibresPerCell fibres
// (fibreLayer of them on average), and a texel looks at the fibres of its cell and the eight
// around it. Returns 0...1: how much fibre lies under the texel.
constant int FibresPerCell = 8;

static float fibreMask(float2 p, constant PaperGenParams &params)
{
    float cellSize = params.fibreTexels;
    int2 cell = int2(floor(p / cellSize));
    float mask = 0.0f;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 c = cell + int2(dx, dy);
            uint base = (uint(c.x) * 73856093u) ^ (uint(c.y) * 19349663u) ^ (params.seed * 83492791u);
            for (int k = 0; k < FibresPerCell; k++) {
                uint2 h = uint2(base + uint(k) * 2654435761u, base ^ (uint(k + 1) * 40503u));
                float r0 = hashUnit(h, 11u, 0u), r1 = hashUnit(h, 11u, 1u), r2 = hashUnit(h, 11u, 2u);
                float r3 = hashUnit(h, 11u, 3u), r4 = hashUnit(h, 11u, 4u), r5 = hashUnit(h, 11u, 5u);
                if (r5 >= params.fibreLayer) {
                    continue;
                }
                float2 centre = (float2(c) + float2(r0, r1)) * cellSize;
                float angle = r2 * M_PI_F;
                float half_ = 0.5f * cellSize * (0.5f + 0.7f * r3);
                float2 along = float2(cos(angle), sin(angle));
                float2 d = p - centre;
                float t = clamp(dot(d, along), -half_, half_);
                // A gentle bow: the fibre bends sideways by up to 4% of its length.
                float s = t / half_;
                float bow = (r4 - 0.5f) * 0.16f * half_ * (1.0f - s * s);
                float2 nearest = centre + along * t + float2(-along.y, along.x) * bow;
                float dist = length(p - nearest);
                // Thinner and fainter toward its ends.
                float taper = 1.0f - 0.6f * s * s;
                float w = params.fibreWidth * (0.7f + 0.3f * taper);
                mask = max(mask, (0.6f + 0.4f * r4) * taper * (1.0f - smoothstep(0.35f * w, w, dist)));
            }
        }
    }
    return mask;
}

// The paper's height 0...1, made once per canvas: an isotropic tooth, two families of fibres
// stretched along their direction (most of them near horizontal), and a gentle large-scale cockle.
// g holds the broad height the water flows over: the cockle's broadest octave, so standing water gathers in the
// paper's gentle hollows, not in every pit of the tooth (step 3.16: that drained the last water of a
// drying wash, and its pigment, into the tooth and left the wash speckled).
kernel void paperGenerate(texture2d<float, access::write> paper [[texture(0)]],
                          texture2d<float, access::write> fibreOut [[texture(1)]],
                          constant PaperGenParams &params [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= paper.get_width() || gid.y >= paper.get_height()) {
        return;
    }
    float2 p = float2(gid) + 0.5f;
    float f = params.featureTexels;
    float stretch = 1.0f + 7.0f * params.anisotropy;
    float tooth = fbm(p / f, params.seed);
    float2 q1 = rotated(p, 0.21f);
    float2 q2 = rotated(p, -0.62f);
    float fibres = 0.65f * fbm(float2(q1.x / (f * stretch), q1.y / (f * 0.7f)), params.seed + 101u)
                 + 0.35f * fbm(float2(q2.x / (f * stretch * 0.8f), q2.y / (f * 0.6f)), params.seed + 211u);
    float cockle = fbm(p / (f * 14.0f), params.seed + 307u);
    float relief = mix(tooth, fibres, 0.25f + 0.5f * params.anisotropy);
    float height = 0.5f + 1.7f * (0.85f * relief + 0.15f * cockle);
    // The water flows over the cockle's broadest octave only (step 3.17): its finer ones cut shallow
    // channels across a drying wash, and the spread gathered pigment into them as radial streaks
    // (a faint star at a dried wash's centre).
    // It is round (step 3.52): value noise's quintic blend has contours that run along the grid's
    // axes, and a deep wash drying into its hollows left nested, rounded-rectangle tide lines. The
    // same lattice values blended with a round kernel keep the hollows where they were, with no
    // axis to follow. The paper's own height (tooth and cockle) is unchanged.
    float broad = roundNoise(p / (f * 14.0f), params.seed + 307u);
    if (params.weaveTexels > 0.0f) {
        // Silk (step 3.39): a very fine, smooth plain weave in place of the tooth and fibres. Warp
        // (vertical) and weft (horizontal) threads cross over and under in turn, each a rounded
        // profile, low and even, with a faint irregularity so no grid shows.
        float2 t = p / params.weaveTexels;
        float2 cell = floor(t), g = t - cell;
        bool warpOver = ((int(cell.x) + int(cell.y)) & 1) == 0;
        float warp = sin(M_PI_F * g.x), weft = sin(M_PI_F * g.y);
        float raised = warpOver ? max(warp, 0.6f * weft) : max(weft, 0.6f * warp);
        height = 0.5f + 0.3f * (raised - 0.6f) + 0.1f * (tooth - 0.5f);
    }
    paper.write(float4(saturate(height), saturate(0.5f + 1.2f * broad), 0.0f, 0.0f), gid);
    fibreOut.write(float4(params.fibreLayer > 0.0f ? fibreMask(p, params) : 0.0f), gid);
}

kernel void surfaceZero(texture2d<float, access::write> field [[texture(0)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= field.get_width() || gid.y >= field.get_height()) {
        return;
    }
    field.write(float4(0.0f), gid);
}

// MARK: - Wet dabs and strokes

// Adds water, and pigment in it, in a disc (kind 6: full to zero over its outer quarter) or a soft
// disc (kind 7: over its outer half). value: x water at the centre, y ink slot (negative: clear
// water), z pigment per unit of water, w the depth the water fills toward (the added water shrinks
// as the water there nears it).
// Granulation's least settling rate on the tooth's peaks (step P1): it darkens the valleys, and
// never leaves bare paper inside a wet wash.
constant float GranulationFloor = 0.35f;

// Watercolour paper (step P2): a drop on standing water lets its water out at this share of its
// rate, and fills it to this depth at most.
constant float WashDropRate = 0.5;
constant float WashDropDepth = 0.6;
constant float WashDropSpread = 2.3;

kernel void surfaceSplatWet(texture2d<float, access::read_write> water [[texture(0)]],
                            texture2d<float, access::read_write> pigment [[texture(1)]],
                            texture2d<float, access::read> resist [[texture(2)]],
                            device const Splat &s [[buffer(0)]],
                            constant uint2 &origin [[buffer(1)]],
                            constant uint &step [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    uint width = water.get_width(), height = water.get_height();
    // Nothing lands on a resist line (step 3.39).
    if (texel.x >= width || texel.y >= height || resist.read(texel).r > ResistCell) {
        return;
    }
    float shortSide = float(min(width, height));
    float2 centre = s.position * float2(width, height);
    float r = s.radius * shortSide;
    float d = distance(float2(texel) + 0.5f, centre);
    float shape = s.kind == SplatWetDisc ? 1.0f - smoothstep(0.75f * r, r, d) : 1.0f - smoothstep(0.5f * r, r, d);
    if (shape <= 0.0f) {
        return;
    }
    float h = water.read(texel).r;
    int slot = int(s.value.y);
    // A negative depth (step P2, watercolour paper): a drop of colour into a wash of other colours
    // still standing lets its water out at WashDropRate of its rate and fills only to
    // WashDropDepth, so it joins the wash and spreads softly instead of pushing the wash aside in a
    // ring. On dry paper, into clear water or into its own colour (a held drop's own water) it
    // fills as before.
    float full = abs(s.value.w);
    float joins = 0.0f;
    if (s.value.w < 0.0f && h > 0.0f && slot >= 0 && slot < 4 && s.value.z > 0.0f) {
        float4 here = pigment.read(texel);
        float total = here.x + here.y + here.z + here.w;
        float others = total - here[slot];
        joins = smoothstep(0.0f, 0.2f, others / max(total, 1e-6f));
    }
    float depth = mix(full, min(WashDropDepth, full), joins);
    float rate = mix(1.0f, WashDropRate, joins) * s.value.x;
    float added = max(min(rate * shape * max(1.0f - h / depth, 0.0f), max(depth - h, 0.0f)), 0.0f);
    if (added > 0.0f) {
        water.write(float4(ditheredHalf(h + added, hashUnit(texel, step, 20))), texel);
    }
    if (slot >= 0 && slot < 4 && s.value.z > 0.0f) {
        // The water it adds carries the ink; and like a loaded brush, it mixes its ink into water
        // already there (step 3.16): the ink's concentration under it rises toward the brush's own,
        // BrushMix times as fast as it offers water. Water the brush laid itself is already there,
        // so a wash stays even; clear water takes the ink up within a few steps.
        float4 p = pigment.read(texel);
        float carried = p[slot] + added * s.value.z;
        float mixing = saturate(BrushMix * s.value.x * shape / full);
        float mixed = carried + max(s.value.z * (h + added) - carried, 0.0f) * mixing;
        if (mixed > p[slot]) {
            p[slot] = mixed;
            pigment.write(ditheredHalf4(p, texel, step, 21), texel);
        }
    }
}

kernel void surfaceSplatWetWash(texture2d<float, access::read_write> water [[texture(0)]],
                            texture2d<float, access::read_write> pigment [[texture(1)]],
                            texture2d<float, access::read> resist [[texture(2)]],
                            texture2d<float, access::read> damp [[texture(3)]],
                            texture2d<float, access::write> washFresh [[texture(4)]],
                            device const Splat &s [[buffer(0)]],
                            constant uint2 &origin [[buffer(1)]],
                            constant uint &step [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    uint width = water.get_width(), height = water.get_height();
    // Nothing lands on a resist line (step 3.39).
    if (texel.x >= width || texel.y >= height || resist.read(texel).r > ResistCell) {
        return;
    }
    float shortSide = float(min(width, height));
    float2 centre = s.position * float2(width, height);
    float r = s.radius * shortSide;
    float d = distance(float2(texel) + 0.5f, centre);
    float shape = s.kind == SplatWetDisc ? 1.0f - smoothstep(0.75f * r, r, d) : 1.0f - smoothstep(0.5f * r, r, d);
    // Step P3: this kernel lays watercolour paper's drops (negative depth); surfaceSplatWet the
    // others, unchanged.
    // Watercolour paper (step P3): a drop into a wash spreads as a soft cone out to WashDropSpread
    // of its radius (the dispatch covers it); elsewhere its disc as before.
    float soft = s.value.w < 0.0f ? 1.0f - smoothstep(0.0f, WashDropSpread * r, d) : 0.0f;
    if (shape <= 0.0f && soft <= 0.0f) {
        return;
    }
    float h = water.read(texel).r;
    int slot = int(s.value.y);
    // A negative depth (step P2, watercolour paper): a drop of colour into a wash of other colours
    // still standing lets its water out at WashDropRate of its rate and fills only to
    // WashDropDepth, so it joins the wash and spreads softly instead of pushing the wash aside in a
    // ring. On dry paper, into clear water or into its own colour (a held drop's own water) it
    // fills as before.
    float full = abs(s.value.w);
    float joins = 0.0f;
    if (s.value.w < 0.0f && slot >= 0 && slot < 4 && s.value.z > 0.0f) {
        if (h > 0.0f) {
            float4 here = pigment.read(texel);
            float total = here.x + here.y + here.z + here.w;
            float others = total - here[slot];
            joins = smoothstep(0.0f, 0.2f, others / max(total, 1e-6f));
        } else {
            // A wash past its shine (step P3): paper still damp from it, its colour settled. The
            // drop joins it there too; meeting it with its dry-paper disc left a hard arc where
            // the wash had drained.
            joins = smoothstep(0.3f, 0.6f, damp.read(texel).r);
        }
    }
    shape = mix(shape, soft, joins);
    if (shape <= 0.0f) {
        return;
    }
    if (joins > 0.5f) {
        // Its water is fresh water of the wash (step P3): no faster drying and no rim at the
        // wash's border while it spreads.
        washFresh.write(float4(1.0f), texel / 4u);
    }
    float depth = mix(full, min(WashDropDepth, full), joins);
    float rate = mix(1.0f, WashDropRate, joins) * s.value.x;
    float added = max(min(rate * shape * max(1.0f - h / depth, 0.0f), max(depth - h, 0.0f)), 0.0f);
    if (added > 0.0f) {
        water.write(float4(ditheredHalf(h + added, hashUnit(texel, step, 20))), texel);
    }
    if (slot >= 0 && slot < 4 && s.value.z > 0.0f) {
        // The water it adds carries the ink; and like a loaded brush, it mixes its ink into water
        // already there (step 3.16): the ink's concentration under it rises toward the brush's own,
        // BrushMix times as fast as it offers water. Water the brush laid itself is already there,
        // so a wash stays even; clear water takes the ink up within a few steps.
        float4 p = pigment.read(texel);
        float carried = p[slot] + added * s.value.z;
        float mixing = saturate(BrushMix * s.value.x * shape / full);
        float mixed = carried + max(s.value.z * (h + added) - carried, 0.0f) * mixing;
        if (mixed > p[slot]) {
            p[slot] = mixed;
            pigment.write(ditheredHalf4(p, texel, step, 21), texel);
        }
    }
}

// MARK: - Brush

// Must match BrushTip and BrushStamp in Brush.swift.
struct BrushTip {
    float2 offset;      // brush units (half width): x across, y along
    float radius;       // brush units
    float flow;         // 0: lifted for this stroke
};

struct BrushStamp {
    float2 position;    // surface cells
    float2 axis;        // across the brush (unit)
    float radius;       // half width, cells
    float water;        // depth laid where the tips cover the paper fully
    float concentration;
    float dryThreshold; // only paper higher than this takes paint (negative: all)
    int slot;           // negative: clear water
    uint tipOffset;
    uint tipCount;
    float extent;       // cells
    float acrossScale;
    float bleed;        // pigment let out into standing water, per unit depth there
    float bleedRadius;  // cells, across the motion
    float bleedBand;    // cells, along the motion
    float2 motionAcross;
    float bleedInner;   // cells: the release starts this far out across the motion
    float stain;        // share of the pigment pressed straight into the paper
    float poolCap;      // a pool stamp: water only up to this depth, pigment with the water added
    float ridges;       // paint (step 3.28): bristle clumps across the brush, one ridge each
    float load;         // paint: the brush's load (step 3.30)
    float body;         // paint (step 3.29): extra thickness where the loaded brush lands
    float fresh;        // paint (step 3.35): 1 on a stroke's first stamp (the tips' carry empties)
    float knife;        // paint (step 3.37): 1 a palette knife blade, 2 the heap where it lifts, 0 a brush
                        // (a knife stamp's stain 1: it lifts nothing, step 4.3)
    float standing;     // watercolour paper (step P2): 1 lets pigment out only into standing water
    float4 colour;      // paint (step C2): the colour this mark lays, linear Display P3 (w unused)
};

// The pen's India ink (step 3.47): a stamp with this slot lays it into the pen ink channel, not
// into the four paper slots. Must match PenModel.inkSlot.
constant int PenInkSlot = 4;

// Watercolour paper (step P2): the share of the settled, unfixed pigment one full stamp of a wash
// brush takes back up where it re-wets damp paper.
constant float WashLift = 0.15;

// Watercolour paper (step P2): the deepest water a wash brush adds to. Standing water about 1.0
// deep and over runs away in the paper's flow (it is explicit); 0.8 holds.
constant float WashMaxDepth = 0.6;
// The thirsty brush (step P3): the share of the water under it it drinks a stamp at full cover,
// and the share of the loose settled pigment it takes up where the paper is wet.
constant float ThirstyDrink = 0.03;
constant float ThirstyLoose = 0.012;
// A staining ink's pigment is held as the blotter holds it (BlotStainHold).
constant float ThirstyStainHold = 1.5f;
// Freshness (step P3) above 1 / WashFreshHold holds a wash's border fully: with a 4 s hold, the
// last second lets go.
constant float WashFreshHold = 4.0f;
// The depth of a wash brush's paint whose pigment it presses into the paper, at most (step P3).
constant float WashStainDepth = 1.0f;

// The deepest water a brush adds to (more pigment still goes in). Must match BrushModel.maxDepth.
constant float BrushMaxDepth = 1.2f;

// The brush and pickup accounting (step 3.60) sums in fixed point, 2^-24 units, as 64-bit
// two's-complement integers kept in pairs of 32-bit words (low, high): integer sums do not depend on
// the order the simdgroups finish in, so the same strokes always leave the same account (float
// atomics did not).
constant float AccountScale = 16777216.0f;

static void accountAdd(device atomic_uint *account, uint index, float value)
{
    if (value == 0.0f || !isfinite(value)) {
        return;
    }
    ulong fixed = as_type<ulong>(long(rint(value * AccountScale)));
    uint low = uint(fixed), high = uint(fixed >> 32);
    uint old = atomic_fetch_add_explicit(&account[2 * index], low, memory_order_relaxed);
    if (old + low < old) {
        high += 1u;
    }
    if (high != 0u) {
        atomic_fetch_add_explicit(&account[2 * index + 1], high, memory_order_relaxed);
    }
}

// One stamp of the brush (step 3.17): every active tip at once, over the stamp's square. Each tip
// covers a soft disc (at least a cell wide); where tips overlap the cover is full. Each tip carries
// its own load for the stroke, so the cover is weighted by the tips' mean load there: streaks along
// the stroke (step 3.18). The paper takes `water` × cover (only on its high points when the brush
// is dry) and the ink with it. Where water already stands, a loaded brush also lets pigment out
// into it, or into paper damp enough to be wet, beside the stroke out to `bleedRadius`; and part of
// the pigment (`stain`) goes straight into the paper under the tips (step 3.18). What is laid is added, per simdgroup, to `laid`
// (water, then pigment per slot), so it can be accounted for.
kernel void surfaceBrush(texture2d<float, access::read_write> water [[texture(0)]],
                         texture2d<float, access::read_write> pigment [[texture(1)]],
                         texture2d<float, access::read> paper [[texture(2)]],
                         texture2d<float, access::read> damp [[texture(3)]],
                         texture2d<float, access::read_write> deposit [[texture(4)]],
                         texture2d<float, access::read_write> fixedPigment [[texture(5)]],
                         device const BrushTip *tips [[buffer(0)]],
                         constant BrushStamp &stamp [[buffer(1)]],
                         constant uint2 &origin [[buffer(2)]],
                         constant uint &step [[buffer(3)]],
                         device atomic_uint *laid [[buffer(4)]],
                         texture2d<float, access::read> resist [[texture(6)]],
                         texture2d<float, access::read_write> pen [[texture(7)]],
                         constant float4 &staining [[buffer(5)]],
                         uint2 gid [[thread_position_in_grid]],
                         uint lane [[thread_index_in_simdgroup]],
                         uint simdgroup [[simdgroup_index_in_threadgroup]],
                         uint simdgroups [[simdgroups_per_threadgroup]])
{
    uint2 texel = gid + origin;
    float distanceToCentre = distance(float2(texel) + 0.5f, stamp.position);
    bool inside = texel.x < water.get_width() && texel.y < water.get_height()
        && distanceToCentre <= max(stamp.extent, stamp.bleedRadius)
        && resist.read(texel).r <= ResistCell;   // nothing lands on a resist line (step 3.39)
    float addedWater = 0.0f, addedPigment = 0.0f;
    if (inside) {
        float cover = 0.0f;
        float2 d = float2(texel) + 0.5f - stamp.position;
        float2 along = float2(stamp.axis.y, -stamp.axis.x);
        float2 local = float2(dot(d, stamp.axis), dot(d, along));
        if (distanceToCentre <= stamp.extent) {
            float touch = 0.0f, loaded = 0.0f, weights = 0.0f;
            for (uint i = 0; i < stamp.tipCount; i++) {
                BrushTip tip = tips[stamp.tipOffset + i];
                if (tip.flow <= 0.0f) {
                    continue;
                }
                float2 centre = float2(tip.offset.x * stamp.acrossScale, tip.offset.y) * stamp.radius;
                float r = max(tip.radius * stamp.radius, 1.0f);
                float distanceToTip = distance(local, centre);
                if (distanceToTip < r) {
                    float bump = 0.5f * (1.0f + cos(M_PI_F * distanceToTip / r));
                    // The load here is the nearest tips': weighted by bump⁴, so neighbouring
                    // bristles' streaks stay apart.
                    float weight = (bump * bump) * (bump * bump);
                    touch += bump;
                    loaded += tip.flow * weight;
                    weights += weight;
                }
            }
            cover = weights > 0.0f ? min(touch, 1.0f) * loaded / weights : 0.0f;
            if (stamp.dryThreshold >= 0.0f && cover > 0.0f) {
                // A dry brush catches only on the tooth's high points.
                float height = paper.read(texel).r;
                cover *= smoothstep(stamp.dryThreshold - 0.05f, stamp.dryThreshold + 0.05f, height);
            }
        }
        float h = water.read(texel).r;
        // Paper already soaked (damp at the surface's wetThreshold, 0.25, and over) takes the
        // pigment into its water: no stain there, and a loaded brush lets pigment out around it.
        float soaked = smoothstep(0.25f, 0.6f, damp.read(texel).r);
        // Pigment let out sideways into the water standing beside the tips, fading out to the
        // bleed's reach; a band as long as the brush is wide, so each place gets it about once.
        float release = 0.0f;
        float across = dot(d, stamp.motionAcross);
        float ahead = dot(d, float2(stamp.motionAcross.y, -stamp.motionAcross.x));
        if (stamp.bleed > 0.0f && stamp.slot >= 0 && cover <= 0.0f && abs(ahead) <= 0.5f * stamp.bleedBand
            && abs(across) >= stamp.bleedInner) {
            // Standing water, or paper damp enough to count as wet (the surface's wetThreshold, 0.25).
            // On watercolour paper (step P2) only standing water takes it: in damp paper alone it
            // would settle at once, a dark line along the last stroke.
            float wetness = stamp.standing > 0.0f ? saturate(h / 0.1f) : max(saturate(h / 0.1f), soaked);
            float x = (abs(across) - stamp.bleedInner) / max(stamp.bleedRadius - stamp.bleedInner, 1.0f);
            float fade = saturate(1.0f - x);
            release = stamp.bleed * wetness * fade;
        }
        // A thirsty brush on watercolour paper (step P3; standing 2): a clean round or mop holding
        // little water drinks from paint wetter than itself, its water and the loose pigment, the
        // floating and what has settled and is not held by the ink's staining. It lays nothing.
        bool thirsty = stamp.standing > 1.5f;
        if (thirsty && cover > 0.0f) {
            float wetHere = max(saturate(h / 0.05f), smoothstep(0.3f, 0.6f, damp.read(texel).r));
            float drink = saturate(ThirstyDrink * cover);
            float4 held = saturate(ThirstyStainHold * pow(max(staining, 0.0f), 1.5f));
            float4 floating = pigment.read(texel);
            float4 settled = deposit.read(texel);
            float4 fromWater = floating * drink * (1.0f - held);
            float4 fromPaper = settled * (1.0f - held) * saturate(ThirstyLoose * cover) * wetHere;
            float took = h * drink;
            if (took > 0.0f) {
                float left = ditheredHalf(h - took, hashUnit(texel, step, 45));
                addedWater = left - h;
                water.write(float4(left), texel);
            }
            if (any(fromWater + fromPaper > 0.0f)) {
                float4 floatingLeft = ditheredHalf4(floating - fromWater, texel, step, 46);
                float4 settledLeft = ditheredHalf4(settled - fromPaper, texel, step, 47);
                addedPigment = dot(floatingLeft - floating + settledLeft - settled, float4(1.0f));
                pigment.write(floatingLeft, texel);
                deposit.write(settledLeft, texel);
                fixedPigment.write(min(fixedPigment.read(texel), settledLeft), texel);
            }
        }
        if (!thirsty && stamp.standing > 0.0f && cover > 0.0f && stamp.slot >= 0 && stamp.slot < 4) {
            // Watercolour paper (step P2): a loaded brush passing over its own colour takes back
            // up what has settled of it and is not fixed, the drying edge of the last stroke above
            // all, so the strokes of a wash level into one. Other colours keep their layers.
            float4 settled = deposit.read(texel);
            float loose = max(settled[stamp.slot] - fixedPigment.read(texel)[stamp.slot], 0.0f);
            float lifted = loose * saturate(WashLift * cover);
            if (lifted > 0.0f) {
                float4 floating = pigment.read(texel);
                settled[stamp.slot] -= lifted;
                floating[stamp.slot] += lifted;
                deposit.write(ditheredHalf4(settled, texel, step, 40), texel);
                pigment.write(ditheredHalf4(floating, texel, step, 44), texel);
                // Read again below by this thread.
                deposit.fence();
                pigment.fence();
            }
        }
        if (!thirsty && (cover > 0.0f || release > 0.0f)) {
            // Watercolour paper (step P2): paper soaked through (damp 0.8 to 0.95) is an earlier
            // wash's; under the brush's own fresh stroke it is still soaking in (about 0.45 as a
            // 200 px brush passes).
            float established = stamp.standing > 0.0f ? smoothstep(0.8f, 0.95f, damp.read(texel).r) : 0.0f;
            float want = stamp.water * cover;
            // A pool fills only up to its saturation, and its pigment comes with its water: where
            // an earlier pool stands, it adds nothing (step 3.20).
            // A wash on watercolour paper (step P2) stops at WashMaxDepth: deeper standing water
            // is past what the paper's flow keeps stable.
            float cap = stamp.poolCap > 0.0f ? stamp.poolCap : stamp.standing > 0.0f ? WashMaxDepth : BrushMaxDepth;
            addedWater = min(want, max(cap - h, 0.0f));
            if (stamp.poolCap > 0.0f) {
                want = addedWater;
            }
            if (addedWater > 0.0f) {
                float stored = ditheredHalf(h + addedWater, hashUnit(texel, step, 22));
                addedWater = stored - h;
                water.write(float4(stored), texel);
            }
            if (stamp.slot == PenInkSlot && stamp.concentration > 0.0f) {
                // The pen's India ink (step 3.47): its own channel, the stain part straight into
                // the paper (fixed), the rest into the water; as for the slots, paper already
                // soaked takes it into its water instead.
                float laidHere = want * stamp.concentration;
                float stain = stamp.stain * (stamp.dryThreshold >= 0.0f ? 1.0f : 1.0f - soaked);
                float2 ink = pen.read(texel).rg;
                ink.x = ditheredHalf(ink.x + (1.0f - stain) * laidHere, hashUnit(texel, step, 25));
                ink.y = ditheredHalf(ink.y + stain * laidHere, hashUnit(texel, step, 26));
                pen.write(float4(ink, 0.0f, 0.0f), texel);
            } else if (stamp.slot >= 0 && stamp.slot < 4 && (stamp.concentration > 0.0f || release > 0.0f)) {
                float laidHere = want * stamp.concentration;
                float4 p = pigment.read(texel);
                float before = p[stamp.slot];
                if (stamp.standing > 0.0f) {
                    // On watercolour paper (step P2) the water beside the brush takes its pigment
                    // only up to the brush's own concentration: a wash of the same colour levels
                    // with it, and clear or paler water takes the colour in.
                    release = min(release, max(stamp.concentration * h - before, 0.0f));
                }
                // Into a wash still wet (step P2) nothing more is pressed in: the overlap of two
                // strokes keeps the one stain of the first, as their centres do.
                float stain = stamp.stain * (stamp.dryThreshold >= 0.0f ? 1.0f : 1.0f - soaked) * (1.0f - established);
                float pressed = stain * laidHere;
                if (stamp.standing > 0.0f && stamp.dryThreshold < 0.0f) {
                    // A wet wash brush on watercolour paper (step P3) presses its colour in only up
                    // to one even level, WashStainDepth of its paint: where the colour is already
                    // pressed in that far (its own earlier marks, the last stroke of the wash) it
                    // adds none, so overlaps, centres and the water run ahead of a stroke all end
                    // with one stain, and the rest floats and levels in the wash.
                    float level = stamp.stain * WashStainDepth * stamp.concentration * smoothstep(0.0f, 0.1f, cover);
                    pressed = min(max(level - fixedPigment.read(texel)[stamp.slot], 0.0f), laidHere);
                }
                // Off a wet wash the float as before, bit for bit (other materials keep their pins).
                bool levelled = stamp.standing > 0.0f && stamp.dryThreshold < 0.0f;
                float floatsOn = levelled ? laidHere - pressed : (1.0f - stain) * laidHere;
                p[stamp.slot] = ditheredHalf(before + floatsOn + release, hashUnit(texel, step, 23));
                addedPigment = p[stamp.slot] - before;
                pigment.write(p, texel);
                if (pressed > 0.0f) {
                    float4 settled = deposit.read(texel);
                    float settledBefore = settled[stamp.slot];
                    settled[stamp.slot] = ditheredHalf(settledBefore + pressed, hashUnit(texel, step, 24));
                    addedPigment += settled[stamp.slot] - settledBefore;
                    deposit.write(settled, texel);
                    // Pressed in by the brush: fixed, never lifted again (step 3.24).
                    float4 fixedHere = fixedPigment.read(texel);
                    fixedHere[stamp.slot] = min(fixedHere[stamp.slot] + (settled[stamp.slot] - settledBefore), settled[stamp.slot]);
                    fixedPigment.write(fixedHere, texel);
                }
            }
        }
    }
    // Every thread takes part in the sums, inside the stamp or not. The threadgroup's simdgroups
    // sum in a fixed order before one fixed-point add (step 3.60): one add per threadgroup keeps
    // the account's cost at 3.59's.
    threadgroup float2 partials[32];
    float waterSum = simd_sum(addedWater), pigmentSum = simd_sum(addedPigment);
    if (lane == 0) {
        partials[simdgroup] = float2(waterSum, pigmentSum);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (simdgroup == 0 && lane == 0) {
        float2 total = 0.0f;
        for (uint i = 0; i < simdgroups; i++) {
            total += partials[i];
        }
        accountAdd(laid, 0, total.x);
        if (stamp.slot >= 0 && stamp.slot < 4) {
            accountAdd(laid, 1 + uint(stamp.slot), total.y);
        }
    }
}

// MARK: - Wet area

static bool isWet(float water, float damp, constant SurfaceParams &params)
{
    return water > 0.0f || damp >= params.wetThreshold;
}

// MARK: - Active region (steps 3.27, 3.58)

// Flow, transport and pigment spread change nothing on paper with no water and no dampness within
// a few cells: there each writes back exactly what it read (no velocity, no water, no dampness, no
// pigment in water, the settled pigment as it is). So they run only over the region: the 64×64
// tiles (step 3.58; 3.27 used one bounding box) within RegionMargin cells of water or dampness
// (the wet edge moves one cell a step), joined with the last step's (a tile leaving the region is
// written once more, unchanged, so both halves of every ping-pong pair hold the same value outside
// it) and with what splats and brush stamps touched since the last step. Each running tile is cut
// into 16×16 blocks, listed for an indirect dispatch: one threadgroup a block. The region buffer
// holds, as uints:
// - RegionArgs: the threadgroups to dispatch (indirect arguments); RegionBlocks: the blocks listed;
// - from RegionTiles, a flag per tile (T tiles, row by row): active this step (set by the coarse
//   mask and the touched box, cleared once read), active the last step, and changed since the
//   last undo snapshot (step 3.58: the snapshot copies only those tiles); then the block list,
//   each block's first cell packed as x | y << 16.
constant uint RegionArgs = 8;
constant uint RegionBlocks = 11;
constant uint RegionTiles = 16;
constant int RegionMargin = 8;
constant int RegionTile = 64;

static uint2 regionTileCount(uint2 size)
{
    return (size + uint(RegionTile) - 1) / uint(RegionTile);
}

// The cell a thread of a block-list dispatch works on.
static uint2 regionCellOf(device const uint *blocks, uint block, uint2 local)
{
    uint packed = blocks[block];
    return uint2(packed & 0xFFFFu, packed >> 16) + local;
}

// The wet area at a quarter of the resolution: the share of wet cells in each 4×4 block.
kernel void surfaceCoarseMask(texture2d<float, access::read> water [[texture(0)]],
                              texture2d<float, access::read> damp [[texture(1)]],
                              texture2d<float, access::write> coarse [[texture(2)]],
                              texture2d<float, access::read_write> washFresh [[texture(3)]],
                              constant SurfaceParams &params [[buffer(0)]],
                              device atomic_uint *region [[buffer(1)]],
                              constant float4 *marks [[buffer(2)]],   // xy: centre, z: reach (cells)
                              constant float2 &freshStep [[buffer(3)]],   // x: mark count, y: fading a step
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= coarse.get_width() || gid.y >= coarse.get_height()) {
        return;
    }
    uint width = water.get_width(), height = water.get_height();
    float wet = 0.0f, count = 0.0f;
    bool active = false;
    for (uint y = 0; y < 4; y++) {
        for (uint x = 0; x < 4; x++) {
            uint2 c = gid * 4u + uint2(x, y);
            if (c.x < width && c.y < height) {
                float h = water.read(c).r, d = damp.read(c).r;
                wet += isWet(h, d, params) ? 1.0f : 0.0f;
                active = active || h > 0.0f || d > 0.0f;
                count += 1.0f;
            }
        }
    }
    // Watercolour paper (step P3): the wash's freshness fades, and is 1 again under this step's
    // wash stamps.
    float fresh = max(washFresh.read(gid).r - freshStep.y, 0.0f);
    float2 here = float2(gid * 4u) + 2.0f;
    for (uint i = 0; i < uint(freshStep.x); i++) {
        if (distance(here, marks[i].xy) <= marks[i].z) {
            fresh = 1.0f;
        }
    }
    washFresh.write(float4(fresh), gid);
    coarse.write(float4(wet / max(count, 1.0f), fresh, 0.0f, 0.0f), gid);
    // The tiles within RegionMargin cells of this block, if it holds any water or dampness.
    if (active) {
        uint2 tiles = regionTileCount(uint2(width, height));
        int2 low = max(int2(gid * 4u) - RegionMargin, int2(0));
        int2 high = min(int2(gid * 4u + 4u) + RegionMargin, int2(width, height)) - 1;
        for (int ty = low.y / RegionTile; ty <= high.y / RegionTile; ty++) {
            for (int tx = low.x / RegionTile; tx <= high.x / RegionTile; tx++) {
                device atomic_uint *flag = &region[RegionTiles + uint(ty) * tiles.x + uint(tx)];
                if (atomic_load_explicit(flag, memory_order_relaxed) == 0u) {
                    atomic_store_explicit(flag, 1u, memory_order_relaxed);
                }
            }
        }
    }
}


// One thread a tile: whether it runs this step (active now or the last step, or touched), its
// flags moved on, and its blocks listed.
kernel void surfaceTiles(device atomic_uint *region [[buffer(0)]],
                         constant int4 &touched [[buffer(1)]],   // cells, x0 y0 x1 y1; empty if x0 >= x1
                         constant int2 &size [[buffer(2)]],
                         uint index [[thread_position_in_grid]])
{
    uint2 tiles = regionTileCount(uint2(size));
    uint count = tiles.x * tiles.y;
    if (index >= count) {
        return;
    }
    int2 first = int2(index % tiles.x, index / tiles.x) * RegionTile;
    int2 end = min(first + RegionTile, size);
    bool now = atomic_load_explicit(&region[RegionTiles + index], memory_order_relaxed) != 0u;
    if (touched.x < touched.z && touched.y < touched.w) {
        int4 t = touched + int4(-RegionMargin, -RegionMargin, RegionMargin, RegionMargin);
        now = now || (t.x < end.x && t.z > first.x && t.y < end.y && t.w > first.y);
    }
    bool last = atomic_load_explicit(&region[RegionTiles + count + index], memory_order_relaxed) != 0u;
    atomic_store_explicit(&region[RegionTiles + index], 0u, memory_order_relaxed);
    atomic_store_explicit(&region[RegionTiles + count + index], now ? 1u : 0u, memory_order_relaxed);
    if (!(now || last)) {
        return;
    }
    atomic_store_explicit(&region[RegionTiles + 2 * count + index], 1u, memory_order_relaxed);
    uint2 blocks = uint2(end - first + 15) / 16u;
    uint at = atomic_fetch_add_explicit(&region[RegionBlocks], blocks.x * blocks.y, memory_order_relaxed);
    for (uint y = 0; y < blocks.y; y++) {
        for (uint x = 0; x < blocks.x; x++) {
            uint2 cell = uint2(first) + uint2(x, y) * 16u;
            atomic_store_explicit(&region[RegionTiles + 3 * count + at++], cell.x | (cell.y << 16), memory_order_relaxed);
        }
    }
}

// Zeroes the region buffer's words range.x..<range.y (tile flags: after a clear, or a restore).
kernel void surfaceRegionClear(device uint *region [[buffer(0)]],
                               constant uint2 &range [[buffer(1)]],
                               uint index [[thread_position_in_grid]])
{
    uint at = range.x + index;
    if (at < range.y) {
        region[at] = 0u;
    }
}

// The dispatch's arguments from the blocks listed; the count starts again for the next step.
kernel void surfaceTileArguments(device atomic_uint *region [[buffer(0)]],
                                 uint index [[thread_position_in_grid]])
{
    if (index != 0) {
        return;
    }
    uint blocks = atomic_load_explicit(&region[RegionBlocks], memory_order_relaxed);
    atomic_store_explicit(&region[RegionArgs + 0], blocks, memory_order_relaxed);
    atomic_store_explicit(&region[RegionArgs + 1], 1u, memory_order_relaxed);
    atomic_store_explicit(&region[RegionArgs + 2], 1u, memory_order_relaxed);
    atomic_store_explicit(&region[RegionBlocks], 0u, memory_order_relaxed);
}

// MARK: - Undo snapshots (step 3.58)

// An undo snapshot copies only the tiles changed since the last one: those the steps ran over
// (flagged by surfaceTiles) and those written outside a step since the last step (the touched
// box), or every tile when there is no last snapshot to start from. The list buffer holds the
// copy's indirect arguments (3 uints), then the tiles listed by index.
constant uint SnapshotListed = 4;

kernel void surfaceSnapshotReset(device atomic_uint *list [[buffer(0)]],
                                 uint index [[thread_position_in_grid]])
{
    if (index != 0) {
        return;
    }
    atomic_store_explicit(&list[0], 0u, memory_order_relaxed);
    atomic_store_explicit(&list[1], 1u, memory_order_relaxed);
    atomic_store_explicit(&list[2], 1u, memory_order_relaxed);
}

// One thread a tile: listed if changed (or `all`), its changed flag cleared.
kernel void surfaceSnapshotList(device atomic_uint *region [[buffer(0)]],
                                device atomic_uint *list [[buffer(1)]],
                                constant int4 &touched [[buffer(2)]],   // cells, x0 y0 x1 y1; empty if x0 >= x1
                                constant int2 &size [[buffer(3)]],
                                constant uint &all [[buffer(4)]],
                                uint index [[thread_position_in_grid]])
{
    uint2 tiles = regionTileCount(uint2(size));
    uint count = tiles.x * tiles.y;
    if (index >= count) {
        return;
    }
    device atomic_uint *changed = &region[RegionTiles + 2 * count + index];
    bool take = all != 0u || atomic_load_explicit(changed, memory_order_relaxed) != 0u;
    if (touched.x < touched.z && touched.y < touched.w) {
        int2 first = int2(index % tiles.x, index / tiles.x) * RegionTile;
        int2 end = min(first + RegionTile, size);
        take = take || (touched.x < end.x && touched.z > first.x && touched.y < end.y && touched.w > first.y);
    }
    atomic_store_explicit(changed, 0u, memory_order_relaxed);
    if (take) {
        uint at = atomic_fetch_add_explicit(&list[0], 1u, memory_order_relaxed);
        atomic_store_explicit(&list[SnapshotListed + at], index, memory_order_relaxed);
    }
}

// Where each field's bytes start in the staging buffer, its bytes per texel (2, 4 or 8: one, two
// or four halves) and which fields to copy (bit f: field f).
struct SnapshotFields {
    uint offset[8];
    uint bytes[8];
    uint mask;
};

// One threadgroup (16×16) a listed tile, each thread 4×4 of its cells; the halves read come back
// as floats and are written as the same halves, so the bytes are the texture's.
kernel void surfaceSnapshotCopy(array<texture2d<float, access::read>, 8> fields [[texture(0)]],
                                device uchar *staging [[buffer(0)]],
                                constant SnapshotFields &layout [[buffer(1)]],
                                device const uint *list [[buffer(2)]],
                                uint2 group [[threadgroup_position_in_grid]],
                                uint2 local [[thread_position_in_threadgroup]])
{
    uint width = fields[0].get_width(), height = fields[0].get_height();
    uint2 tiles = regionTileCount(uint2(width, height));
    uint tile = list[SnapshotListed + group.x];
    uint2 first = uint2(tile % tiles.x, tile / tiles.x) * uint(RegionTile);
    for (uint f = 0; f < 8; f++) {
        if ((layout.mask & (1u << f)) == 0u) {
            continue;
        }
        device uchar *base = staging + layout.offset[f];
        uint bytes = layout.bytes[f];
        for (uint j = 0; j < 4; j++) {
            for (uint i = 0; i < 4; i++) {
                uint2 c = first + local + uint2(i, j) * 16u;
                if (c.x >= width || c.y >= height) {
                    continue;
                }
                float4 v = fields[f].read(c);
                uint at = c.y * width + c.x;
                if (bytes == 2u) {
                    ((device half *)base)[at] = half(v.r);
                } else if (bytes == 4u) {
                    ((device half2 *)base)[at] = half2(v.rg);
                } else {
                    ((device half4 *)base)[at] = half4(v);
                }
            }
        }
    }
}

// A tent blur of the coarse wet area along one axis, out to `radius` coarse cells.
kernel void surfaceBlur(texture2d<float, access::read> input [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        constant int3 &axis [[buffer(0)]],   // xy: direction, z: radius
                        uint2 gid [[thread_position_in_grid]])
{
    int width = int(input.get_width()), height = int(input.get_height());
    if (int(gid.x) >= width || int(gid.y) >= height) {
        return;
    }
    int radius = axis.z;
    // Both channels (step P3): the wet share and the wash's freshness.
    float2 sum = 0.0f;
    float weights = 0.0f;
    for (int k = -radius; k <= radius; k++) {
        int2 c = int2(gid) + axis.xy * k;
        // Outside the canvas counts as dry.
        float2 value = (c.x < 0 || c.y < 0 || c.x >= width || c.y >= height) ? float2(0.0f) : input.read(uint2(c)).rg;
        float weight = float(radius + 1 - abs(k));
        sum += value * weight;
        weights += weight;
    }
    output.write(float4(sum / weights, 0.0f, 0.0f), gid);
}

// MARK: - Flow

static float surfaceHeight(float water, float paperHeight, float blurredWet, constant SurfaceParams &params)
{
    return water + params.slope * paperHeight - params.edgePush * (1.0f - blurredWet);
}

static float forceAt(float2 face, uint2 size, device const Splat *forces, uint count, float reach, int axis)
{
    float shortSide = float(min(size.x, size.y));
    float push = 0.0f;
    for (uint i = 0; i < count; i++) {
        Splat s = forces[i];
        float r = s.radius * shortSide;
        float2 d = face - s.position * float2(size);
        float d2 = dot(d, d);
        if (d2 < reach * reach * r * r) {
            push += s.value[axis] * exp(-d2 / (r * r));
        }
    }
    return push;
}

// Shallow water: each face's velocity accelerates down the difference in surface height (water
// depth, plus the paper's slope, minus the pull toward the wet area's edge), is damped strongly,
// and is zero unless the cells on both sides are wet. Finger force splats push it.
kernel void surfaceFlow(texture2d<float, access::read> water [[texture(0)]],
                        texture2d<float, access::read> damp [[texture(1)]],
                        texture2d<float, access::read> paper [[texture(2)]],
                        texture2d<float> blurred [[texture(3)]],
                        texture2d<float, access::read> velocityIn [[texture(4)]],
                        texture2d<float, access::write> velocityOut [[texture(5)]],
                        constant SurfaceParams &params [[buffer(0)]],
                        device const Splat *forces [[buffer(1)]],
                        device const uint *blocks [[buffer(2)]],
                        uint2 blockIndex [[threadgroup_position_in_grid]],
                        uint2 local [[thread_position_in_threadgroup]])
{
    uint2 gid = regionCellOf(blocks, blockIndex.x, local);
    uint2 size = uint2(water.get_width(), water.get_height());
    if (gid.x >= size.x || gid.y >= size.y) {
        return;
    }
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 inverse = 1.0f / float2(size);

    float h = water.read(gid).r;
    bool wet = isWet(h, damp.read(gid).r, params);
    float2 u = 0.0f;
    if (wet) {
        float2 previous = velocityIn.read(gid).xy;
        float s = surfaceHeight(h, paper.read(gid).g, blurred.sample(linearClamp, (float2(gid) + 0.5f) * inverse).r, params);
        float keep = 1.0f / (1.0f + params.damping * params.dt);
        for (int axis = 0; axis < 2; axis++) {
            uint2 n = gid + (axis == 0 ? uint2(1, 0) : uint2(0, 1));
            if (n.x >= size.x || n.y >= size.y) {
                continue;
            }
            float hn = water.read(n).r;
            if (!isWet(hn, damp.read(n).r, params) || (h <= 0.0f && hn <= 0.0f)) {
                continue;
            }
            float sn = surfaceHeight(hn, paper.read(n).g, blurred.sample(linearClamp, (float2(n) + 0.5f) * inverse).r, params);
            float velocity = (previous[axis] + params.dt * params.gravity * (s - sn)) * keep;
            if (params.forceCount > 0) {
                float2 face = float2(gid) + 0.5f + (axis == 0 ? float2(0.5f, 0.0f) : float2(0.0f, 0.5f));
                velocity += forceAt(face, size, forces, params.forceCount, params.forceReach, axis);
            }
            u[axis] = clamp(velocity, -params.maxSpeed, params.maxSpeed);
        }
    }
    velocityOut.write(float4(u, 0.0f, 0.0f), gid);
}

// MARK: - Transport, absorption, drying and settling

// How hard a dry cell is to wet, as a factor on the pinning depth: exp(roughness × unevenness), the
// unevenness from the paper's height (valleys wet first) and two octaves of fixed noise.
// Backruns (step 3.23). Water runs into a damp neighbour only where it stands this much deeper,
// at this rate per unit of the difference per second (times the strength), and lifts settled
// pigment where it stands deeper than the lift depth, at this share per second.
constant float BackrunGap = 0.03f;
constant float BackrunRate = 30.0f;
constant float BackrunLiftDepth = 0.05f;
constant float BackrunLift = 1.5f;
// Paper damper than this takes a backrun, wet or not (step 3.24).
constant float BackrunDamp = 0.05f;

// A cell a backrun can run into: damp paper with loose settled pigment. Only water standing well
// above the cell's own runs in, so a wash still wet (its level even) takes none (wet-on-wet).
static bool backrunOpen(float h, float damp, float4 held, float4 loose, constant SurfaceParams &params)
{
    // Damp paper whose loose pigment has settled out of its water (a wash past its shine; step
    // 3.24: no longer only where no water stands). A wash still wet holds its pigment in the
    // water; a fresh brush stroke's pressed-in pigment is fixed, not loose.
    float settled = loose.x + loose.y + loose.z + loose.w;
    return damp >= BackrunDamp && settled > 1e-4f && held.x + held.y + held.z + held.w < 0.25f * settled;
}

// How readily a cell takes a backrun: 0...1, from the paper's height (valleys first) and two
// octaves of fixed noise, sharpened, so the front runs out in branches.
static float backrunBranch(uint2 gid, float paperHeight, constant SurfaceParams &params)
{
    float2 p = (float2(gid) + 0.5f) / (0.5f * params.frontTexels);
    float noise = 0.65f * valueNoise(p, 0x3260u) + 0.35f * valueNoise(p * 2.7f + float2(11.3f, 47.1f), 0x3261u);
    return smoothstep(0.35f, 0.65f, noise + 0.6f * (0.5f - paperHeight));
}

// Share of the fibres' anisotropy that biases the capillary wetting of dry paper (step 3.22).
constant float FibreCapillaryBias = 0.3f;

static float frontResistance(uint2 gid, float paperHeight, constant SurfaceParams &params)
{
    float2 p = (float2(gid) + 0.5f) / params.frontTexels;
    float noise = 0.65f * valueNoise(p, 0x3160u) + 0.35f * valueNoise(p * 2.7f + float2(31.7f, 5.3f), 0x3161u);
    return exp(params.frontRoughness * (1.6f * noise + 1.0f * (paperHeight - 0.5f)));
}

// Silk's resist line (step 3.39): pooling beside it, as multiples of the evaporation and settling
// rates at the line, falling off over the proximity in resist.g.
// Silk's wicking (steps 3.39, 3.40, 3.59). Water moves up to WickReach cells along the axes in
// even steps and WickDiagonalReach cells along the diagonals in odd steps (step 3.59; 3.40 did
// both in every step, to 8 and 6); a diagonal pair weighs WickDiagonalWeight, so over two steps
// the exchange's 2nd and 4th moments are the same in every direction and a drop spreads round
// (3.39's axis-only wicking spread as a diamond). Each step's pairs may move at most all of a
// cell's water, so a step along the axes alone moves water as far as one along both did, for
// 36 or 28 pairs a cell rather than 56. How readily water moves grows with the pair's saturation
// (to the power WickSharpness), so the wet front is defined. WickRoughness: how much of the
// sizing's fixed fine unevenness (frontResistance, seeded) the front's level feels, so its edge
// wanders a little.
constant int WickReach = 9;
constant int WickDiagonalReach = 7;
constant float WickDiagonalWeight = 15333.0f / (4.0f * 4676.0f);   // Σ r⁴ over 1...9 / (4 Σ r⁴ over 1...7)
constant float WickSharpness = 1.0f;
constant float WickRoughness = 1.0f;
// Silk's dye settles out of wet silk at this share of paper's rate, away from the drying rim.
constant float WickSettle = 0.05f;
// Share of the wicking water's dye that moves with it (step 3.40).
constant float WickDyeCarry = 0.85f;
// The silk's unevenness (step 3.40): water wicks up to exp(±WickWander / 2) times as readily,
// following a fixed, seeded noise WickWanderScale times the front's noise scale, so a spreading
// drop's edge wanders a little.
constant float WickWander = 1.0f;
constant float WickWanderScale = 3.0f;

// The silk's fixed unevenness at `p` (dye cells), for the wicking between two cells: 0...1.
static float wickUnevenness(float2 p, constant SurfaceParams &params)
{
    float2 q = p / (params.frontTexels * WickWanderScale);
    return 0.65f * valueNoise(q, 0x5113u) + 0.35f * valueNoise(q * 2.3f + float2(17.1f, 3.7f), 0x5114u);
}

// How readily water wicks at each cell, exp(WickWander × the unevenness), made once with the paper
// (step 3.59); a pair wicks at the mean of its two cells' (3.40 evaluated the noise at the pair's
// midpoint, every pair, every step).
kernel void surfaceWickUneven(texture2d<float, access::write> uneven [[texture(0)]],
                              constant SurfaceParams &params [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uneven.get_width() || gid.y >= uneven.get_height()) {
        return;
    }
    uneven.write(float4(exp(WickWander * wickUnevenness(float2(gid) + 0.5f, params))), gid);
}
constant float ResistPoolEvaporation = 1.0f;
constant float ResistPoolSettle = 0.5f;

// Draws resist splats: in a disc of the splat's radius (soft over its last cell) the resist mask
// (r) rises to 1; around it the proximity (g) falls from 1 at the line to 0 at value.x cells out.
kernel void surfaceResist(texture2d<float, access::read_write> resist [[texture(0)]],
                          device const Splat &s [[buffer(0)]],
                          constant uint2 &origin [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    uint width = resist.get_width(), height = resist.get_height();
    if (texel.x >= width || texel.y >= height) {
        return;
    }
    float2 centre = s.position * float2(width, height);
    float r = s.radius * float(min(width, height));
    float d = distance(float2(texel) + 0.5f, centre);
    float line = saturate(r + 0.5f - d);
    float near = 1.0f - saturate((d - r) / max(s.value.x, 1.0f));
    near *= near;
    float2 old = resist.read(texel).rg;
    float2 updated = max(old, float2(line, near));
    if (any(updated != old)) {
        resist.write(float4(updated, 0.0f, 0.0f), texel);
    }
}

// Empty channels (step 3.58): while no pen ink or resist line has been laid since the last clear
// (the CPU knows), the transport and the spread are built without them. Those fields are then all
// zero on both sides of their ping-pong pairs, so reading zeros and writing nothing gives the same
// bits as reading and writing them. Built with both by default.
constant bool SurfacePenConstant [[function_constant(10)]];
constant bool SurfaceResistConstant [[function_constant(11)]];
constant bool SurfaceHasPen = is_function_constant_defined(SurfacePenConstant) ? SurfacePenConstant : true;
constant bool SurfaceHasResist = is_function_constant_defined(SurfaceResistConstant) ? SurfaceResistConstant : true;

static float2 penAt(texture2d<float, access::read> pen, uint2 cell)
{
    return SurfaceHasPen ? pen.read(cell).rg : float2(0.0f);
}

static float2 resistAt(texture2d<float, access::read> resist, uint2 cell)
{
    return SurfaceHasResist ? resist.read(cell).rg : float2(0.0f);
}

// Silk's transport (step 3.59): built with the wicking for a material that wicks, without it for
// paper. Its block loads the old water, damp, dye and pen ink of its 16×16 cells and WickReach more
// on every side into threadgroup memory once (a resist line or the grid's edge as no water, -1),
// with the silk's unevenness at each, rather than every cell reading its neighbours from the
// textures and evaluating the noise at every pair. The pigment spread runs in the same pairs: the
// separate spread passes (and the flow, whose water the wicking never moves) do not run on silk.
constant bool SurfaceWickConstant [[function_constant(13)]];
constant bool SurfaceWicks = is_function_constant_defined(SurfaceWickConstant) ? SurfaceWickConstant : false;
constant int WickTile = 16 + 2 * WickReach;
// The spread's stability limit: 1 / Σ weight over an axis step's pairs (a diagonal step's is less).
// Its D t per unit of k, a step on average, is SurfaceSimulation.wickSpreadPerK.
constant float WickSpreadLimit = 1.0f / (4.0f * float(WickReach));
// The front's pairs (a dry cell and a wet neighbour): k as 3.40's (its limit, 1 / Σ weight over
// its pairs, axes to 8 and diagonals to 6 at 8772 / 9100), each of a step's four weighing what
// 3.40's four along the axes and four along the diagonals did together, a quarter each.
constant float WickFrontDiagonal = 8772.0f / (4.0f * 2275.0f);
constant float WickFrontLimit = 1.0f / (32.0f + 24.0f * WickFrontDiagonal);
constant float WickFrontWeight = 1.0f + WickFrontDiagonal;
// 3.40's reaches (its wicking, kept in paper's transport only; see surfaceTransport).
constant int Wick340Reach = 8;
constant int Wick340DiagonalReach = 6;

// One cell's wicking (step 3.59): its old values, and what its pairs move.
struct WickCell {
    uint2 gid;
    bool wasWet;
    float cap, invCap, h0, d0, q0, s0, outInk0, k, kFront, ownLevel, ownUneven, kWater, kDamp, cq0;
    float4 p0, out0, c0;
    float gained, inkDye;
    float4 dye;
    // Σ over the pairs of the share of the cell's own dye that leaves with its water (ownOut, ×
    // out0), that spreads by concentration (ownSpread, × c0) and by amount (ownAmount, × p0).
    float ownOut, ownSpread, ownAmount;
};

// The pairs of a step along the diagonals (`Diagonal`) or the axes: along that step's four
// directions, every cell of the line of wet cells to the reach. A dry cell wets from its four
// neighbours along them, each pair weighing WickFrontWeight, so the front gets as much a step as
// 3.40's did from all eight.
template <bool Diagonal>
static void wickLines(thread WickCell &cell, int centre, threadgroup const half4 *tileCell,
                      threadgroup const half4 *tilePigment, texture2d<float, access::read> paper,
                      constant SurfaceParams &params)
{
    const int2 offsets[8] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1),
                              int2(-1, -1), int2(1, 1), int2(1, -1), int2(-1, 1) };
    constexpr int reach = Diagonal ? WickDiagonalReach : WickReach;
    const float weight = Diagonal ? WickDiagonalWeight : 1.0f;
    for (int j = 0; j < 4; j++) {
        int i = Diagonal ? j + 4 : j;
        int stride = offsets[i].y * WickTile + offsets[i].x;
        for (int r = 1; r <= reach; r++) {
            int n = centre + stride * r;
            half4 other = tileCell[n];
            if (other.x < 0.0h) {
                // A resist line or the grid's edge.
                break;
            }
            float hn = float(other.x), dn = float(other.y);
            float sn = dn + hn * cell.invCap;
            bool wetThere = isWet(hn, dn, params);
            bool both = cell.wasWet && wetThere;
            bool flows;
            if (both) {
                flows = true;
            } else if (r == 1 && cell.wasWet != wetThere) {
                // The front: the wet one of the pair must be saturated past the dry one's level.
                uint2 m = uint2(int2(cell.gid) + offsets[i]);
                flows = cell.wasWet ? cell.s0 > params.wickLevel * pow(frontResistance(m, paper.read(m).r, params), WickRoughness)
                                    : sn > cell.ownLevel;
            } else {
                flows = false;
            }
            if (flows) {
                float level = saturate(0.5f * (cell.s0 + sn));
                float ease = WickSharpness == 1.0f ? level : pow(level, WickSharpness);
                // The unevenness of the pair: the same seen from both ends.
                float uneven = 0.5f * (cell.ownUneven + float(other.z));
                float moved = (both ? cell.k * weight : cell.kFront * WickFrontWeight) * ease * uneven * (sn - cell.s0) * cell.cap;
                cell.gained += moved;
                // The share of the neighbour's dye that comes over: the dye moves a little slower
                // than the water (WickDyeCarry), so the water runs ahead and the dye fades out over
                // a band at the edge; the spread adds its part.
                float share = 0.0f;
                if (moved > 0.0f) {
                    share = WickDyeCarry * moved / max(hn + dn * cell.cap, 1e-6f);
                } else {
                    cell.ownOut += moved;
                }
                if (both) {
                    if (cell.h0 > 0.0f && hn > 0.0f) {
                        float shallower = min(min(cell.h0, hn), 1.0f);
                        float ks = weight * cell.kWater * shallower * saturate(shallower / params.deepDepth);
                        share += ks / hn;
                        cell.ownSpread += ks;
                    } else {
                        float ks = weight * cell.kDamp * min(cell.d0, dn);
                        share += ks;
                        cell.ownAmount += ks;
                    }
                }
                cell.dye += share * float4(tilePigment[n]);
                if (SurfaceHasPen) {
                    cell.inkDye += share * float(other.w);
                }
            }
            if (!both) {
                // Past a dry cell no line of wet cells continues.
                break;
            }
        }
    }
}

kernel void surfaceTransport(texture2d<float, access::read> waterIn [[texture(0)]],
                             texture2d<float, access::read> dampIn [[texture(1)]],
                             texture2d<float, access::read> pigmentIn [[texture(2)]],
                             texture2d<float, access::read> depositIn [[texture(3)]],
                             texture2d<float, access::read> paper [[texture(4)]],
                             texture2d<float> blurred [[texture(5)]],
                             texture2d<float, access::read> velocity [[texture(6)]],
                             texture2d<float, access::write> waterOut [[texture(7)]],
                             texture2d<float, access::write> dampOut [[texture(8)]],
                             texture2d<float, access::write> pigmentOut [[texture(9)]],
                             texture2d<float, access::write> depositOut [[texture(10)]],
                             texture2d<float, access::read> fixedIn [[texture(11)]],
                             texture2d<float, access::write> fixedOut [[texture(12)]],
                             texture2d<float, access::read> fibres [[texture(13)]],
                             texture2d<float, access::read> resist [[texture(14)]],
                             texture2d<float, access::read> penIn [[texture(15)]],
                             texture2d<float, access::write> penOut [[texture(16)]],
                             texture2d<float, access::read> wickUneven [[texture(17)]],
                             constant SurfaceParams &params [[buffer(0)]],
                             device const uint *blocks [[buffer(1)]],
                             constant float &penSettle [[buffer(2)]],
                             uint2 blockIndex [[threadgroup_position_in_grid]],
                             uint2 local [[thread_position_in_threadgroup]])
{
    uint2 gid = regionCellOf(blocks, blockIndex.x, local);
    uint2 size = uint2(waterIn.get_width(), waterIn.get_height());
    // x: depth (-1: no water can be there), y: damp, z: exp(WickWander × the silk's unevenness),
    // w: the pen's ink in the water.
    threadgroup half4 tileCell[WickTile * WickTile];
    threadgroup half4 tilePigment[WickTile * WickTile];
    if (SurfaceWicks) {
        int2 origin = int2(gid - local) - WickReach;
        for (uint i = local.y * 16u + local.x; i < uint(WickTile * WickTile); i += 256u) {
            int2 c = origin + int2(int(i) % WickTile, int(i) / WickTile);
            half4 cell = half4(-1.0h, 0.0h, 1.0h, 0.0h);
            half4 p = 0.0h;
            bool inGrid = c.x >= 0 && c.y >= 0 && c.x < int(size.x) && c.y < int(size.y);
            if (inGrid && resistAt(resist, uint2(c)).x <= ResistCell) {
                cell = half4(half(waterIn.read(uint2(c)).r), half(dampIn.read(uint2(c)).r),
                             half(wickUneven.read(uint2(c)).r), half(penAt(penIn, uint2(c)).x));
                p = half4(pigmentIn.read(uint2(c)));
            }
            tileCell[i] = cell;
            tilePigment[i] = p;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (gid.x >= size.x || gid.y >= size.y) {
        return;
    }
    float h = waterIn.read(gid).r;
    float damp = dampIn.read(gid).r;
    float4 pigment = pigmentIn.read(gid);
    float4 deposit = depositIn.read(gid);
    // The pen's India ink (step 3.47), a channel of its own beside the four slots: x in the water,
    // moved, spread and settled as they are; y settled, and fixed (India ink is waterproof once in
    // the paper: never lifted). It settles `penSettle` times as fast as the slots: on sized paper
    // the paper takes it in at the line, so its water runs on almost clear.
    float2 ink = penAt(penIn, gid);
    // Silk (step 3.39): a resist line is never wet, so no water flows into it (the flow needs both
    // cells wet), no pigment spreads across it and no wetting front passes it. Beside it (resist.g,
    // falling off over ResistReach px) a drying wash pools: its water evaporates faster and its
    // pigment settles faster, so dye dries darker against the line.
    float2 resistHere = resistAt(resist, gid);
    if (resistHere.x > ResistCell) {
        waterOut.write(float4(0.0f), gid);
        dampOut.write(float4(0.0f), gid);
        pigmentOut.write(float4(0.0f), gid);
        depositOut.write(deposit, gid);
        fixedOut.write(min(fixedIn.read(gid), deposit), gid);
        if (SurfaceHasPen) penOut.write(float4(0.0f, ink.y, 0.0f, 0.0f), gid);
        return;
    }
    // The settled pigment's fixed part (step 3.24): pressed in by the brush or stained into the
    // paper; only the rest, the loose part, can be lifted back into water.
    float4 fixedPart = min(fixedIn.read(gid), deposit);
    float dt = params.dt;

    // Fluxes across the four faces, positive into this cell. Each face's flux is computed from the
    // same values by the cells on both sides, so water and pigment are only ever moved.
    float waterFlux = 0.0f;
    float4 pigmentFlux = 0.0f;
    float inkFlux = 0.0f;
    // Silk (step 3.59): the wicking moves all its water (below); the flow does not run.
    if (!SurfaceWicks) {
    float2 own = velocity.read(gid).xy;
    float left = gid.x > 0 ? velocity.read(gid - uint2(1, 0)).x : 0.0f;
    float top = gid.y > 0 ? velocity.read(gid - uint2(0, 1)).y : 0.0f;
    // Right and bottom faces: positive velocity leaves this cell.
    for (int axis = 0; axis < 2; axis++) {
        float u = own[axis];
        if (u > 0.0f) {
            waterFlux -= u * dt * h;
            pigmentFlux -= u * dt * pigment;
            inkFlux -= u * dt * ink.x;
        } else if (u < 0.0f) {
            uint2 n = gid + (axis == 0 ? uint2(1, 0) : uint2(0, 1));
            waterFlux -= u * dt * waterIn.read(n).r;
            pigmentFlux -= u * dt * pigmentIn.read(n);
            inkFlux -= u * dt * penAt(penIn, n).x;
        }
    }
    // Left and top faces: positive velocity enters this cell.
    float incoming[2] = { left, top };
    for (int axis = 0; axis < 2; axis++) {
        float u = incoming[axis];
        if (u > 0.0f) {
            uint2 n = gid - (axis == 0 ? uint2(1, 0) : uint2(0, 1));
            waterFlux += u * dt * waterIn.read(n).r;
            pigmentFlux += u * dt * pigmentIn.read(n);
            inkFlux += u * dt * penAt(penIn, n).x;
        } else if (u < 0.0f) {
            waterFlux += u * dt * h;
            pigmentFlux += u * dt * pigment;
            inkFlux += u * dt * ink.x;
        }
    }
    }

    // Backruns (step 3.23): water standing deeper than its damp neighbour's, where that neighbour's
    // pigment has settled (past its shine), runs into it faster, carrying its pigment; how readily
    // a cell takes it varies with the paper's height and a fixed noise, so the front branches.
    // Each face's flux comes from the same old values seen from both cells, so it only moves water.
    if (params.backrun > 0.0f) {
        bool open = backrunOpen(h, damp, pigment, deposit - fixedPart, params);
        float arrived = 0.0f;
        float take = open ? backrunBranch(gid, paper.read(gid).r, params) : 0.0f;
        const int2 offsets[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
        for (int k = 0; k < 4; k++) {
            int2 m = int2(gid) + offsets[k];
            if (m.x < 0 || m.y < 0 || m.x >= int(size.x) || m.y >= int(size.y)) {
                continue;
            }
            uint2 n = uint2(m);
            float hn = waterIn.read(n).r;
            float4 pn = pigmentIn.read(n);
            if (hn > h + BackrunGap && open) {
                float f = min(params.backrun * BackrunRate * dt * (hn - h - BackrunGap) * take, 0.2f * hn);
                waterFlux += f;
                pigmentFlux += pn * (f / max(hn, 1e-4f));
                inkFlux += penAt(penIn, n).x * (f / max(hn, 1e-4f));
                arrived += f;
            } else if (h > hn + BackrunGap
                       && backrunOpen(hn, dampIn.read(n).r, pn, depositIn.read(n) - min(fixedIn.read(n), depositIn.read(n)), params)) {
                float f = min(params.backrun * BackrunRate * dt * (h - hn - BackrunGap)
                              * backrunBranch(n, paper.read(n).r, params), 0.2f * h);
                waterFlux -= f;
                pigmentFlux -= pigment * (f / max(h, 1e-4f));
                inkFlux -= ink.x * (f / max(h, 1e-4f));
            }
        }
        // Water running in lifts the loose part of the settled pigment, to be carried on.
        // So does new water standing on it (the centre of a dab on a settled wash).
        float standing = open ? saturate((h - BackrunLiftDepth) / 0.1f) : 0.0f;
        float arriving = saturate(arrived / (BackrunLiftDepth * dt));
        if (arriving > 0.0f || standing > 0.0f) {
            float lift = min(params.backrun * BackrunLift * dt * max(arriving, standing), 1.0f);
            float4 loose = (deposit - fixedPart) * lift;
            pigment += loose;
            deposit -= loose;
        }
    }

    bool wasWet = isWet(h, damp, params);
    if (params.wickRate > 0.0f) {
        // Silk (step 3.39): the wicking below moves all its water; none flows over it.
        waterFlux = 0.0f;
        pigmentFlux = 0.0f;
        inkFlux = 0.0f;
    }
    h = max(h + waterFlux, 0.0f);
    pigment = max(pigment + pigmentFlux, 0.0f);
    ink.x = max(ink.x + inkFlux, 0.0f);

    // Neighbours' water, for the wetting front and capillary spread of a dry cell.
    float4 neighbours = 0.0f;   // left, right, up, down
    if (!wasWet) {
        neighbours.x = gid.x > 0 ? waterIn.read(gid - uint2(1, 0)).r : 0.0f;
        neighbours.y = gid.x + 1 < size.x ? waterIn.read(gid + uint2(1, 0)).r : 0.0f;
        neighbours.z = gid.y > 0 ? waterIn.read(gid - uint2(0, 1)).r : 0.0f;
        neighbours.w = gid.y + 1 < size.y ? waterIn.read(gid + uint2(0, 1)).r : 0.0f;
        // On silk (step 3.39) damp neighbours wick into it too.
        bool dampNear = false;
        if (params.wickRate > 0.0f) {
            for (int y = -1; y <= 1 && !dampNear; y++) {
                for (int x = -1; x <= 1 && !dampNear; x++) {
                    int2 m = int2(gid) + int2(x, y);
                    dampNear = m.x >= 0 && m.y >= 0 && m.x < int(size.x) && m.y < int(size.y) && dampIn.read(uint2(m)).r > 0.0f;
                }
            }
        }
        if (all(neighbours == 0.0f) && damp == 0.0f && all(pigment == 0.0f) && ink.x == 0.0f && !dampNear) {
            // Dry paper with no water near: nothing changes, the settled pigment stays exactly as it is.
            waterOut.write(float4(0.0f), gid);
            dampOut.write(float4(0.0f), gid);
            pigmentOut.write(float4(0.0f), gid);
            depositOut.write(deposit, gid);
            fixedOut.write(fixedPart, gid);
            if (SurfaceHasPen) penOut.write(float4(0.0f, ink.y, 0.0f, 0.0f), gid);
            return;
        }
    }

    // Silk wicks (steps 3.39, 3.40): the water a cell holds, standing and soaked in, drives it:
    // its saturation (damp + standing depth over the capacity). Water moves from more saturated
    // cells to less, carrying its dye (upwind), so a pool drains out through the silk. Between wet
    // cells it moves along lines of wet cells, in all eight directions; into a dry cell only from a
    // neighbour saturated past the dry cell's level, which it fills until it is wet. Each pair's
    // exchange is computed from the same old values seen from both cells, so water and dye are
    // only moved.
    if (SurfaceWicks) {
        int centre = (int(local.y) + WickReach) * WickTile + int(local.x) + WickReach;
        WickCell cell;
        cell.gid = gid;
        cell.wasWet = wasWet;
        cell.cap = params.capacity;
        cell.invCap = 1.0f / params.capacity;
        cell.h0 = waterIn.read(gid).r;
        cell.d0 = dampIn.read(gid).r;
        cell.p0 = pigmentIn.read(gid);
        cell.q0 = ink.x;
        cell.s0 = cell.d0 + cell.h0 * cell.invCap;
        float invW0 = 1.0f / max(cell.h0 + cell.d0 * cell.cap, 1e-6f);
        cell.out0 = WickDyeCarry * cell.p0 * invW0;
        cell.outInk0 = WickDyeCarry * cell.q0 * invW0;
        // At most all of a cell's water leaves it in one step.
        cell.k = min(params.wickRate * dt, 1.0f / (4.0f * float(WickReach))) * exp(-0.5f * WickWander);
        cell.kFront = min(params.wickRate * dt, WickFrontLimit) * exp(-0.5f * WickWander);
        // A dry cell's level, the wet neighbour must be saturated past (only a dry cell needs it).
        cell.ownLevel = wasWet ? 0.0f : params.wickLevel * pow(frontResistance(gid, paper.read(gid).r, params), WickRoughness);
        cell.ownUneven = float(tileCell[centre].z);
        // The spread (step 3.59, as surfaceDiffuse's on silk): through standing water by its
        // concentration, else between the damp threads by amount.
        cell.kWater = min(params.diffusion, WickSpreadLimit);
        cell.kDamp = min(params.dampSpread, WickSpreadLimit);
        cell.c0 = cell.h0 > 0.0f ? cell.p0 / cell.h0 : 0.0f;
        cell.cq0 = cell.h0 > 0.0f ? cell.q0 / cell.h0 : 0.0f;
        cell.gained = 0.0f;
        cell.dye = 0.0f;
        cell.inkDye = 0.0f;
        cell.ownOut = 0.0f;
        cell.ownSpread = 0.0f;
        cell.ownAmount = 0.0f;
        // Even steps along the axes, odd ones along the diagonals (step 3.59).
        if ((params.step & 1u) != 0u) {
            wickLines<true>(cell, centre, tileCell, tilePigment, paper, params);
        } else {
            wickLines<false>(cell, centre, tileCell, tilePigment, paper, params);
        }
        float gained = cell.gained;
        float cap = cell.cap;
        float4 dye = cell.dye + cell.ownOut * cell.out0 - cell.ownSpread * cell.c0 - cell.ownAmount * cell.p0;
        float inkDye = cell.inkDye + cell.ownOut * cell.outInk0 - cell.ownSpread * cell.cq0 - cell.ownAmount * cell.q0;
        pigment = max(pigment + dye, 0.0f);
        ink.x = max(ink.x + inkDye, 0.0f);
        if (gained >= 0.0f) {
            damp += gained / cap;
            h += max(damp - 1.0f, 0.0f) * cap;
            damp = min(damp, 1.0f);
        } else {
            // Taken from the standing water first, then from the damp (never more than the cell
            // holds: k bounds its outflow).
            float fromStanding = min(h, -gained);
            h -= fromStanding;
            damp = max(damp - (-gained - fromStanding) / cap, 0.0f);
        }
    } else if (params.wickRate > 0.0f) {
        // 3.40's wicking, every pair from the textures: a transport built without the wick
        // constant (paper's) never runs it, but keeps it so it compiles exactly as before 3.59
        // (paper's results bit for bit).
        const int2 offsets[8] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1),
                                  int2(-1, -1), int2(1, 1), int2(1, -1), int2(-1, 1) };
        float cap = params.capacity;
        float h0 = waterIn.read(gid).r, d0 = dampIn.read(gid).r;
        float4 p0 = pigmentIn.read(gid);
        float q0 = ink.x;
        float s0 = d0 + h0 / cap, w0 = max(h0 + d0 * cap, 1e-6f);
        // At most all of a cell's water leaves it in one step.
        float k = min(params.wickRate * dt, 1.0f / (4.0f * float(Wick340Reach) + 4.0f * float(Wick340DiagonalReach) * WickFrontDiagonal))
            * exp(-0.5f * WickWander);
        float ownLevel = params.wickLevel * pow(frontResistance(gid, paper.read(gid).r, params), WickRoughness);
        float gained = 0.0f;
        float4 dye = 0.0f;
        float inkDye = 0.0f;
        for (int i = 0; i < 8; i++) {
            bool diagonal = i >= 4;
            int reachLimit = diagonal ? Wick340DiagonalReach : Wick340Reach;
            float weight = diagonal ? WickFrontDiagonal : 1.0f;
            for (int r = 1; r <= reachLimit; r++) {
                int2 m = int2(gid) + offsets[i] * r;
                if (m.x < 0 || m.y < 0 || m.x >= int(size.x) || m.y >= int(size.y) || resistAt(resist, uint2(m)).x > ResistCell) {
                    break;
                }
                float hn = waterIn.read(uint2(m)).r, dn = dampIn.read(uint2(m)).r;
                float sn = dn + hn / cap;
                bool wetThere = isWet(hn, dn, params);
                bool flows;
                if (wasWet && wetThere) {
                    flows = true;
                } else if (r == 1 && wasWet != wetThere) {
                    // The front: the wet one of the pair must be saturated past the dry one's level.
                    flows = wasWet ? s0 > params.wickLevel * pow(frontResistance(uint2(m), paper.read(uint2(m)).r, params), WickRoughness)
                                   : sn > ownLevel;
                } else {
                    flows = false;
                }
                if (flows) {
                    float ease = pow(saturate(0.5f * (s0 + sn)), WickSharpness);
                    // The unevenness at the pair's midpoint: the same seen from both ends.
                    float uneven = exp(WickWander * wickUnevenness(float2(gid) + 0.5f + 0.5f * float2(offsets[i] * r), params));
                    float moved = k * weight * ease * uneven * (sn - s0) * cap;
                    gained += moved;
                    // The dye moves a little slower than the water (WickDyeCarry), so the water runs
                    // ahead and the dye fades out over a band at the edge.
                    dye += WickDyeCarry * (moved > 0.0f ? moved * pigmentIn.read(uint2(m)) / max(hn + dn * cap, 1e-6f) : moved * p0 / w0);
                    inkDye += WickDyeCarry * (moved > 0.0f ? moved * penAt(penIn, uint2(m)).x / max(hn + dn * cap, 1e-6f) : moved * q0 / w0);
                }
                if (!wasWet || !wetThere) {
                    // Past a dry cell no line of wet cells continues.
                    break;
                }
            }
        }
        pigment = max(pigment + dye, 0.0f);
        ink.x = max(ink.x + inkDye, 0.0f);
        if (gained >= 0.0f) {
            damp += gained / cap;
            h += max(damp - 1.0f, 0.0f) * cap;
            damp = min(damp, 1.0f);
        } else {
            // Taken from the standing water first, then from the damp (never more than the cell
            // holds: k bounds its outflow).
            float fromStanding = min(h, -gained);
            h -= fromStanding;
            damp = max(damp - (-gained - fromStanding) / cap, 0.0f);
        }
    }

    // Absorption: the paper takes water until it is saturated (damp 1).
    float soaked = min(h, params.absorbency * dt * max(1.0f - damp, 0.0f));
    h -= soaked;
    damp = min(damp + soaked / params.capacity, 1.0f);

    // Evaporation, faster where the wet area ends; the paper dries once no water stands on it.
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 blurredArea = blurred.sample(linearClamp, (float2(gid) + 0.5f) / float2(size)).rg;
    float blurredWet = blurredArea.x;
    // Watercolour paper (step P3): an edge is wet next to dry paper. Where the water is fresh (a
    // wash brush laid it within WashHold seconds, washFresh), the wet area's border is where the
    // next stroke of the same wash joins it: no faster drying and no rim there; the outer edge of
    // the wash dries faster and darker once its water is no longer fresh.
    float holding = saturate(blurredArea.y * WashFreshHold);
    float edge = saturate(2.0f * (1.0f - blurredWet)) * (1.0f - holding);
    float evaporation = params.dryingRate * dt * (1.0f + params.edgeEvaporation * edge);
    if (resistHere.y > 0.0f) {
        evaporation *= 1.0f + ResistPoolEvaporation * resistHere.y;
    }
    if (h > 0.0f) {
        h = max(h - evaporation, 0.0f);
    } else {
        damp = max(damp - evaporation / params.capacity, 0.0f);
    }

    // Wetting front: a dry cell next to water deeper than its pinning depth becomes wet at once, so
    // the water can flow on into it; shallower water wets it slowly by capillary action, faster
    // along the fibres. The pinning depth varies over the paper (step 3.16): lower in the tooth's
    // valleys and in a fixed, seeded unevenness of the sizing, and water along the fibres (x) counts
    // for more, so a wash's edge advances unevenly and dries with an organic outline. Nothing here
    // changes from frame to frame.
    // On silk (step 3.39) the wicking above is the front.
    if (!wasWet && params.wickRate == 0.0f) {
        // The front itself is the same in every direction (step 3.22): weighting the water along
        // the fibres (x) let each row of cells run ahead of the next on a wash's left and right
        // edges, which dried as straight horizontal streaks. The fibres keep a small bias in the
        // slow capillary wetting only.
        float bias = FibreCapillaryBias * params.anisotropy;
        float along = 1.0f + bias, across = 1.0f - bias;
        float front = max(max(neighbours.x, neighbours.y), max(neighbours.z, neighbours.w));
        damp += params.capillary * dt * (along * (neighbours.x + neighbours.y) + across * (neighbours.z + neighbours.w));
        // Long fibres (step 3.25) wick: water beside a fibre runs into it at a fraction of the depth;
        // between the fibres it is held back, so the ink runs out along them in feathers.
        float wick = params.fibreWick > 0.0f ? exp(params.fibreWick * (params.fibreBase - fibres.read(gid).r)) : 1.0f;
        if (front > params.pinDepth * frontResistance(gid, paper.read(gid).r, params) * wick) {
            damp = max(damp, params.wetThreshold);
        }
        damp = min(damp, 1.0f);
    }

    // Settling: pigment deposits where the water is shallow and the paper low, and lifts back a
    // little where the water is deep. Across a wash's edge zone it settles faster, most at the edge
    // (step 3.16): pigment drawn outward settles over a band rather than all in the last cells.
    // The tooth only lowers settling with granulation (0: a flat wash settles evenly).
    // Granulating inks (step 3.22) settle faster in the valleys and slower on the peaks.
    // Never below GranulationFloor (step P1): a strong granulation (the Granulating preset's 0.7)
    // stopped the peaks settling at all, and they dried bare inside a wet wash.
    float4 low = max(1.0f - 2.0f * params.granulation * params.granulates * (paper.read(gid).r - 0.5f), GranulationFloor);
    float shallow = saturate(1.0f - h / params.shallowDepth);
    float deep = saturate(h / params.deepDepth - 1.0f);
    float rim = saturate(1.6f * (1.0f - blurredWet)) * (1.0f - holding);
    float pool = resistHere.y > 0.0f ? 1.0f + ResistPoolSettle * resistHere.y : 1.0f;
    // Silk (step 3.40): the dye stays in the water while the silk is wet, so it travels evenly with
    // the wicking; it fixes at the drying rim (and as the silk dries, below).
    if (params.wickRate > 0.0f) {
        pool *= WickSettle + rim * rim;
    }
    float4 down = pigment * min(params.depositRate * dt * (0.2f + shallow) * low * (1.0f + params.rimSettle * rim * rim) * pool, 1.0f);
    float inkDown = ink.x * min(params.depositRate * penSettle * dt * (0.2f + shallow) * (1.0f + params.rimSettle * rim * rim) * pool, 1.0f);
    ink += float2(-inkDown, inkDown);
    float4 up = max(deposit - fixedPart, 0.0f) * min(params.liftRate * dt * deep, 1.0f);
    pigment += up - down;
    deposit += down - up;
    fixedPart += params.staining * down;

    // Dry: with no water left, all the pigment in it settles.
    // Without standing water the pigment settles, except in wet silk (step 3.39), where the wicking
    // carries the dye on through the damp threads; it settles there at the rate above.
    if (h <= 0.0f && !(params.wickRate > 0.0f && damp >= params.wetThreshold)) {
        deposit += pigment;
        fixedPart += params.staining * pigment;
        pigment = 0.0f;
        ink = float2(0.0f, ink.x + ink.y);
    }
    h = max(h, 0.0f);

    waterOut.write(float4(ditheredHalf(h, hashUnit(gid, params.step, 0))), gid);
    dampOut.write(float4(ditheredHalf(damp, hashUnit(gid, params.step, 1))), gid);
    pigmentOut.write(ditheredHalf4(pigment, gid, params.step, 2), gid);
    float4 settledOut = ditheredHalf4(deposit, gid, params.step, 6);
    depositOut.write(settledOut, gid);
    fixedOut.write(min(fixedPart, settledOut), gid);
    if (SurfaceHasPen) penOut.write(float4(ditheredHalf(ink.x, hashUnit(gid, params.step, 27)), ditheredHalf(ink.y, hashUnit(gid, params.step, 28)), 0.0f, 0.0f), gid);
}

// MARK: - Pigment spread

// Pigment spreads through the wet area (one explicit pass of several per step). Each cell exchanges
// pigment with the cells 1 to SpreadReach (6) away along x and y where every cell between them is
// wet too:
// - through standing water, by molecular diffusion of its concentration: k × the shallower of the
//   two depths × the difference in concentration, slower again in water shallower than the deep
//   depth (fast in deep water, almost none in a thin drying film, so a drying wash's pigment is not
//   gathered into its last puddles);
// - from water into damp paper beside it that holds none, k × the difference in amount: the
//   feathery fringe of a bloom (the pigment that arrives settles in the next step).
// Each exchange is the same seen from both ends of a pair, so pigment is only ever moved, and never
// into, out of or across dry paper; with k at most 1 / (4 × reach), no cell gives away more than it
// has. The long reach spreads Σ s² = 91 k cells² per pass (D t = k Σ s²) where one cell's reach
// spreads k, so two passes a step do what twelve would: each pass writes the whole field, and that
// memory traffic, not the arithmetic, is its cost.
// Threadgroups are 16×16 (FluidSimulation.threadgroupSize); each loads its cells and SpreadReach
// more on every side into threadgroup memory once, rather than every cell reading its neighbours.
// The tile holds halves (step 3.61): every value comes from a 16-bit float texture, so a half holds
// it exactly, and the smaller tile (11 KB, was 22) lets more threadgroups run at once.
constant int SpreadReach = 6;
constant int SpreadGroup = 16;
constant int SpreadTile = SpreadGroup + 2 * SpreadReach;

kernel void surfaceDiffuse(texture2d<float, access::read> water [[texture(0)]],
                           texture2d<float, access::read> damp [[texture(1)]],
                           texture2d<float, access::read> pigmentIn [[texture(2)]],
                           texture2d<float, access::write> pigmentOut [[texture(3)]],
                           texture2d<float, access::read> penIn [[texture(4)]],
                           texture2d<float, access::write> penOut [[texture(5)]],
                           constant SurfaceParams &params [[buffer(0)]],
                           constant uint &pass [[buffer(1)]],
                           device const uint *blocks [[buffer(2)]],
                           uint2 blockIndex [[threadgroup_position_in_grid]],
                           uint2 local [[thread_position_in_threadgroup]],
                           uint2 groupSize [[threads_per_threadgroup]])
{
    threadgroup half4 tilePigment[SpreadTile * SpreadTile];
    // x: depth (negative: not wet), y: dampness, z: the pen's India ink in the water (step 3.47).
    threadgroup half4 tileWater[SpreadTile * SpreadTile];
    uint2 gid = regionCellOf(blocks, blockIndex.x, uint2(0));
    uint2 group = gid / uint(SpreadGroup);
    gid += local;

    int2 size = int2(water.get_width(), water.get_height());
    int2 origin = int2(group) * SpreadGroup - SpreadReach;
    uint threads = groupSize.x * groupSize.y;
    for (uint i = local.y * groupSize.x + local.x; i < uint(SpreadTile * SpreadTile); i += threads) {
        int2 c = origin + int2(int(i) % SpreadTile, int(i) / SpreadTile);
        float2 wd = float2(-1.0f, 0.0f);
        float4 p = 0.0f;
        float q = 0.0f;
        if (c.x >= 0 && c.y >= 0 && c.x < size.x && c.y < size.y) {
            float h = water.read(uint2(c)).r, d = damp.read(uint2(c)).r;
            if (isWet(h, d, params)) {
                wd = float2(h, d);
                p = pigmentIn.read(uint2(c));
                q = penAt(penIn, uint2(c)).x;
            }
        }
        tileWater[i] = half4(half2(wd), half(q), 0.0h);
        tilePigment[i] = half4(p);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (int(gid.x) >= size.x || int(gid.y) >= size.y) {
        return;
    }
    int2 at = int2(local) + SpreadReach;
    int index = at.y * SpreadTile + at.x;
    float4 own = float4(tileWater[index]);
    if (own.x < 0.0f) {
        // Not wet: unchanged (its pigment was not loaded).
        pigmentOut.write(pigmentIn.read(gid), gid);
        if (SurfaceHasPen) penOut.write(penIn.read(gid), gid);
        return;
    }
    float h = own.x, d = own.y;
    float4 p = float4(tilePigment[index]);
    float limit = 1.0f / float(4 * SpreadReach);
    float kWater = min(params.diffusion, limit), kDamp = min(params.dampSpread, limit);
    float4 c = h > 0.0f ? p / h : 0.0f;
    float4 change = 0.0f;
    float q = own.z;
    float cq = h > 0.0f ? q / h : 0.0f;
    float inkChange = 0.0f;
    // Even passes reach along x and y; odd passes along the diagonals, at half the weight per
    // neighbour (a diagonal step of s moves s in both x and y, so the same spread). Alternating the
    // two makes the spread round (step 3.17): reaching along the axes alone spreads faster along x
    // and y than along the diagonals at fine scales.
    bool diagonal = (pass & 1u) != 0u;
    int steps[4] = { -1, 1, -SpreadTile, SpreadTile };
    if (diagonal) {
        steps[0] = -SpreadTile - 1; steps[1] = SpreadTile + 1; steps[2] = -SpreadTile + 1; steps[3] = SpreadTile - 1;
        kWater *= 0.5f;
        kDamp *= 0.5f;
    }
    for (int i = 0; i < 4; i++) {
        for (int reach = 1; reach <= SpreadReach; reach++) {
            int n = index + steps[i] * reach;
            float4 other = float4(tileWater[n]);
            if (other.x < 0.0f) {
                break;
            }
            float hn = other.x, dn = other.y;
            float4 pn = float4(tilePigment[n]);
            float qn = other.z;
            if (h > 0.0f && hn > 0.0f) {
                float shallower = min(min(h, hn), 1.0f);
                float k = kWater * shallower * saturate(shallower / params.deepDepth);
                change += k * (pn / hn - c);
                inkChange += k * (qn / hn - cq);
            } else if (h > 0.0f || hn > 0.0f || params.wickRate > 0.0f) {
                // Silk (step 3.39): dye also spreads between damp cells, carried by the wicking.
                change += kDamp * min(d, dn) * (pn - p);
                inkChange += kDamp * min(d, dn) * (qn - q);
            }
        }
    }
    // Each pass rounds with its own random numbers (channels 32 + 4 × pass).
    pigmentOut.write(ditheredHalf4(max(p + change, 0.0f), gid, params.step, 32u + 4u * pass), gid);
    if (SurfaceHasPen) penOut.write(float4(ditheredHalf(max(q + inkChange, 0.0f), hashUnit(gid, params.step, 64u + pass)), penIn.read(gid).g, 0.0f, 0.0f), gid);
}

// MARK: - Paint on canvas (step 3.28)

// Must match PaintGPUParams in PaintSimulation.swift (128 bytes).
struct PaintParams {
    float4 weave;       // x: canvas px per thread, y: irregularity 0...1, z: cells per canvas px, w: seed
    float4 paint;       // x: paint height (canvas px) per unit of stamp water × richness × tip load
                        // y: skin depth (canvas px) whose colour shows; z: wetness kept by this drying step
                        // w: edge wobble, as a share of the brush's half width (step 3.29)
    float4 colours[4];  // the slots' paint colours, linear Display P3
    float4 ridges;      // step 3.30: x: ridge wander (clump spacings), y: ridge variation 0...1,
                        // z: share of organic noise in where thin paint catches
                        // w: cover depth, canvas px: paint this thick covers 63% (step 3.32)
    float4 threads;     // step 3.54: x: thread thickness spread, y: slub rise, z, w: where in the
                        // slub noise's range slubs begin and are full (canvas: 0.2, 0.35, 0.68, 0.85)
    float4 catching;    // step 3.55: the soft weave catch: x: catch pixels, y: catch softness; step 4.6: z: wet pickup rate (0.8), w: fresh paint's wetness (1) (canvas:
                        // 2, 0.25)
};

// Lengths along the stroke (canvas px) over which ridges wander, rise and fall, and fade (step 3.30).
constant float RidgeWanderLength = 140.0f;
constant float RidgeRiseLength = 90.0f;
constant float RidgeFadeLength = 220.0f;
// Ridges are full above this load and gone below the thin one (step 3.30).
constant float RidgeFullLoad = 0.45f;
constant float RidgeThinLoad = 0.15f;

// A dry brush's richness from its load: must match BrushModel.dryRichness.
static float dryRichness(float load)
{
    float dryness = saturate((0.38f - load) / 0.15f);
    return 1.0f + dryness * (0.7f / max(load, 0.05f) - 1.0f);
}

// Dragged thin paint (step 3.31): streak noise scales, canvas px across and along the stroke...
constant float DragFineAcross = 4.0f;
constant float DragFineAlong = 60.0f;
constant float DragCoarseAcross = 10.0f;
constant float DragCoarseAlong = 160.0f;
// ...and how far below every height the threshold sits while the brush is full.
constant float DragClear = 0.2f;
// How much an emptier tip catches less: small, as the tips' loads repeat with the bristle clumps.
constant float DragTipLoad = 0.05f;
// Soft weave catch (step 3.32): the ramp's half width in catch height (the weave spans about
// 0...0.9), widened where the catch height changes faster than over a number of canvas px (both
// the material's since step 3.55, params.catching), and the thresholds between which the paint
// turns thin and stops building up.
constant float CatchThinFrom = 0.15f;
constant float CatchThinTo = 0.35f;

// The height thin paint catches above at a brush load: BrushModel.dryThreshold's curve (rising from
// load 0.38 towards 0.75), its corner smoothed and lowered by DragClear while the brush is full, so
// the coverage falls smoothly as the load does.
static float dragThreshold(float load)
{
    const float dryLoad = 0.38f, drySpan = 0.15f, dryTop = 0.75f, corner = 0.08f;
    float x = (dryLoad - load) / corner;
    float past = corner * (x > 20.0f ? x : log(1.0f + exp(x)));
    float rise = dryTop * (1.0f - exp(-past / drySpan));
    return rise * (1.0f + DragClear / dryTop) - DragClear;
}

// valueNoise mapped to 0...1.
static float unitNoise(float2 p, uint seed)
{
    return 0.5f + 0.5f * valueNoise(p, seed);
}

// One thread's profile across its width: round, flattened a little (spun yarn), 0 at its edges.
// Irregular threads (step 3.34): length scale of the slub noise, sideways wander (canvas px) and its
// length scale. The thickness spread, the slub rise and the part of the slub noise's range that
// makes a slub are the material's (params.threads, step 3.54).
constant float SlubLength = 45.0f;
constant float ThreadWander = 0.4f;
constant float ThreadWanderLength = 90.0f;

static float threadProfile(float f, float width)
{
    float x = saturate((f - 0.5f) / max(width, 0.2f) + 0.5f);
    return sqrt(max(sin(M_PI_F * x), 0.0f));
}

// The canvas weave, 0...1 high: plain weave, warp threads (vertical) and weft threads (horizontal)
// crossing over and under each other in turn, about `weave.x` canvas px per thread. Threads wander
// a little, vary in thickness and height, and carry a fine fibre noise (`weave.y`).
kernel void paintWeave(texture2d<float, access::write> weave [[texture(0)]],
                       constant PaintParams &params [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= weave.get_width() || gid.y >= weave.get_height()) {
        return;
    }
    float irregular = params.weave.y;
    uint seed = uint(params.weave.w);
    float2 p = (float2(gid) + 0.5f) / params.weave.z;   // canvas px
    float s = params.weave.x;
    // Threads wander slowly across their direction.
    // Thread spacing varies along the cloth (step 3.29): a slow wave in each thread's position, so
    // the threads are not on an even grid.
    float u = p.x / s + irregular * 0.35f * (valueNoise(float2(p.y / (9.0f * s), p.x / (40.0f * s)), seed) - 0.5f)
        + irregular * 2.0f * (valueNoise(float2(p.x / (5.0f * s), 0.5f), seed + 7u) - 0.5f);
    float v = p.y / s + irregular * 0.35f * (valueNoise(float2(p.x / (9.0f * s), p.y / (40.0f * s)), seed + 1u) - 0.5f)
        + irregular * 2.0f * (valueNoise(float2(0.5f, p.y / (5.0f * s)), seed + 8u) - 0.5f);
    // Each thread wanders sideways slowly by up to ThreadWander canvas px along its length (step 3.34).
    int i0 = int(floor(u)), j0 = int(floor(v));
    u += ThreadWander / s * valueNoise(float2(p.y / ThreadWanderLength, float(i0) * 1.37f), seed + 9u);
    v += ThreadWander / s * valueNoise(float2(p.x / ThreadWanderLength, float(j0) * 1.37f), seed + 10u);
    int i = int(floor(u)), j = int(floor(v));
    float fu = u - float(i), fv = v - float(j);
    bool warpOver = ((i + j) & 1) == 0;
    // Each thread its own thickness and height.
    float warpWidth = 0.85f + irregular * 0.3f * (latticeHash(int2(i, 7), seed + 2u) - 0.5f);
    float weftWidth = 0.85f + irregular * 0.3f * (latticeHash(int2(13, j), seed + 3u) - 0.5f);
    float warpHeight = 1.0f + irregular * 0.4f * (latticeHash(int2(i, 3), seed + 4u) - 0.5f);
    float weftHeight = 1.0f + irregular * 0.4f * (latticeHash(int2(5, j), seed + 5u) - 0.5f);
    // Irregular threads (step 3.34): each its own thickness (±threads.x), and slubs, thicker
    // stretches along it (20 to 80 px, up to +threads.y, more of them the lower threads.z).
    float threadThickness = params.threads.x, slubRise = params.threads.y;
    float warpOwn = 1.0f + threadThickness * latticeHash(int2(i, 17), seed + 11u);
    float weftOwn = 1.0f + threadThickness * latticeHash(int2(19, j), seed + 12u);
    float warpSlub = slubRise * smoothstep(params.threads.z, params.threads.w, unitNoise(float2(p.y / SlubLength, float(i) * 1.91f), seed + 13u));
    float weftSlub = slubRise * smoothstep(params.threads.z, params.threads.w, unitNoise(float2(p.x / SlubLength, float(j) * 1.91f), seed + 14u));
    warpWidth *= warpOwn * (1.0f + warpSlub);
    weftWidth *= weftOwn * (1.0f + weftSlub);
    warpHeight *= warpOwn * (1.0f + warpSlub);
    weftHeight *= weftOwn * (1.0f + weftSlub);
    // Along its length a thread rises over the crossing thread and dips under the next.
    float tv = 2.0f * M_PI_F * (fv - 0.5f), tu = 2.0f * M_PI_F * (fu - 0.5f);
    float warpLift = warpOver ? 0.75f + 0.25f * cos(tv) : 0.25f - 0.25f * cos(tv);
    float weftLift = warpOver ? 0.25f - 0.25f * cos(tu) : 0.75f + 0.25f * cos(tu);
    float warp = threadProfile(fu, warpWidth) * (0.35f + 0.65f * warpLift) * warpHeight;
    float weft = threadProfile(fv, weftWidth) * (0.35f + 0.65f * weftLift) * weftHeight;
    float fibre = irregular * 0.12f * (valueNoise(p / 1.3f, seed + 6u) - 0.5f);
    weave.write(float4(saturate(max(warp, weft) * 0.9f + fibre)), gid);
}

// Bare canvas: no paint; the colour holds the primed canvas (what thin paint mixes with).
kernel void paintClear(texture2d<float, access::write> height [[texture(0)]],
                       texture2d<float, access::write> colour [[texture(1)]],
                       texture2d<uint, access::write> owner [[texture(2)]],
                       texture2d<float, access::write> under [[texture(3)]],
                       constant float4 &canvasColour [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= height.get_width() || gid.y >= height.get_height()) {
        return;
    }
    height.write(float4(0.0f), gid);
    colour.write(float4(canvasColour.rgb, 0.0f), gid);
    owner.write(uint4(0u), gid);
    under.write(float4(0.0f), gid);
}


// MARK: Pigment mixing (step 3.35)

// Paint colours mix as pigments, not as light: two-constant Kubelka-Munk per colour channel. Each
// paint's absorption K and scattering S come from its own colour: its reflectance R (the linear
// colour, held off the extremes by PigmentFloor, since no real pigment absorbs a channel entirely;
// 0.18 keeps red and blue's mix at over 60% of their chroma, a clear purple)
// gives K/S = (1 - R)² / 2R; S rises with the paint's lightness (whites scatter, so they tint
// strongly; dark paints scatter little). A mix sums K and S by amount and turns K/S back into R:
// R = 1 + K/S - sqrt((K/S)² + 2 K/S). What the floor took off each colour (its residual) is mixed
// linearly and added back, so a paint mixed with itself, or alone, keeps its exact colour. Red and
// blue so give a dark purple, not RGB's grey. Must match PigmentMix in Pigment.swift.
constant float PigmentFloor = 0.18f;
constant float PigmentCeiling = 0.995f;

struct Pigment {
    float3 k;           // absorption per unit amount
    float s;            // scattering per unit amount
    float3 residual;    // colour the floor took off
};

static Pigment pigmentOf(float3 colour)
{
    float3 r = clamp(colour, PigmentFloor, PigmentCeiling);
    Pigment p;
    p.s = 0.3f + 0.7f * dot(r, float3(0.2290f, 0.6917f, 0.0793f));
    p.k = p.s * (1.0f - r) * (1.0f - r) / (2.0f * r);
    p.residual = colour - r;
    return p;
}

// The colour of a mix holding absorption k, scattering s and residual × amount `residual`, of
// `amount` in all.
static float3 pigmentColour(float3 k, float s, float3 residual, float amount)
{
    float3 ks = k / max(s, 1e-6f);
    float3 r = 1.0f + ks - sqrt(ks * ks + 2.0f * ks);
    return max(r + residual / max(amount, 1e-9f), 0.0f);
}

// `a` and `b` mixed as pigments, b's share t.
static float3 pigmentMix(float3 a, float3 b, float t)
{
    Pigment pa = pigmentOf(a), pb = pigmentOf(b);
    return pigmentColour(mix(pa.k, pb.k, t), mix(pa.s, pb.s, t), mix(pa.residual, pb.residual, t), 1.0f);
}

// MARK: Wet pickup (step 3.35)

// Where a tip passes over wet paint it takes up the pickup rate (params.catching.z, 0.8 bundled,
// step 4.6; the constant PickupRate before) of the paint's height per stamp under
// its full touch, scaled by the paint's wetness above PickupWet (dried paint stays put). Each
// stamp the tip lays CarryRelease of what it carries, spread over its own footprint, so the smear
// fades along the stroke. Carry per tip (three float4): K × amount and S × amount, then residual ×
// amount and the amount (canvas px of paint × cells), then the tip's footprint this stamp. account: 0 paint taken from the canvas,
// 1 carried paint laid, 2 paint the tips estimated they took, 3 carry left on the brush when a new
// stroke empties it (all in px × cells).
constant float PickupWet = 0.05f;
constant float CarryRelease = 0.03f;
constant uint MaxCarryTips = 256;

// Bristles take up wet paint unevenly (step 3.36): each tip its own share of the pickup rate, 0 to
// TipPickupMax, most low, a few heavy, so the carried colour drags in streaks, some bristle tracks
// heavy with it, some clean. Fixed by the tip's place in the brush (which varies by stroke).
constant float TipPickupMax = 1.25f;
// A tip lays what it carries along its own track: weighted by its bump to this power, so the
// carried colour stays in a narrow line instead of spreading over its neighbours' tracks.
constant float CarryTrack = 3.0f;

static float tipPickup(BrushTip tip)
{
    int2 key = int2(int(tip.offset.x * 4096.0f), int(tip.offset.y * 4096.0f));
    float h = 0.5f + 0.5f * latticeHash(key, 0x3360u);
    return TipPickupMax * h * h;
}

static float pickupGate(float wetness)
{
    return saturate((wetness - PickupWet) / (1.0f - PickupWet));
}

// The tip's centre and radius in surface cells.
static float2 tipCentre(BrushTip tip, constant BrushStamp &stamp)
{
    float2 along = float2(stamp.axis.y, -stamp.axis.x);
    float2 c = float2(tip.offset.x * stamp.acrossScale, tip.offset.y) * stamp.radius;
    return stamp.position + stamp.axis * c.x + along * c.y;
}

// Before each stamp, one simdgroup per tip: the carry lets out last stamp's release, empties on a
// stroke's first stamp, then takes up what this stamp will lift from the canvas under the tip
// (sampled over its footprint, as paintStamp lifts it).
kernel void paintPickup(texture2d<float, access::read> height [[texture(0)]],
                        constant PaintParams &params [[buffer(5)]],
                        texture2d<float, access::read> colour [[texture(1)]],
                        texture2d<uint, access::read> owner [[texture(3)]],
                        texture2d<float, access::read> under [[texture(4)]],
                        constant uint &stroke [[buffer(4)]],
                        device const BrushTip *tips [[buffer(0)]],
                        constant BrushStamp &stamp [[buffer(1)]],
                        device float4 *carry [[buffer(2)]],
                        device atomic_uint *account [[buffer(3)]],
                        uint gid [[thread_position_in_grid]],
                        uint lane [[thread_index_in_simdgroup]],
                        uint lanes [[threads_per_simdgroup]])
{
    // One simdgroup a tip: its lanes share the tip's cells.
    uint i = gid / lanes;
    if (i >= stamp.tipCount || i >= MaxCarryTips) {
        return;
    }
    float4 kc = carry[3 * i], rc = carry[3 * i + 1];
    if (stamp.fresh > 0.0f) {
        if (lane == 0) {
            accountAdd(account, 3, rc.w * (1.0f - CarryRelease));
        }
        kc = 0.0f;
        rc = 0.0f;
    } else {
        kc *= 1.0f - CarryRelease;
        rc *= 1.0f - CarryRelease;
    }
    BrushTip tip = tips[stamp.tipOffset + i];
    float footprint = 0.0f;
    if (tip.flow > 0.0f) {
        float r = max(tip.radius * stamp.radius, 1.0f);
        float2 centre = tipCentre(tip, stamp);
        float2 along = float2(stamp.axis.y, -stamp.axis.x);
        float2 mineLocal = float2(tip.offset.x * stamp.acrossScale, tip.offset.y) * stamp.radius;
        int2 size = int2(height.get_width(), height.get_height());
        // Over the cells whose centres lie in the tip's disc, as paintStamp sees them: what the
        // stamp will lift for this tip, and the tip's own footprint (its bumps' sum), over which
        // it lays its release.
        int2 lo = max(int2(floor(centre - r)), int2(0)), hi = min(int2(ceil(centre + r)), size - 1);
        float3 k = 0.0f, residual = 0.0f;
        float s = 0.0f, amount = 0.0f;
        int columns = hi.x - lo.x + 1, count = columns * (hi.y - lo.y + 1);
        for (int n = int(lane); n < count; n += int(lanes)) {
            {
                uint2 texel = uint2(lo.x + n % columns, lo.y + n / columns);
                float2 d = float2(texel) + 0.5f - stamp.position;
                if (length(d) > stamp.extent) {
                    continue;
                }
                float2 local = float2(dot(d, stamp.axis), dot(d, along));
                float distanceToMine = distance(local, mineLocal);
                if (distanceToMine >= r) {
                    continue;
                }
                float mine = 0.5f * (1.0f + cos(M_PI_F * distanceToMine / r));
                footprint += pow(mine, CarryTrack);
                float4 paint = colour.read(texel);
                // A stroke does not pick up the paint it laid itself: only what earlier strokes left.
                float2 earlier = owner.read(texel).r == stroke ? under.read(texel).rg : float2(height.read(texel).r, paint.a);
                if (earlier.x <= 0.0f || pickupGate(earlier.y) <= 0.0f) {
                    continue;
                }
                float touch = 0.0f;
                for (uint j = 0; j < stamp.tipCount; j++) {
                    BrushTip other = tips[stamp.tipOffset + j];
                    if (other.flow <= 0.0f) {
                        continue;
                    }
                    float2 c = float2(other.offset.x * stamp.acrossScale, other.offset.y) * stamp.radius;
                    float rr = max(other.radius * stamp.radius, 1.0f);
                    float dist = distance(local, c);
                    if (dist < rr) {
                        touch += 0.5f * (1.0f + cos(M_PI_F * dist / rr));
                    }
                }
                float taken = earlier.x * params.catching.z * pickupGate(earlier.y) * mine * tipPickup(tip) / max(touch, 1.0f);
                Pigment pg = pigmentOf(paint.rgb);
                k += pg.k * taken;
                s += pg.s * taken;
                residual += pg.residual * taken;
                amount += taken;
            }
        }
        k = simd_sum(k);
        s = simd_sum(s);
        residual = simd_sum(residual);
        amount = simd_sum(amount);
        footprint = simd_sum(footprint);
        kc += float4(k, s);
        rc += float4(residual, amount);
        if (lane == 0) {
            accountAdd(account, 2, amount);
        }
    }
    if (lane == 0) {
        carry[3 * i + 2] = float4(footprint, CarryRelease, 0.0f, 0.0f);
        carry[3 * i] = kc;
        carry[3 * i + 1] = rc;
    }
}

// One brush stamp on canvas: each bristle tip lays paint with its own load, thickest at its centre;
// tips at the borders of the bristle clumps carry less, so a stroke leaves parallel ridges along
// its direction. A dry brush (stamp.dryThreshold >= 0) catches only the weave's peaks. The new
// paint is opaque: the colour becomes the new paint's in the share it makes of the top skin.
kernel void paintStamp(texture2d<float, access::read_write> height [[texture(0)]],
                       texture2d<float, access::read_write> colour [[texture(1)]],
                       texture2d<float, access::read> weave [[texture(2)]],
                       device const BrushTip *tips [[buffer(0)]],
                       constant BrushStamp &stamp [[buffer(1)]],
                       constant uint2 &origin [[buffer(2)]],
                       constant PaintParams &params [[buffer(3)]],
                       device const float4 *carry [[buffer(4)]],
                       device atomic_uint *account [[buffer(5)]],
                       texture2d<uint, access::read_write> owner [[texture(3)]],
                       texture2d<float, access::read_write> under [[texture(4)]],
                       constant uint &strokeSerial [[buffer(6)]],
                       uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= height.get_width() || texel.y >= height.get_height() || stamp.slot < 0) {
        return;
    }
    float2 d = float2(texel) + 0.5f - stamp.position;
    if (length(d) > stamp.extent) {
        return;
    }
    float2 along = float2(stamp.axis.y, -stamp.axis.x);
    float2 local = float2(dot(d, stamp.axis), dot(d, along));
    float clumps = max(stamp.ridges - 1.0f, 0.0f);
    // Where this cell lies on the canvas, across and along the brush, in canvas px: the same for
    // every stamp of a straight stroke, so what varies with it varies along the stroke.
    float2 px = (float2(texel) + 0.5f) / params.weave.z;
    float2 stroke = float2(dot(px, stamp.axis), dot(px, along));
    float touch = 0.0f, load = 0.0f;
    // Step 3.35: what the tips carry and let out here (K, S, residual and amount, px × cells per
    // cell), and how much each lifts here relative to its touch (pickup, summed over tips).
    float3 carriedK = 0.0f, carriedResidual = 0.0f;
    float carriedS = 0.0f, carried = 0.0f, lifting = 0.0f;
    for (uint i = 0; i < stamp.tipCount; i++) {
        BrushTip tip = tips[stamp.tipOffset + i];
        if (tip.flow <= 0.0f) {
            continue;
        }
        float2 centre = float2(tip.offset.x * stamp.acrossScale, tip.offset.y) * stamp.radius;
        float r = max(tip.radius * stamp.radius, 1.0f);
        float distanceToTip = distance(local, centre);
        if (distanceToTip < r) {
            float bump = 0.5f * (1.0f + cos(M_PI_F * distanceToTip / r));
            lifting += bump * tipPickup(tip);
            if (i < MaxCarryTips) {
                float4 kc = carry[3 * i], rc = carry[3 * i + 1];
                float share = CarryRelease * pow(bump, CarryTrack) / max(carry[3 * i + 2].x, 1e-6f);
                carriedK += kc.rgb * share;
                carriedS += kc.w * share;
                carriedResidual += rc.rgb * share;
                carried += rc.w * share;
            }
            // Highest in the middle of each clump of bristles, low between clumps. Each clump's ridge
            // wanders sideways along the stroke, rises and falls, and now and then fades out
            // (step 3.30): smooth fixed noise along the stroke, its own for each clump.
            float phase = (clamp(tip.offset.x, -1.0f, 1.0f) + 1.0f) * 0.5f * clumps + 0.5f;
            float ridge = 1.0f;
            if (clumps > 0.0f) {
                float wander = unitNoise(float2(stroke.y / RidgeWanderLength, phase * 0.9f), 0x3300u);
                float shifted = phase + params.ridges.x * (2.0f * wander - 1.0f);
                float rise = 0.5f + unitNoise(float2(stroke.y / RidgeRiseLength, phase * 0.9f + 5.3f), 0x3301u);
                float present = smoothstep(0.15f, 0.35f, unitNoise(float2(stroke.y / RidgeFadeLength, phase * 0.7f + 11.0f), 0x3302u));
                // A ridge that fades flattens into even paint; its height varies about its mean, so
                // the paint laid stays the same on average.
                // Thin paint cannot hold a ridge: the ridges soften as the brush empties.
                float hold = smoothstep(RidgeThinLoad, RidgeFullLoad, stamp.load);
                float crest = mix(0.5f, 0.5f - 0.5f * cos(2.0f * M_PI_F * shifted), mix(1.0f, present, params.ridges.y) * hold);
                ridge = (0.25f + 0.75f * crest) * mix(1.0f, rise, params.ridges.y);
            }
            touch += bump;
            load += bump * tip.flow * ridge;
        }
    }
    if (touch <= 0.0f) {
        return;
    }
    float cover = min(touch, 1.0f);
    float weaveHeight = weave.read(texel).r;
    // Thin paint drags (step 3.31): as the brush empties, the bristles catch only the high points
    // of the weave and of streaks drawn out along the stroke (noise long along it, fine across it,
    // in the stroke's own frame), and the emptier tips sooner. The threshold rises smoothly with
    // the load, so the paint thins out gradually instead of breaking up at once.
    // The catch is soft (step 3.32): a weave top takes a share of paint that rises smoothly with
    // its height above the threshold, never all or nothing, and the thin paint settles at the
    // thickness that covers that share, so its colour and relief show partly too.
    float threshold = dragThreshold(stamp.load);
    float ceiling = INFINITY;
    if (threshold > -DragClear) {
        float streak = 0.6f * unitNoise(stroke / float2(DragFineAcross, DragFineAlong), 0x3310u)
            + 0.4f * unitNoise(stroke / float2(DragCoarseAcross, DragCoarseAlong), 0x3311u);
        // The sum spreads about half as wide as the weave: stretched to match it.
        streak = 0.5f + 2.2f * (streak - 0.5f);
        float catchHeight = mix(weaveHeight, streak, params.ridges.z) + DragTipLoad * (load / touch - 1.0f);
        // Where the weave changes faster than the ramp can resolve in about two canvas px, the ramp
        // widens with it, so the catch never aliases into single-cell dots.
        uint2 last = uint2(weave.get_width() - 1, weave.get_height() - 1);
        float gx = weave.read(uint2(min(texel.x + 1, last.x), texel.y)).r - weave.read(uint2(texel.x > 0 ? texel.x - 1 : 0, texel.y)).r;
        float gy = weave.read(uint2(texel.x, min(texel.y + 1, last.y))).r - weave.read(uint2(texel.x, texel.y > 0 ? texel.y - 1 : 0)).r;
        float slope = 0.5f * length(float2(gx, gy)) * params.weave.z * (1.0f - params.ridges.z);   // per canvas px
        float softness = max(params.catching.y, 0.5f * params.catching.x * slope);
        float caught = smoothstep(threshold - softness, threshold + softness, catchHeight);
        cover *= caught;
        float thin = smoothstep(CatchThinFrom, CatchThinTo, threshold);
        ceiling = -params.ridges.w * log(1.0f - 0.98f * caught) / max(thin * thin, 1e-6f);
    }
    // Ragged edges (step 3.29): the paint's boundary wobbles in from the brush's edge, by fixed
    // noise on the canvas (the same for every stamp, so the edge is one wobbly line), the bristles'
    // own loads and the weave.
    if (params.paint.w > 0.0f) {
        float reach = max(stamp.extent - 2.0f, 1.0f);
        float rim = 1.0f - fabs(local.x) / reach;
        float2 px = (float2(texel) + 0.5f) / params.weave.z;
        float n = 0.6f * valueNoise(px / 22.0f, 0x3290u) + 0.4f * valueNoise(px / 7.0f, 0x3291u);
        float tipLoad = load / touch;
        float edge = params.paint.w * saturate(n + 0.35f * (1.0f - tipLoad) + 0.3f * (0.5f - weaveHeight));
        cover *= smoothstep(edge - 0.02f, edge + 0.02f, rim);
    }
    float added = cover * (load / touch) * stamp.water * dryRichness(stamp.load) * stamp.body * params.paint.x;
    float h = height.read(texel).r;
    float4 old = colour.read(texel);
    // Wet paint under the brush, laid by an earlier stroke, is lifted into the tips (step 3.35):
    // paintPickup took the same.
    // Only the paint earlier strokes left (its thickness and wetness, in `under` once this stroke
    // has laid paint here) is lifted.
    bool mine = owner.read(texel).r == strokeSerial;
    float2 earlier = mine ? under.read(texel).rg : float2(h, old.a);
    float lifted = earlier.x * params.catching.z * pickupGate(earlier.y) * lifting / max(touch, 1.0f);
    earlier.x -= lifted;
    h -= lifted;
    added = max(min(added, max(ceiling - h, 0.0f)), 0.0f);
    // The tips are coated with what they carry: it goes down first, in place of their own paint.
    added *= max(1.0f - carried / max(added, 1e-6f), 0.0f);
    float total = added + carried;
    if (total > 0.0f) {
        // The brush's own paint (the mark's colour, step C2) and what its tips carried, mixed as
        // pigments.
        Pigment own = pigmentOf(stamp.colour.rgb);
        float3 paint = pigmentColour(own.k * added + carriedK, own.s * added + carriedS,
                                     own.residual * added + carriedResidual, total);
        float share = total / (total + min(h, params.paint.y));
        // Laid into wet paint it mixes in as pigment; over dry paint or bare canvas it covers.
        float3 laid = mix(mix(old.rgb, paint, share), pigmentMix(old.rgb, paint, share), smoothstep(0.0f, PickupWet, old.a));
        colour.write(float4(laid, mix(old.a, params.catching.w, share)), texel);
        owner.write(uint4(strokeSerial), texel);
        under.write(float4(earlier, 0.0f, 0.0f), texel);
    } else if (lifted > 0.0f && mine) {
        under.write(float4(earlier, 0.0f, 0.0f), texel);
    }
    if (total > 0.0f || lifted > 0.0f) {
        height.write(float4(h + total), texel);
    }
    float liftedSum = simd_sum(lifted), carriedSum = simd_sum(carried);
    if (simd_is_first()) {
        if (liftedSum > 0.0f) {
            accountAdd(account, 0, liftedSum);
        }
        if (carriedSum > 0.0f) {
            accountAdd(account, 1, carriedSum);
        }
    }
}

// MARK: Palette knife (step 3.37, made organic in 3.38)

// The blade is rigid: stamp.radius cells to each side of the stroke, KnifeThickness canvas px to
// either side along it. Its two side edges wander a little along the stroke (KnifeWander px, fixed
// on the canvas so every stamp agrees), as paint never leaves a ruled edge.
// Loaded (stamp.water > 0, the plane's height in canvas px), it lays a plane at that height shaped
// by the blade's own profile across it (a slight unevenness and a few nicks, fixed for the stroke
// by its seed in stamp.ridges), so fine drag lines run along the motion. Beyond each end a soft lip
// KnifeLipWidth px wide rises to about KnifeLipRise above the plane and falls to the canvas. As the
// knife's load runs thin (stamp.load), the plane catches only the weave's high points, by the soft
// catch of step 3.32. It lifts wet paint standing above the plane.
// Clean (stamp.water 0), it scrapes wet paint under it, KnifeScrape of the excess per stamp, down to
// a film that stays in the weave's valleys (up to KnifeResidue px where the weave is lowest, none on
// its peaks), and pushes what it took up into soft ridges KnifePushWidth px wide along both sides of
// its track (KnifeSideRelease of its carry per stamp); what is left on the blade is laid as a heap
// KnifeHeap px ahead of where it lifts (stamp.knife 2). Dried paint is never moved. The blade is the
// single tip of the shared carry (tip 0), with its release per stamp in carry[2].y. Must match
// KnifeModel in Brush.swift.
constant float KnifeThickness = 1.5f;
constant float KnifeLipWidth = 3.0f;
constant float KnifeLipRise = 1.5f;
constant float KnifePushWidth = 8.0f;
constant float KnifeWander = 1.5f;
constant float KnifeWanderLength = 14.0f;
constant float KnifeWanderFine = 5.0f;
constant float KnifeResidue = 0.45f;
constant float KnifeValleyFrom = 0.25f;
constant float KnifeValleyTo = 0.55f;
constant float KnifeScrape = 0.9f;
constant float KnifeSideRelease = 0.25f;
constant float KnifeCarryRelease = 0.1f;
constant float KnifeHeap = 8.0f;
constant float KnifeUneven = 0.05f;
constant float KnifeGrit = 0.03f;
constant float KnifeNick = 0.1f;

struct KnifeCell {
    float blade;    // 1 under the blade
    float edge;     // 0...1 across the zone beyond the blade's end (the lip, or the pushed ridge); -1 outside it
    float heap;     // the heap's weight where the knife lifts
    float across;   // across the blade, -1...1 (its own frame: the profile moves with it)
};

// How far each end of the blade is moved out at this place on the canvas, in cells (x: the end at
// negative across, y: the other): smooth noise along the stroke, two scales, fixed on the canvas.
static float2 knifeWander(uint2 texel, constant BrushStamp &stamp, float cellsPerPixel)
{
    float2 along = float2(stamp.axis.y, -stamp.axis.x);
    float a = dot((float2(texel) + 0.5f) / cellsPerPixel, along);
    float key = stamp.ridges * 0.37f;
    float2 n;
    n.x = 0.65f * valueNoise(float2(a / KnifeWanderLength, key), 0x3380u) + 0.35f * valueNoise(float2(a / KnifeWanderFine, key), 0x3381u);
    n.y = 0.65f * valueNoise(float2(a / KnifeWanderLength, key + 7.3f), 0x3382u) + 0.35f * valueNoise(float2(a / KnifeWanderFine, key + 7.3f), 0x3383u);
    return KnifeWander * clamp(1.8f * n, -1.0f, 1.0f) * cellsPerPixel;
}

static KnifeCell knifeCell(uint2 texel, constant BrushStamp &stamp, float cellsPerPixel)
{
    float2 d = float2(texel) + 0.5f - stamp.position;
    float2 along = float2(stamp.axis.y, -stamp.axis.x);
    float2 local = float2(dot(d, stamp.axis), dot(d, along));
    float2 wander = knifeWander(texel, stamp, cellsPerPixel);
    float halfWidth = stamp.radius + (local.x < 0.0f ? wander.x : wander.y);
    float thickness = KnifeThickness * cellsPerPixel, heap = KnifeHeap * cellsPerPixel;
    float zone = (stamp.water > 0.0f ? KnifeLipWidth : KnifePushWidth) * cellsPerPixel;
    float across = fabs(local.x);
    KnifeCell cell = {0.0f, -1.0f, 0.0f, clamp(local.x / stamp.radius, -1.0f, 1.0f)};
    if (fabs(local.y) <= thickness) {
        if (across <= halfWidth) {
            cell.blade = 1.0f;
        } else if (across < halfWidth + zone) {
            cell.edge = (across - halfWidth) / zone;
        }
    }
    if (across <= halfWidth && local.y >= -thickness && local.y <= heap) {
        float centre = 0.5f * (heap - thickness), reach = 0.5f * (heap + thickness);
        cell.heap = 0.5f * (1.0f + cos(M_PI_F * (local.y - centre) / reach));
    }
    return cell;
}

// The blade's profile across it (1 on average): a slight unevenness, fine grit lines and three
// nicks that let a little more paint through, fixed for the stroke by its seed.
static float bladeProfile(float u, float seed)
{
    float profile = 1.0f + KnifeUneven * valueNoise(float2(u * 3.0f, seed * 1.7f), 0x3384u)
        + KnifeGrit * valueNoise(float2(u * 22.0f, seed * 1.7f + 5.0f), 0x3385u);
    for (int k = 0; k < 3; k++) {
        float at = 0.85f * latticeHash(int2(int(seed), k), 0x3386u);
        float x = (u - at) / 0.04f;
        profile += KnifeNick * exp(-x * x);
    }
    return profile;
}

// The scrape's floor: the film the clean blade leaves, deepest in the weave's valleys.
static float knifeFloor(float weaveHeight)
{
    return KnifeResidue * (1.0f - smoothstep(KnifeValleyFrom, KnifeValleyTo, weaveHeight));
}

// What the blade lifts from a cell of total height h whose earlier strokes' paint is `earlier`.
static float knifeLift(float h, float2 earlier, float weaveHeight, constant BrushStamp &stamp)
{
    // stain 1 on a knife stamp: pickup off (step 4.3), the blade glides over the wet paint.
    if (stamp.knife > 1.5f || stamp.stain > 0.5f || earlier.x <= 0.0f) {
        return 0.0f;
    }
    float gate = pickupGate(earlier.y);
    if (stamp.water > 0.0f) {
        return min(max(h - stamp.water, 0.0f), earlier.x) * gate;
    }
    return min(max(h - knifeFloor(weaveHeight), 0.0f), earlier.x) * KnifeScrape * gate;
}

// Where the blade lays what it carries this stamp, and the share of its carry it lays.
static float knifeDeposit(KnifeCell cell, constant BrushStamp &stamp)
{
    if (stamp.knife > 1.5f) {
        return cell.heap;
    }
    if (stamp.water > 0.0f) {
        return cell.blade;
    }
    float s = cell.edge >= 0.0f ? sin(M_PI_F * cell.edge) : 0.0f;
    return s * s;
}

static float knifeRelease(constant BrushStamp &stamp)
{
    return stamp.knife > 1.5f ? 1.0f : (stamp.water > 0.0f ? KnifeCarryRelease : KnifeSideRelease);
}

// The height a loaded blade lays here (0 where it lays none).
static float knifeTarget(KnifeCell cell, uint2 texel, float weaveHeight, texture2d<float, access::read> weave,
                         constant BrushStamp &stamp, constant PaintParams &params)
{
    if (stamp.water <= 0.0f || stamp.knife > 1.5f || (cell.blade <= 0.0f && cell.edge < 0.0f)) {
        return 0.0f;
    }
    float level = stamp.water * bladeProfile(cell.across, stamp.ridges);
    // The lip: from the plane up to about KnifeLipRise over it, then smoothly down to the canvas.
    float target = cell.blade > 0.0f ? level
        : level * (1.0f - smoothstep(0.0f, 1.0f, cell.edge) + KnifeLipRise * pow(sin(M_PI_F * cell.edge), 2.0f));
    // The load runs thin: the plane catches only the weave's high points (the soft catch of 3.32).
    float threshold = dragThreshold(stamp.load);
    if (threshold > -DragClear) {
        float2 px = (float2(texel) + 0.5f) / params.weave.z;
        float2 along = float2(stamp.axis.y, -stamp.axis.x);
        float2 frame = float2(dot(px, stamp.axis), dot(px, along));
        float streak = 0.6f * unitNoise(frame / float2(DragFineAcross, DragFineAlong), 0x3310u)
            + 0.4f * unitNoise(frame / float2(DragCoarseAcross, DragCoarseAlong), 0x3311u);
        streak = 0.5f + 2.2f * (streak - 0.5f);
        float catchHeight = mix(weaveHeight, streak, params.ridges.z);
        uint2 last = uint2(weave.get_width() - 1, weave.get_height() - 1);
        float gx = weave.read(uint2(min(texel.x + 1, last.x), texel.y)).r - weave.read(uint2(texel.x > 0 ? texel.x - 1 : 0, texel.y)).r;
        float gy = weave.read(uint2(texel.x, min(texel.y + 1, last.y))).r - weave.read(uint2(texel.x, texel.y > 0 ? texel.y - 1 : 0)).r;
        float slope = 0.5f * length(float2(gx, gy)) * params.weave.z * (1.0f - params.ridges.z);
        float softness = max(params.catching.y, 0.5f * params.catching.x * slope);
        float caught = smoothstep(threshold - softness, threshold + softness, catchHeight);
        float thin = smoothstep(CatchThinFrom, CatchThinTo, threshold);
        float ceiling = -params.ridges.w * log(1.0f - 0.98f * caught) / max(thin * thin, 1e-6f);
        target = min(target * caught, ceiling);
    }
    return target;
}

// Before each knife stamp, one simdgroup: the blade's carry lets out last stamp's release (or
// empties on a stroke's first stamp), then takes up what this stamp will lift, as paintKnifeStamp
// lifts it, and sums the footprint it lays its release over.
kernel void paintKnifePickup(texture2d<float, access::read> height [[texture(0)]],
                             texture2d<float, access::read> colour [[texture(1)]],
                             texture2d<float, access::read> weave [[texture(2)]],
                             texture2d<uint, access::read> owner [[texture(3)]],
                             texture2d<float, access::read> under [[texture(4)]],
                             constant BrushStamp &stamp [[buffer(1)]],
                             device float4 *carry [[buffer(2)]],
                             device atomic_uint *account [[buffer(3)]],
                             constant uint &stroke [[buffer(4)]],
                             constant PaintParams &params [[buffer(5)]],
                             uint lane [[thread_index_in_simdgroup]],
                             uint lanes [[threads_per_simdgroup]])
{
    float4 kc = carry[0], rc = carry[1];
    float previous = carry[2].y;
    if (stamp.fresh > 0.0f) {
        if (lane == 0) {
            accountAdd(account, 3, rc.w * (1.0f - previous));
        }
        kc = 0.0f;
        rc = 0.0f;
    } else {
        kc *= 1.0f - previous;
        rc *= 1.0f - previous;
    }
    int2 size = int2(height.get_width(), height.get_height());
    float e = stamp.extent;
    int2 lo = max(int2(floor(stamp.position - e)), int2(0)), hi = min(int2(ceil(stamp.position + e)), size - 1);
    int columns = hi.x - lo.x + 1, count = columns * (hi.y - lo.y + 1);
    float3 k = 0.0f, residual = 0.0f;
    float s = 0.0f, amount = 0.0f, footprint = 0.0f;
    for (int n = int(lane); n < count; n += int(lanes)) {
        uint2 texel = uint2(lo.x + n % columns, lo.y + n / columns);
        KnifeCell cell = knifeCell(texel, stamp, params.weave.z);
        footprint += knifeDeposit(cell, stamp);
        if (cell.blade <= 0.0f) {
            continue;
        }
        float h = height.read(texel).r;
        float4 paint = colour.read(texel);
        float2 earlier = owner.read(texel).r == stroke ? under.read(texel).rg : float2(h, paint.a);
        float taken = knifeLift(h, earlier, weave.read(texel).r, stamp);
        if (taken <= 0.0f) {
            continue;
        }
        Pigment pg = pigmentOf(paint.rgb);
        k += pg.k * taken;
        s += pg.s * taken;
        residual += pg.residual * taken;
        amount += taken;
    }
    k = simd_sum(k);
    s = simd_sum(s);
    residual = simd_sum(residual);
    amount = simd_sum(amount);
    footprint = simd_sum(footprint);
    if (lane == 0) {
        accountAdd(account, 2, amount);
        carry[0] = kc + float4(k, s);
        carry[1] = rc + float4(residual, amount);
        carry[2] = float4(footprint, knifeRelease(stamp), 0.0f, 0.0f);
    }
}

// One stamp of the palette knife on canvas (see the constants above).
kernel void paintKnifeStamp(texture2d<float, access::read_write> height [[texture(0)]],
                            texture2d<float, access::read_write> colour [[texture(1)]],
                            texture2d<float, access::read> weave [[texture(2)]],
                            constant BrushStamp &stamp [[buffer(1)]],
                            constant uint2 &origin [[buffer(2)]],
                            constant PaintParams &params [[buffer(3)]],
                            device const float4 *carry [[buffer(4)]],
                            device atomic_uint *account [[buffer(5)]],
                            constant uint &strokeSerial [[buffer(6)]],
                            texture2d<uint, access::read_write> owner [[texture(3)]],
                            texture2d<float, access::read_write> under [[texture(4)]],
                            uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    float lifted = 0.0f, carried = 0.0f;
    if (texel.x < height.get_width() && texel.y < height.get_height()) {
        KnifeCell cell = knifeCell(texel, stamp, params.weave.z);
        float deposit = knifeDeposit(cell, stamp);
        float weaveHeight = weave.read(texel).r;
        float target = knifeTarget(cell, texel, weaveHeight, weave, stamp, params);
        if (cell.blade > 0.0f || deposit > 0.0f || target > 0.0f) {
            float h = height.read(texel).r;
            float4 old = colour.read(texel);
            bool mine = owner.read(texel).r == strokeSerial;
            float2 earlier = mine ? under.read(texel).rg : float2(h, old.a);
            if (cell.blade > 0.0f) {
                lifted = knifeLift(h, earlier, weaveHeight, stamp);
                earlier.x -= lifted;
                h -= lifted;
            }
            float4 kc = carry[0], rc = carry[1];
            float share = knifeRelease(stamp) * deposit / max(carry[2].x, 1e-6f);
            carried = rc.w * share;
            float added = max(target - h, 0.0f);
            added *= max(1.0f - carried / max(added, 1e-6f), 0.0f);
            float total = added + carried;
            if (total > 0.0f) {
                // Step FX1: the stroke's colour (set at encode: the picked colour, a hand's own, or
                // the slot's ink), as the brushes lay it.
                Pigment own = pigmentOf(stamp.colour.rgb);
                float3 paint = pigmentColour(own.k * added + kc.rgb * share, own.s * added + kc.w * share,
                                             own.residual * added + rc.rgb * share, total);
                float cover = total / (total + min(h, params.paint.y));
                float3 laid = mix(mix(old.rgb, paint, cover), pigmentMix(old.rgb, paint, cover), smoothstep(0.0f, PickupWet, old.a));
                colour.write(float4(laid, mix(old.a, 1.0f, cover)), texel);
                owner.write(uint4(strokeSerial), texel);
                under.write(float4(earlier, 0.0f, 0.0f), texel);
            } else if (lifted > 0.0f && mine) {
                under.write(float4(earlier, 0.0f, 0.0f), texel);
            }
            if (total > 0.0f || lifted > 0.0f) {
                height.write(float4(h + total), texel);
            }
        }
    }
    float liftedSum = simd_sum(lifted), carriedSum = simd_sum(carried);
    if (simd_is_first()) {
        if (liftedSum > 0.0f) {
            accountAdd(account, 0, liftedSum);
        }
        if (carriedSum > 0.0f) {
            accountAdd(account, 1, carriedSum);
        }
    }
}

// Paint dries slowly: its wetness falls by params.paint.z (step 3.28 tracks it only).
kernel void paintDry(texture2d<float, access::read_write> colour [[texture(0)]],
                     constant PaintParams &params [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= colour.get_width() || gid.y >= colour.get_height()) {
        return;
    }
    float4 c = colour.read(gid);
    if (c.a > 0.0f) {
        c.a = c.a * params.paint.z < 1e-3f ? 0.0f : c.a * params.paint.z;
        colour.write(c, gid);
    }
}

// MARK: - Graphite (step 3.48)

// The graphite pencil's stamps (PencilModel, slot 5) and the finger's smudge stamps (SmudgeModel,
// slot 6), sent to these kernels by SurfaceSimulation. Graphite is a channel of its own (r: density
// 0...1, full at 1), never in the water or the pigment: water does not move it, washes over it
// leave it in place.

// Smooth value noise on a unit lattice (quintic fade), 0...1, from a fixed hash.
static float graphiteHash(int2 cell, uint channel)
{
    uint h = uint(cell.x) * 0x8da6b343u ^ uint(cell.y) * 0xd8163841u ^ channel * 0xcb1ab31fu;
    h ^= h >> 13;
    h *= 0x5bd1e995u;
    h ^= h >> 15;
    return float(h & 0xffffffu) / 16777215.0f;
}

static float graphiteNoise(float2 p, uint channel)
{
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    int2 c = int2(i);
    float a = graphiteHash(c, channel), b = graphiteHash(c + int2(1, 0), channel);
    float d = graphiteHash(c + int2(0, 1), channel), e = graphiteHash(c + int2(1, 1), channel);
    return mix(mix(a, b, u.x), mix(d, e, u.x), u.y);
}

// The pencil's tooth and texture (step 3.49), at canvas resolution. The paper's fine grain: two
// octaves of smooth noise, 1.6 and 4 px across, fixed to the paper.
constant float GraphiteGrainSize = 1.6f;
constant float GraphiteGrainAmount = 0.22f;
// The tip's streaks: noise stretched along the stroke (`GraphiteStreakLength` px along,
// `GraphiteStreakWidth` across), each stroke its own.
constant float GraphiteStreakLength = 7.0f;
constant float GraphiteStreakWidth = 0.9f;
constant float GraphiteStreakAmount = 0.18f;
// A pass's ceiling: what one pass can build up to, from `GraphiteCeiling.x` to `.y` with the grain
// and the streaks, so dense graphite stays textured.
constant float2 GraphiteCeiling = float2(0.8f, 1.0f);
// The hand's pressure wavers slowly along each stroke: the rate times 1 ± this, over this many px.
constant float GraphiteWaver = 0.18f;
constant float GraphiteWaverLength = 45.0f;
// The tip's profile: a cone times this, clamped at 1 (flat over its middle quarter, soft beyond;
// step 3.50). Must match PencilModel.tipFlat.
constant float GraphiteTipFlat = 1.3f;
// Toward the tip's rim it presses more lightly: the height it catches rises by up to this, so the
// grain thins the line's edges.
constant float GraphiteEdgeLift = 0.2f;

// One pass of the pencil's tip (PencilModel, canvas px): a cone of `radius` px across the band of
// the path from `bleedBand` px back along `axis` to `position` (a round touch where that is 0).
// Every pixel the stroke crosses lies in exactly one band, so the stroke is one continuous pass.
// Where the tooth (the paper's height upsampled smoothly, its fine grain and the tip's streaks) is
// higher than `dryThreshold` (it falls with pressure; below 0 the valleys fill) the tip lays the
// share `concentration` of the room left below the pass's ceiling.
kernel void surfaceGraphite(texture2d<float, access::read_write> graphite [[texture(0)]],
                            texture2d<float, access::sample> paper [[texture(1)]],
                            constant BrushStamp &stamp [[buffer(0)]],
                            constant uint2 &origin [[buffer(1)]],
                            constant uint &step [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    uint2 texel = gid + origin;
    uint width = graphite.get_width(), height = graphite.get_height();
    if (texel.x >= width || texel.y >= height) {
        return;
    }
    float2 p = float2(texel) + 0.5f;
    float2 v = p - stamp.position;
    float2 across = float2(-stamp.axis.y, stamp.axis.x);
    float along = dot(v, stamp.axis);
    float distanceToPath;
    if (stamp.bleedBand > 0.0f) {
        // This stamp's piece of the path: from `bleedBand` back to here, the start included.
        if (along < -stamp.bleedBand || along >= 0.0f) {
            return;
        }
        distanceToPath = fabs(dot(v, across));
    } else {
        distanceToPath = length(v);
    }
    // The worn tip: a cone with a flat top, so a line's middle pixels take a full pass wherever
    // the path falls between them, and a soft rim (step 3.50).
    float cone = saturate(GraphiteTipFlat * (1.0f - distanceToPath / max(stamp.radius, 0.5f)));
    float rim = 1.0f - cone;
    if (cone <= 0.0f) {
        return;
    }
    float seed = stamp.acrossScale;
    float grain = 0.65f * graphiteNoise(p / GraphiteGrainSize, 1) + 0.35f * graphiteNoise(p / (2.5f * GraphiteGrainSize), 2);
    float2 streakAt = float2(dot(p, stamp.axis) / GraphiteStreakLength, dot(p, across) / GraphiteStreakWidth) + seed;
    float streak = graphiteNoise(streakAt, 3);
    float tooth = paper.sample(linearClamp, p / float2(width, height)).r
        + GraphiteGrainAmount * (grain - 0.5f) + GraphiteStreakAmount * (streak - 0.5f);
    float catchHeight = stamp.dryThreshold + GraphiteEdgeLift * rim;
    float touch = smoothstep(catchHeight - 0.05f, catchHeight + 0.25f, tooth);
    float ceiling = mix(GraphiteCeiling.x, GraphiteCeiling.y, saturate(0.55f * streak + 0.45f * grain));
    float waver = 1.0f + GraphiteWaver * (2.0f * graphiteNoise(float2((stamp.load + dot(v, stamp.axis)) / GraphiteWaverLength, seed), 4) - 1.0f);
    float g = graphite.read(texel).r;
    float added = saturate(stamp.concentration * waver) * cone * touch * max(ceiling - g, 0.0f);
    if (added > 0.0f) {
        graphite.write(float4(ditheredHalf(g + added, hashUnit(texel, step, 40)), 0.0f, 0.0f, 0.0f), texel);
    }
}

// The fingertip's share picked up at `d` canvas px from its middle (step 3.49: graphite at canvas resolution): `carry` there, falling softly to 0
// at its rim.
static float smudgeCarry(float2 cell, constant BrushStamp &stamp)
{
    float d = distance(cell, stamp.position);
    return d < stamp.radius ? stamp.concentration * 0.5f * (1.0f + cos(M_PI_F * d / stamp.radius)) : 0.0f;
}

// Graphite picked up by the finger at an integer cell (0 off the grid).
static float smudgePicked(texture2d<float, access::read> graphite, int2 cell, constant BrushStamp &stamp)
{
    int2 size = int2(graphite.get_width(), graphite.get_height());
    if (any(cell < 0) || any(cell >= size)) {
        return 0.0f;
    }
    return smudgeCarry(float2(cell) + 0.5f, stamp) * graphite.read(uint2(cell)).r;
}

// One smudge stamp: the finger picks up its share p = carry × graphite under it, softens it (a
// 3×3 binomial spread) and lays it down moved by `axis` canvas px, the drag of one stamp. Every
// cell keeps the rest: out = g − p + (spread p)(x − move), read bilinearly. Spread and move both
// keep the total, so the graphite is conserved. Written to `scratch` over the stamp's square, then
// copied back (surfaceSmudgeCopy).
kernel void surfaceSmudge(texture2d<float, access::read> graphite [[texture(0)]],
                          texture2d<float, access::write> scratch [[texture(1)]],
                          constant BrushStamp &stamp [[buffer(0)]],
                          constant uint2 &origin [[buffer(1)]],
                          constant uint &step [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= graphite.get_width() || texel.y >= graphite.get_height()) {
        return;
    }
    float g = graphite.read(texel).r;
    float left = g - smudgeCarry(float2(texel) + 0.5f, stamp) * g;
    // Where the picked-up graphite lands: the spread pickup read at the cell's centre less the move.
    float2 source = float2(texel) + 0.5f - stamp.axis - 0.5f;
    int2 base = int2(floor(source));
    float2 f = source - float2(base);
    // The picked-up graphite over the 4×4 cells around, then spread 1-2-1 over each of the four.
    float picked[4][4];
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            picked[j][i] = smudgePicked(graphite, base + int2(i - 1, j - 1), stamp);
        }
    }
    float spread[2][2];
    for (int j = 0; j < 2; j++) {
        for (int i = 0; i < 2; i++) {
            float sum = 0.0f;
            for (int b = 0; b < 3; b++) {
                for (int a = 0; a < 3; a++) {
                    float w = (a == 1 ? 2.0f : 1.0f) * (b == 1 ? 2.0f : 1.0f) / 16.0f;
                    sum += w * picked[j + b][i + a];
                }
            }
            spread[j][i] = sum;
        }
    }
    float laid = mix(mix(spread[0][0], spread[0][1], f.x), mix(spread[1][0], spread[1][1], f.x), f.y);
    scratch.write(float4(max(left + laid, 0.0f), 0.0f, 0.0f, 0.0f), texel);
}

// The pencil's tail (step 3.51): the shown graphite is the committed graphite plus the tails of
// the strokes still drawing. Over a square, the shown graphite is set back to the committed.
kernel void surfaceGraphiteRestore(texture2d<float, access::read> committed [[texture(0)]],
                                   texture2d<float, access::write> graphite [[texture(1)]],
                                   constant uint2 &origin [[buffer(1)]],
                                   uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= graphite.get_width() || texel.y >= graphite.get_height()) {
        return;
    }
    graphite.write(committed.read(texel), texel);
}

kernel void surfaceSmudgeCopy(texture2d<float, access::read> scratch [[texture(0)]],
                              texture2d<float, access::write> graphite [[texture(1)]],
                              constant uint2 &origin [[buffer(1)]],
                              constant uint &step [[buffer(2)]],
                              uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= graphite.get_width() || texel.y >= graphite.get_height()) {
        return;
    }
    graphite.write(float4(ditheredHalf(scratch.read(texel).r, hashUnit(texel, step, 41)), 0.0f, 0.0f, 0.0f), texel);
}

// MARK: - Blotting paper (steps 3.51 to 3.53)

// The blob's outline (step 3.53, crumpled tissue): an ellipse whose radius varies by up to
// BlotWobble around it (by about ±15 to 20% in practice), by angular harmonics 2 to 9 with seeded
// phases and falling amplitudes.
constant float BlotWobble = 0.25f;
// The blotter's fibres: where they touch less well it drinks the water a little slower
// (`BlotFibreDrink`) and the paper keeps more of the pigment (`BlotFibreKeep`): a faint fibre
// texture in the lift.
constant float BlotFibreDrink = 0.3f;
constant float BlotFibreKeep = 0.5f;
// It drinks faster where more water stands: the rate at no water, and at `BlotFullWater` and over.
constant float BlotDryRate = 0.55f;
constant float BlotWetRate = 1.6f;
constant float BlotFullWater = 0.6f;
// And it takes thin films whole: this much depth a time constant besides.
constant float BlotFilm = 0.15f;
// It leaves the paper damp, not dry (steps 3.52, 3.53): under its full press the dampness falls no
// lower than `BlotDamp`, nearly saturated, so no drying front forms against the wash around.
constant float BlotDamp = 0.9f;
// It cannot take everything (step 3.53): of the pigment floating in the water it drinks, this
// share settles into the paper as the water leaves (more where its fibres touch less), so the lift
// keeps a pale tint of the colour, never bare paper.
constant float BlotKeep = 0.3f;
// A staining slot's floating pigment is held by the fibres by BlotStainHold × staining^1.5
// (1.5 since step 3.53, so staining inks lift at most 0.74× as much).
constant float BlotStainHold = 1.5f;

static float blotFibres(float2 q, float seed)
{
    // Felted fibres: noise stretched along two crossing directions, and clumps.
    float2 a = float2(dot(q, float2(0.866f, 0.5f)), dot(q, float2(-0.5f, 0.866f)));
    float2 b = float2(dot(q, float2(0.342f, -0.940f)), dot(q, float2(0.940f, 0.342f)));
    float fibreA = graphiteNoise(a / float2(9.0f, 1.8f) + seed, 50);
    float fibreB = graphiteNoise(b / float2(9.0f, 1.8f) + seed, 51);
    float clumps = graphiteNoise(q / 11.0f + seed, 52);
    float fibre = saturate(0.32f * fibreA + 0.32f * fibreB + 0.36f * clumps);
    return smoothstep(0.25f, 0.75f, fibre);
}

// The blob's radius at `angle`, as a factor on the ellipse's (1 ± BlotWobble at most).
static float blotOutline(float angle, float seed)
{
    float sum = 0.0f, norm = 0.0f;
    for (int k = 2; k <= 9; k++) {
        float amplitude = 1.0f / float(k);
        float phase = 6.2831853f * fract(sin(seed * 12.9898f + float(k) * 78.233f) * 43758.5453f);
        sum += amplitude * sin(float(k) * angle + phase);
        norm += amplitude;
    }
    return 1.0f + BlotWobble * sum / norm * 2.2f;
}

// One step's press of the blob (BlotModel): position (cells), axis the ellipse's half axes
// (cells), dryThreshold the lift's ramp inside the outline (cells), concentration dt / time
// constant × pressure, acrossScale its seed, load cells per canvas px. Its lift ramps smoothly from
// full in the middle to nothing at the outline. The standing water is drunk, and the pigment
// floating in it but for BlotKeep, which settles into the paper (and a staining slot's held share:
// BlotStainHold × staining^1.5); the pen's ink in the water fully. It leaves the paper damp, so the
// wash around blends in. Settled, fixed and pen-fixed pigment stay.
kernel void surfaceBlot(texture2d<float, access::read_write> water [[texture(0)]],
                        texture2d<float, access::read_write> pigment [[texture(1)]],
                        texture2d<float, access::read_write> pen [[texture(2)]],
                        texture2d<float, access::read_write> damp [[texture(3)]],
                        texture2d<float, access::read_write> deposit [[texture(4)]],
                        texture2d<float, access::read_write> fixedPigment [[texture(5)]],
                        constant BrushStamp &stamp [[buffer(0)]],
                        constant uint2 &origin [[buffer(1)]],
                        constant float4 &staining [[buffer(2)]],
                        constant float &paperLift [[buffer(3)]],   // step P3: watercolour paper's lift of settled pigment
                        uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= water.get_width() || texel.y >= water.get_height()) {
        return;
    }
    float h = water.read(texel).r;
    // Watercolour paper (step P3): on paint still damp, with no water standing, it lifts settled
    // pigment as below; on dry paper nothing.
    float wetPaper = paperLift > 0.0f ? smoothstep(0.3f, 0.6f, damp.read(texel).r) : 0.0f;
    if (h <= 0.0f && wetPaper <= 0.0f) {
        return;
    }
    float perPixel = max(stamp.load, 1e-3f);
    // In canvas px from the blob's middle.
    float2 q = (float2(texel) + 0.5f - stamp.position) / perPixel;
    float2 axes = stamp.axis / perPixel;
    float seed = stamp.acrossScale;
    float2 e = q / axes;
    float angle = atan2(e.y, e.x);
    float outline = blotOutline(angle, seed);
    // Distance inside the outline, canvas px (along the ray from the middle).
    float rayLength = length(q) / max(length(e), 1e-4f);
    float inside = (outline - length(e)) * rayLength;
    float ramp = max(stamp.dryThreshold / perPixel, 0.5f);
    float press = smoothstep(0.0f, ramp, inside);
    if (press <= 0.0f) {
        return;
    }
    float fibre = blotFibres(q, seed);
    float strength = press * (1.0f - BlotFibreDrink * (1.0f - fibre));
    float rate = mix(BlotDryRate, BlotWetRate, saturate(h / BlotFullWater));
    float drunk = 1.0f - exp(-strength * rate * stamp.concentration);
    float film = BlotFilm * strength * stamp.concentration;
    // Under its full press it takes the water down to nothing, less and less toward the outline.
    float left = max(h * (1.0f - drunk) - film, h * (1.0f - press));
    float removed = h > 0.0f ? 1.0f - left / h : 0.0f;
    water.write(float4(left), texel);
    float wet = damp.read(texel).r;
    float dampFloor = mix(wet, min(wet, BlotDamp), press);
    damp.write(float4(max(wet * (1.0f - drunk), dampFloor)), texel);
    float4 held = saturate(BlotStainHold * pow(max(staining, 0.0f), 1.5f));
    float4 floating = pigment.read(texel);
    float4 leaving = floating * removed * (1.0f - held);
    float keep = saturate(BlotKeep * (1.0f + BlotFibreKeep * (1.0f - 2.0f * fibre)));
    pigment.write(floating - leaving, texel);
    float4 settled = deposit.read(texel);
    if (paperLift > 0.0f) {
        // Watercolour paper (step P3): where the paper is still wet or damp the colour a wash brush
        // pressed in (fixed) is not yet bound: the blotter takes it up too, less the more the ink
        // stains ((1 - held)^2), at a steady rate under its pad, by its fibres (strength^6, so the
        // outline stays the blot's). Pigment settled from the water it leaves, and the floating
        // pigment it leaves pressed in (keep), the lift's pale tint.
        float wetness = max(saturate(h / 0.05f), wetPaper);
        float4 fixedHere = min(fixedPigment.read(texel), settled);
        float4 loose = fixedHere * (1.0f - held) * (1.0f - held) * saturate(paperLift * pow(strength, 6.0f)) * wetness;
        settled -= loose;
        fixedPigment.write(fixedHere - loose, texel);
    }
    deposit.write(settled + leaving * keep, texel);
    float4 ink = pen.read(texel);
    pen.write(float4(ink.x * (1.0f - removed), ink.y, 0.0f, 0.0f), texel);
}

// A wash aged dry at once (step 3.51, for scenes): over a square of cells its water and dampness
// go, its velocity stops, and the pigment in the water settles (the slots' staining share fixed,
// the pen's ink fixed), as drying would leave it.
kernel void surfaceDryOut(texture2d<float, access::read_write> water [[texture(0)]],
                          texture2d<float, access::read_write> damp [[texture(1)]],
                          texture2d<float, access::read_write> velocity [[texture(2)]],
                          texture2d<float, access::read_write> pigment [[texture(3)]],
                          texture2d<float, access::read_write> deposit [[texture(4)]],
                          texture2d<float, access::read_write> fixedPigment [[texture(5)]],
                          texture2d<float, access::read_write> pen [[texture(6)]],
                          constant uint2 &origin [[buffer(1)]],
                          constant float4 &staining [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]])
{
    uint2 texel = gid + origin;
    if (texel.x >= water.get_width() || texel.y >= water.get_height()) {
        return;
    }
    float4 floating = pigment.read(texel);
    float4 settled = deposit.read(texel) + floating;
    float4 fixedPart = min(fixedPigment.read(texel) + staining * floating, settled);
    float4 ink = pen.read(texel);
    water.write(float4(0.0f), texel);
    damp.write(float4(0.0f), texel);
    velocity.write(float4(0.0f), texel);
    pigment.write(float4(0.0f), texel);
    deposit.write(settled, texel);
    fixedPigment.write(fixedPart, texel);
    pen.write(float4(0.0f, ink.x + ink.y, 0.0f, 0.0f), texel);
}

// MARK: - Free colour on paper (step C4b)

// The absorbance a density saturates at its masstone: Present.metal's `saturated`, the same maths,
// so a folded colour reads at a cell's centre as it did locked.
static float3 foldSaturated(float3 x, float3 limit) {
    float3 safe = max(limit, 1e-3f);
    float3 bent = x / pow(1.0f + pow(x / safe, 3.0f), 1.0f / 3.0f);
    return select(bent, x, limit <= 0.0f);
}

// Which slots may be locked (step C4b, docs/15 section 3): over the active region's blocks only
// (outside them there is no water, damp or pigment in water), bit j set where slot j has pigment
// in water, or settled pigment under water or damp. One atomic per simdgroup.
kernel void surfaceSlotCheck(texture2d<float, access::read> water [[texture(0)]],
                             texture2d<float, access::read> damp [[texture(1)]],
                             texture2d<float, access::read> pigment [[texture(2)]],
                             texture2d<float, access::read> deposit [[texture(3)]],
                             device atomic_uint *flags [[buffer(0)]],
                             device const uint *blocks [[buffer(1)]],
                             uint2 blockIndex [[threadgroup_position_in_grid]],
                             uint2 local [[thread_position_in_threadgroup]])
{
    uint2 gid = regionCellOf(blocks, blockIndex.x, local);
    uint bits = 0u;
    if (gid.x < water.get_width() && gid.y < water.get_height()) {
        float4 p = pigment.read(gid);
        float4 d = deposit.read(gid);
        bool wet = water.read(gid).r > 0.0f || damp.read(gid).r > 0.0f;
        for (int j = 0; j < 4; j++) {
            if (p[j] > 0.0f || (wet && d[j] > 0.0f)) {
                bits |= 1u << uint(j);
            }
        }
    }
    bits = simd_or(bits);
    if (simd_is_first() && bits != 0u) {
        atomic_fetch_or_explicit(flags, bits, memory_order_relaxed);
    }
}

// Locks slot `which.x` into locked channel `which.y` (step C4b): its settled pigment copied bit for
// bit (the slot has none in water), then the slot's settled and fixed pigment zeroed on both sides
// of each pair (outside the running tiles both sides hold the same value).
kernel void surfaceLockSlot(texture2d<float, access::read_write> depositA [[texture(0)]],
                            texture2d<float, access::read_write> depositB [[texture(1)]],
                            texture2d<float, access::read_write> fixedA [[texture(2)]],
                            texture2d<float, access::read_write> fixedB [[texture(3)]],
                            texture2d<float, access::read_write> locked [[texture(4)]],
                            constant uint2 &which [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= depositA.get_width() || gid.y >= depositA.get_height()) {
        return;
    }
    uint j = which.x, m = which.y;
    float4 d = depositA.read(gid);
    if (d[j] != 0.0f) {
        float4 l = locked.read(gid);
        l[m] = d[j];
        locked.write(l, gid);
        d[j] = 0.0f;
        depositA.write(d, gid);
    }
    float4 other = depositB.read(gid);
    if (other[j] != 0.0f) {
        other[j] = 0.0f;
        depositB.write(other, gid);
    }
    float4 f = fixedA.read(gid);
    if (f[j] != 0.0f) {
        f[j] = 0.0f;
        fixedA.write(f, gid);
    }
    float4 g = fixedB.read(gid);
    if (g[j] != 0.0f) {
        g[j] = 0.0f;
        fixedB.write(g, gid);
    }
}

// Must match SlotFold in PaperColour.swift.
struct SlotFold {
    float4 absorption;   // the folded colour's (−ln of its colour)
    float4 saturation;   // its masstone's absorbance, 0: none
    float4 which;        // x: the locked channel, y: the colour's index in the folded table (1...)
};

// Folds locked channel `fold.which.x` into the folded absorbance (step C4b): its absorbance as the
// final pass draws it at a cell's centre, added; the cell's colour index (alpha) becomes this
// colour's where it adds more than the cell held. The channel is then free (zero).
kernel void surfaceFoldLocked(texture2d<float, access::read_write> locked [[texture(0)]],
                              texture2d<float, access::read_write> folded [[texture(1)]],
                              constant SlotFold &fold [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= locked.get_width() || gid.y >= locked.get_height()) {
        return;
    }
    uint m = uint(fold.which.x);
    float4 l = locked.read(gid);
    if (l[m] == 0.0f) {
        return;
    }
    float3 added = foldSaturated(max(l[m], 0.0f) * fold.absorption.rgb, fold.saturation.rgb);
    float4 held = folded.read(gid);
    float addedMean = (added.r + added.g + added.b) / 3.0f;
    float heldMean = (held.r + held.g + held.b) / 3.0f;
    folded.write(float4(held.rgb + added, addedMean > heldMean ? fold.which.y : held.a), gid);
    l[m] = 0.0f;
    locked.write(l, gid);
}
