// Marbling (ebru, step 3.43): paint films floating on thickened water, moved by drops, a stylus and a
// comb, as in Jaffer's "mathematical marbling". Each operation is an analytic map of the plane
// that keeps every area (its Jacobian determinant is 1), so paint never mixes and keeps its
// amount; edges stay sharp because the picture is never advected, only looked up.
//
// To draw a point p we run the operations backwards: for the newest one first we ask where the
// paint now at p was before it, and so on down the list. A drop hit on the way is the colour;
// otherwise the colour is the baked picture (the base) at the point we arrive at. The base holds
// the oldest finished operations, composed once the list grows past 64 (step MK3:
// MarblingSimulation.bakeAbove; they were baked as soon as they finished, so a stone base was
// re-sampled at every few drops) at twice the dye resolution over the canvas and a margin, as colour
// indices (never blended, so a bake never blurs an edge), read by step MK1's area-neutral smooth
// read (baseRead). Where the inverse map stretches the base, an edge px samples it along the
// stretch (step MK3, marblingResolve).
//
// Operations (canvas px):
// - Drop at c, radius r: p' = c + (p − c)·sqrt(1 + r²/|p − c|²). It pushes everything out by
//   |p' − c|² = |p − c|² + r², so every annulus keeps its area, and the drop's own disc is new.
//   Inverse: inside r it is the drop; outside, p = c + (p' − c)·sqrt(1 − r²/|p' − c|²).
// - A tine along a path (the stylus is one tine, the rake many side by side; step MK2): Jaffer's
//   line deformation, the paint at y across the tine's line pulled along by an amount that falls
//   off as T(y) = Σ_k u^(|y − s_k|/λ) (s_k the tines' offsets): a smooth exponential falloff, a V
//   that is sharp only on the tine's own line. Each straight piece of the path is an exact map
//   (segmentInverse), so pieces in line compose into one exactly. The stylus shifts what it
//   passes by its shift z·T(y) (area is kept, except near its start and head, where paint is
//   pushed ahead of the tine); the comb (step MK3) shifts the paint along its tines' lines by its
//   own travel times T(y)/T(0), Jaffer's line deformation with z its travel, an exact shear, so
//   the arches it draws are as tall as it is pulled.

#include <metal_stdlib>
using namespace metal;

// Must match ShaderTypes.swift.
struct MarblingOp {
    uint kind;        // 0 drop, 1 path, 2 a rake whose neighbouring tines alternate (step 4.3)
    uint colour;      // drop: colour index (1 = palette 1); path: tine count
    uint pointStart;  // path: first point
    uint pointCount;  // path: points
    float4 a;         // drop: centre xy, radius; path: shift z, 1/λ, log2 u, tine spacing
    float4 b;         // path: head (traversed length, px), first chunk box, chunk count, reach (px)
    float4 box;       // path: where it moves anything (min xy, max xy)
    float4 c;         // path: the stylus's drag window R (px), the tines either side summed, the
                      // reach across (px); w, every operation: when it started, seconds (step 3.54)
    float4 d;         // comb (step MK3): y = 1/|T(0)|, the rest 0
};

struct MarblingStep {
    uint opCount;
    uint padding0;
    uint2 origin;        // the first texel written: a pass covers a box from here
    float2 targetOrigin; // the written texture's area: top left corner and size (canvas px)...
    float2 targetExtent;
    float2 targetSize;   // ...and its texels
    float2 baseOrigin;   // the same for the base (the canvas and a margin around it)
    float2 baseExtent;
    float2 baseSize;
    uint fieldOp;        // the active drag's place in `ops` (step 3.45)...
    float fieldTexel;    // ...and its field's texel size, canvas px
    uint firstChanged;   // skipping: its first segment changed since the last update,
    uint skip;           // 1 if px may keep their value,
    float skipMargin;    // by how much nearer an unchanged segment must be (px),
    uint split;          // 0 every px, 1 or 2 only those with x + y even or odd, 3 + q one quarter,
    uint samples;        // antialiasing samples at edges: 8, or 4 while things move (step MK1),
    uint smoothBase;     // bit 0: the base is read smoothly (step MK1), else nearest; step MK3, for a still picture
                         // and bakes: bit 1, edge px sample it along a stretch; bit 2, two colours by a B-spline
    float4 keep;         // and where none may (something else changed there)
    float4 drift[4];     // steps 3.54, 3.55, the water's swirls: centre xy, angular speed at the
                         // centre (rad/s), 1 / (2 R²); drift[0].z = 0: none
    float4 times;        // x: the time shown, y: the time the base holds (seconds)
};

// A texel centre (plus `offset` texels) in canvas px.
static float2 texelPoint(float2 texel, float2 offset, constant MarblingStep &s)
{
    return s.targetOrigin + (texel + 0.5f + offset) / s.targetSize * s.targetExtent;
}

// Squared distance from p to a chunk's box (0 inside).
static float boxDistance2(float2 p, float4 box)
{
    float2 d = max(max(box.xy - p, p - box.zw), float2(0.0f));
    return dot(d, d);
}

// The tines' profile across a path (step MK2, Jaffer's line deformation): T(y) = Σ_k σ_k u^(|y − s_k|/λ),
// s_k the tines' offsets, σ_k = ±1 (a rake whose neighbouring tines alternate, the middle one
// forward), and its slope dT/dy. Beyond a few λ a tine's part is below the cutoff, so only the
// tines within c.y spacings of the nearest one are summed.
#define COMB_ROUND 1.0f

static float tineProfile(float across, constant MarblingOp &op, thread float &slope)
{
    float n = float(op.colour);
    float x = across / op.a.w + 0.5f * (n - 1.0f);
    float window = op.c.y;
    int first = int(clamp(floor(x) - window, 0.0f, n - 1.0f));
    int last = int(clamp(ceil(x) + window, 0.0f, n - 1.0f));
    int middle = int(op.colour - 1u) / 2;
    float k1 = op.a.z * op.a.y;   // log2 u / λ, per px
    // Step MK3: a comb's tine is rounded within COMB_ROUND px of its line (|d| becomes
    // √(d² + ε²) − ε), so the px on a tine shows the full shift rather than its mean over the cusp.
    float round = op.colour > 1u ? COMB_ROUND : 0.0f;
    float sum = 0.0f, dsum = 0.0f;
    for (int k = first; k <= last; k++) {
        float d = (x - float(k)) * op.a.w;   // y − s_k, px
        float r = round > 0.0f ? sqrt(d * d + round * round) : fabs(d);
        float f = exp2(k1 * (r - round));
        float sign = (op.kind == 2u && ((k - middle) & 1) != 0) ? -1.0f : 1.0f;
        sum += sign * f;
        dsum += sign * f * k1 * M_LN2_F * (round > 0.0f ? d / r : (d < 0.0f ? -1.0f : 1.0f));
    }
    slope = dsum;
    return sum;
}

// The stylus's drag window along its path (step MK2): Φ, a smootherstep from −R to R around the
// tine, and its density E = Φ' (∫E = 1).
static float windowCDF(float s, float R)
{
    float t = clamp(0.5f + 0.5f * s / R, 0.0f, 1.0f);
    return t * t * t * (t * (6.0f * t - 15.0f) + 10.0f);
}

static float windowPDF(float s, float R)
{
    float t = clamp(0.5f + 0.5f * s / R, 0.0f, 1.0f);
    float u = t * (1.0f - t);
    return 15.0f * u * u / R;
}

// One straight piece of a path, from point a to point b (xy, and z the length along the path to
// it), undone at p (step MK2). In the piece's frame (x along from a, y across):
// - The comb (step MK3): Jaffer's line deformation with z the comb's travel. A comb moving a
//   length L shifts the paint along the lines of its tines by κ(y)·L, κ = T(y)/|T(0)| (1 on a
//   tine, 0.3 midway between two; across the whole tray its tines span, and all along their
//   lines): an exact shear, so it keeps every area, its inverse is x = x' − κ(y)·L, and pieces in
//   line compose into one exactly. So the arches it draws are as tall as it is pulled.
// - The stylus (one tine, step MK2): a tine moving a length L drags the paint beside it along:
//   paint at s from the tine (s along) moves at A·E(s)/(1 + A·E(s)) of the tine's speed, E a
//   smootherstep bump of half width R round the tine (∫E = 1), A = z·T(y). Its exact flow is,
//   forward, x' = x + A·(Φ(x) − Φ(x' − L)), y' = y, so the inverse solves x + A·Φ(x) = x' + A·Φ(x' − L),
//   increasing in x: a fully passed point moves by exactly A, Jaffer's line deformation with the
//   stylus's shift z. Two pieces in line compose exactly into one (the Φ terms telescope).
// Either way a path's displacement does not depend on how finely it is sampled. With `track`, J
// (the Jacobian of the inverse so far) is carried through.
#define WINDOW_SPREAD 3.0f

static float2 segmentInverse(float2 p, float4 a, float4 b, float head, constant MarblingOp &op, thread float2x2 &J, bool track)
{
    if (a.z >= head) {
        return p;
    }
    float full = b.z - a.z;
    if (full <= 0.0f) {
        return p;
    }
    float L = min(full, head - a.z);
    float2 m = (b.xy - a.xy) / full;
    float2 r = p - a.xy;
    float y = m.x * r.y - m.y * r.x;
    if (fabs(y) > op.c.z) {
        return p;
    }
    float slope;
    float T = tineProfile(y, op, slope);
    if (op.colour > 1u) {
        float shift = L * T * op.d.y;
        if (track) {
            float2 g = (-L * slope * op.d.y) * float2(-m.y, m.x);   // ∂x/∂p − m, across only
            J = (float2x2(1.0f) + float2x2(m * g.x, m * g.y)) * J;
        }
        return p - m * shift;
    }
    // The window widens with the distance across (WINDOW_SPREAD), so where the path turns, the
    // windows of the pieces either side of the corner, swung through the turn, still overlap far
    // out across it (a corner of θ moves them y·θ apart there).
    float R = max(op.c.x, WINDOW_SPREAD * fabs(y));
    float xo = dot(r, m);
    if (xo < -R || xo > L + R) {
        return p;
    }
    float A = op.a.x * T;
    float dA = op.a.x * slope;
    if (A == 0.0f) {
        return p;
    }
    float headCDF = windowCDF(xo - L, R);
    float K = xo + A * headCDF;
    float lo = K - max(A, 0.0f), hi = K - min(A, 0.0f);
    float x = clamp(xo - A * (windowCDF(xo, R) - headCDF), lo, hi);
    // Newton's method, bisecting whenever a step would leave the bracket; to 1/1000 px.
    for (int i = 0; i < 16; i++) {
        float g = x + A * windowCDF(x, R) - K;
        if (fabs(g) < 1e-3f) {
            break;
        }
        if (g > 0.0f) { hi = x; } else { lo = x; }
        float next = x - g / (1.0f + A * windowPDF(x, R));
        x = (next > lo && next < hi) ? next : 0.5f * (lo + hi);
    }
    if (track) {
        float denominator = 1.0f + A * windowPDF(x, R);
        float alongAlong = (1.0f + A * windowPDF(xo - L, R)) / denominator;
        float alongAcross = dA * (headCDF - windowCDF(x, R)) / denominator;
        float2 g = alongAlong * m + alongAcross * float2(-m.y, m.x) - m;   // ∂x/∂p − m
        J = (float2x2(1.0f) + float2x2(m * g.x, m * g.y)) * J;
    }
    return p + m * (x - xo);
}

// A path undone at p: its straight pieces, newest first. Chunks (16 pieces each) whose box is
// out of reach are skipped.
static float2 pathInverse(float2 p, constant MarblingOp &op, device const float4 *points, thread float2x2 &J, bool track)
{
    if (any(p < op.box.xy) || any(p > op.box.zw)) {
        return p;
    }
    float head = op.b.x;
    uint chunkStart = uint(op.b.y);
    int chunks = int(op.b.z);
    float reach2 = op.b.w * op.b.w;
    const uint perChunk = 16;
    uint last = op.pointStart + op.pointCount - 1;
    for (int j = chunks - 1; j >= 0; j--) {
        if (boxDistance2(p, points[chunkStart + uint(j)]) > reach2) {
            continue;
        }
        uint first = op.pointStart + uint(j) * perChunk;
        uint end = min(first + perChunk, last);
        for (uint i = end; i > first; i--) {
            p = segmentInverse(p, points[i - 1], points[i], head, op, J, track);
        }
    }
    return p;
}

// One swirl turned through its angle over `seconds` (negative: back). With `track`, J (the
// Jacobian of the inverse so far) is carried through: the turn is R(θ)v with θ depending on |v|².
static float2 turn(float2 p, float4 w, float seconds, thread float2x2 &J, bool track)
{
    float2 v = p - w.xy;
    float angle = w.z * exp(-dot(v, v) * w.w) * seconds;
    float c = cos(angle), sn = sin(angle);
    float2 turned = float2(c * v.x - sn * v.y, sn * v.x + c * v.y);
    if (track) {
        // d(Rv)/dp = R + (R J90 v) ⊗ ∇θ, ∇θ = −2 w.w θ v.
        float2 side = float2(-turned.y, turned.x);
        float2 gradient = -2.0f * w.w * angle * v;
        float2x2 rotation = float2x2(float2(c, sn), float2(-sn, c));
        J = (rotation + float2x2(side * gradient.x, side * gradient.y)) * J;
    }
    return w.xy + turned;
}

// The drift (steps 3.54, 3.55) undone from time `later` back to `earlier`: where the water now at
// p was then. The water's motion is D(t) = S0(t) S1(t) S2(t) S3(t), the swirls each turned through
// their angle at t (MarblingSimulation.swirlData), so this is D(earlier) D(later)^-1: every swirl
// a rotation by an angle that depends only on the distance to its centre, so it keeps every area,
// inverts exactly and composes exactly over any split of time.
static float2 unswirl(float2 p, float later, float earlier, constant MarblingStep &s, thread float2x2 &J, bool track)
{
    if (later <= earlier) {
        return p;
    }
    for (int i = 0; i < 4; i++) {
        p = turn(p, s.drift[i], -later, J, track);
    }
    for (int i = 3; i >= 0; i--) {
        p = turn(p, s.drift[i], earlier, J, track);
    }
    return p;
}

// Step MK1's smooth read of 4 texel colours around a point at fraction f between their centres:
// with two colours, the one with more bilinear weight (a lone corner wins above 0.38242, which
// keeps every colour's area as nearest lookup does); with more, the nearest.
static uint neutralRead(thread const uint *c, float2 f)
{
    if (c[0] == c[1] && c[0] == c[2] && c[0] == c[3]) {
        return c[0];
    }
    uint nearest = c[(f.x >= 0.5f ? 1 : 0) + (f.y >= 0.5f ? 2 : 0)];
    uint a = c[0];
    uint b = c[1] != a ? c[1] : (c[2] != a ? c[2] : c[3]);
    float w[4] = {(1.0f - f.x) * (1.0f - f.y), f.x * (1.0f - f.y), (1.0f - f.x) * f.y, f.x * f.y};
    int count = 0;
    float weight = 0.0f;   // a's
    for (int k = 0; k < 4; k++) {
        if (c[k] != a && c[k] != b) {
            return nearest;
        }
        count += c[k] == a ? 1 : 0;
        weight += c[k] == a ? w[k] : 0.0f;
    }
    if (count == 2) {
        return weight > 0.5f ? a : (weight < 0.5f ? b : nearest);
    }
    uint lone = count == 1 ? a : b, rest = count == 1 ? b : a;
    float loneWeight = count == 1 ? weight : 1.0f - weight;
    return loneWeight > 0.38242f ? lone : rest;
}

// The base's colour index at texel t (0, no paint, outside it).
static uint baseTexel(int2 t, constant MarblingStep &s, texture2d<uint, access::read> base)
{
    if (any(t < int2(0)) || any(t >= int2(s.baseSize))) {
        return 0u;
    }
    return base.read(uint2(t)).r;
}

// The base read at canvas point p: smoothly (step MK1, neutralRead) or nearest.
static uint baseRead(float2 p, constant MarblingStep &s, texture2d<uint, access::read> base)
{
    float2 u = (p - s.baseOrigin) / s.baseExtent * s.baseSize;
    if ((s.smoothBase & 1u) == 0u) {
        return baseTexel(int2(floor(u)), s, base);
    }
    float2 t = u - 0.5f;
    int2 i0 = int2(floor(t));
    float2 f = t - floor(t);
    uint c[4];
    for (int k = 0; k < 4; k++) {
        c[k] = baseTexel(i0 + int2(k & 1, k >> 1), s, base);
    }
    // Step MK3: where the 4 texels hold two colours and the 4×4 around is a straight edge between
    // them, the one with the larger share over the 4×4, by a cubic B-spline's weights: a smooth line through a slanted edge's texel steps,
    // where step MK1's 4-texel read followed them. Every bake re-reads the base this way, and a
    // later drop that stretches the paint along an edge magnifies whatever wobble is left into a
    // ragged fringe: on m0-stone the streak measure falls from 0.047 to 0.021. (Not while things
    // move, smoothBase bit 2: 16 texels a read cost too much in a frame that redraws the tray.)
    uint a = c[0];
    uint b = c[1] != a ? c[1] : (c[2] != a ? c[2] : c[3]);
    bool two = b != a && (s.smoothBase & 4u) != 0u;
    for (int k = 0; k < 4; k++) {
        two = two && (c[k] == a || c[k] == b);
    }
    if (two) {
        float2 g = 1.0f - f;
        float2 w0 = g * g * g / 6.0f;
        float2 w1 = (3.0f * f * f * f - 6.0f * f * f + 4.0f) / 6.0f;
        float2 w2 = (-3.0f * f * f * f + 3.0f * f * f + 3.0f * f + 1.0f) / 6.0f;
        float2 w3 = f * f * f / 6.0f;
        float wx[4] = {w0.x, w1.x, w2.x, w3.x}, wy[4] = {w0.y, w1.y, w2.y, w3.y};
        float share = 0.0f, other = 0.0f;
        uint mask = 0u;
        bool edge = true;
        for (int j = 0; j < 4; j++) {
            for (int i = 0; i < 4; i++) {
                uint v = baseTexel(i0 + int2(i - 1, j - 1), s, base);
                float w = wx[i] * wy[j];
                share += v == a ? w : 0.0f;
                other += v == b ? w : 0.0f;
                edge = edge && (v == a || v == b);
                mask |= v == a ? 1u << (4 * j + i) : 0u;
            }
        }
        // Only a straight edge: every row and column of the 4×4 changes colour at most once. A film
        // thinner than the 4×4 (a line of a texel or two between two edges) keeps the 4-texel read,
        // which keeps its area; the spline's larger share would erode it.
        for (int k = 0; k < 4 && edge; k++) {
            uint row = (mask >> (4 * k)) & 15u;
            uint column = ((mask >> k) & 1u) | ((mask >> (k + 3)) & 2u) | ((mask >> (k + 6)) & 4u) | ((mask >> (k + 9)) & 8u);
            edge = popcount((row ^ (row >> 1)) & 7u) <= 1 && popcount((column ^ (column >> 1)) & 7u) <= 1;
        }
        if (edge) {
            return share > other ? a : (share < other ? b : neutralRead(c, f));
        }
    }
    return neutralRead(c, f);
}

// The colour at p of everything over the base; with `track` (step MK3), also where p's paint lies
// in the base (q) when it comes from there, and the Jacobian J = ∂q/∂p of the inverse map that
// took it there: an edge px whose J stretches (MarblingResolve) samples the base along it.
struct Marbled {
    uint colour;
    bool fromBase;
    float2 q;
    float2x2 J;
};

static Marbled marbleTracked(float2 p, constant MarblingStep &s, constant MarblingOp *ops, device const float4 *points,
                             texture2d<uint, access::read> base, bool track)
{
    bool drifts = s.drift[0].z != 0.0f;
    float later = s.times.x;
    Marbled m;
    m.J = float2x2(1.0f);
    m.fromBase = false;
    m.q = p;
    for (int i = int(s.opCount) - 1; i >= 0; i--) {
        constant MarblingOp &op = ops[i];
        if (drifts) {
            p = unswirl(p, later, op.c.w, s, m.J, track);
            later = op.c.w;
        }
        if (op.kind == 0) {
            float2 v = p - op.a.xy;
            float rho2 = dot(v, v);
            float r2 = op.a.z * op.a.z;
            if (rho2 < r2) {
                m.colour = op.colour;
                return m;
            }
            if (track) {
                float k = sqrt(max(1.0f - r2 / rho2, 1e-6f));
                float2x2 D = float2x2(k) + float2x2(v * (r2 / (k * rho2 * rho2) * v.x), v * (r2 / (k * rho2 * rho2) * v.y));
                m.J = D * m.J;
            }
            p = op.a.xy + v * sqrt(max(1.0f - r2 / rho2, 0.0f));
        } else if (op.pointCount >= 2) {
            p = pathInverse(p, op, points, m.J, track);
        }
    }
    if (drifts) {
        p = unswirl(p, later, s.times.y, s, m.J, track);
    }
    m.colour = baseRead(p, s, base);
    m.fromBase = true;
    m.q = p;
    return m;
}

static uint marbleAt(float2 p, constant MarblingStep &s, constant MarblingOp *ops, device const float4 *points,
                     texture2d<uint, access::read> base)
{
    return marbleTracked(p, s, ops, points, base, false).colour;
}

// A bake: the base under `ops`, at the new base's texel centres (or a measure's target).
kernel void marblingBake(constant MarblingStep &s [[buffer(0)]],
                         constant MarblingOp *ops [[buffer(1)]],
                         device const float4 *points [[buffer(2)]],
                         texture2d<uint, access::read> base [[texture(0)]],
                         texture2d<uint, access::write> baked [[texture(1)]],
                         texture2d<uint, access::read> field [[texture(2)]],
                         uint2 position [[thread_position_in_grid]])
{
    uint2 gid = position + s.origin;
    if (gid.x >= baked.get_width() || gid.y >= baked.get_height()) {
        return;
    }
    float2 p = texelPoint(float2(gid), float2(0.0f), s);
    baked.write(uint4(marbleAt(p, s, ops, points, base)), gid);
}

// The px a thread does: every px of the box from s.origin, or with a split update (step 3.45) every
// other px of each row, those with (x + y) even (split 1) or odd (split 2), or one px of each 2×2
// (split 3 + q, q = (x & 1) + 2 (y & 1)).
static uint2 splitPixel(uint2 position, constant MarblingStep &s)
{
    if (s.split == 0u) {
        return position + s.origin;
    }
    if (s.split >= 3u) {
        // A quarter: q = (x & 1) + 2 (y & 1), from an even origin.
        uint q = s.split - 3u;
        return s.origin + 2u * position + uint2(q & 1u, q >> 1u);
    }
    uint y = s.origin.y + position.y;
    uint b = (s.origin.x + y + s.split - 1u) & 1u;
    return uint2(s.origin.x + 2u * position.x + b, y);
}

// The picture now, one sample per canvas px.
kernel void marblingEvaluate(constant MarblingStep &s [[buffer(0)]],
                             constant MarblingOp *ops [[buffer(1)]],
                             device const float4 *points [[buffer(2)]],
                             texture2d<uint, access::read> base [[texture(0)]],
                             texture2d<uint, access::write> index [[texture(1)]],
                             texture2d<uint, access::read> field [[texture(2)]],
                             uint2 position [[thread_position_in_grid]])
{
    uint2 gid = splitPixel(position, s);
    if (gid.x >= index.get_width() || gid.y >= index.get_height()) {
        return;
    }
    float2 p = texelPoint(float2(gid), float2(0.0f), s);
    index.write(uint4(marbleAt(p, s, ops, points, base)), gid);
}

// Antialiasing: where a px's neighbours differ, more samples give its two colours and how much
// of it is the second. Written as (first, second, coverage × 255).
// The tent's slope over the samples' box (step MK1): weight (1 − |x|)(1 − |y|), x and y in px.
#define TENT 1.0f
kernel void marblingResolve(constant MarblingStep &s [[buffer(0)]],
                            constant MarblingOp *ops [[buffer(1)]],
                            device const float4 *points [[buffer(2)]],
                            texture2d<uint, access::read> base [[texture(0)]],
                            texture2d<uint, access::read> index [[texture(1)]],
                            texture2d<uint, access::write> live [[texture(2)]],
                            texture2d<uint, access::read> field [[texture(3)]],
                            uint2 position [[thread_position_in_grid]])
{
    uint2 gid = splitPixel(position, s);
    int2 size = int2(index.get_width(), index.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) {
        return;
    }
    int2 c = int2(gid);
    uint centre = index.read(gid).r;
    // Step MK1: an edge px is one whose 8 neighbours are not all its colour (the samples below
    // reach 0.55 px, so an edge they cross always parts the px from one of them).
    bool edge = false;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 n = clamp(c + int2(dx, dy), int2(0), size - 1);
            edge = edge || index.read(uint2(n)).r != centre;
        }
    }
    if (!edge) {
        live.write(uint4(centre, centre, 0u, 0u), gid);
        return;
    }
    // Step MK1: 8 samples (4 while things move) spread over a 1.25 px box around the px centre,
    // an n-rooks pattern (one sample in each row and column of the box's grid). The outer samples
    // lie past the px's edge (0.55 px out), so every edge, wherever it falls between two px
    // centres, leaves at least one of them partly covered: a soft 1–2 px ramp, monotonic across
    // the edge. With the px centre they are weighted by a tent (below).
    const float2 eight[8] = {float2(-0.546875f, -0.078125f), float2(-0.390625f, 0.390625f), float2(-0.234375f, -0.546875f),
                             float2(-0.078125f, 0.078125f), float2(0.078125f, 0.546875f), float2(0.234375f, -0.234375f),
                             float2(0.390625f, 0.234375f), float2(0.546875f, -0.390625f)};
    const float2 four[4] = {float2(-0.46875f, -0.15625f), float2(0.15625f, -0.46875f), float2(0.46875f, 0.15625f),
                            float2(-0.15625f, 0.46875f)};
    // Step MK3: 2 samples (every other one of the 4) while a comb moves the whole tray.
    int n = s.samples >= 8u ? 8 : (s.samples >= 4u ? 4 : 2);
    uint samples[16];
    float weights[16];
    for (int k = 0; k < n; k++) {
        float2 o = n == 8 ? eight[k] : four[n == 4 ? k : 2 * k];
        samples[k] = marbleAt(texelPoint(float2(gid), o, s), s, ops, points, base);
        // A tent over the box: samples nearer the px centre count more, so the ramp stays narrow
        // while every edge in the box still shows. The px centre itself is a sample of weight 1.
        weights[k] = (1.0f - TENT * fabs(o.x)) * (1.0f - TENT * fabs(o.y));
    }
    // Step MK3: where the inverse map stretches (its Jacobian's largest singular value σ above 2),
    // the px covers σ base px along one direction, and the samples above see the base's films only
    // here and there: films a later drop stretched along the edge showed as a fringe of slivers. So
    // up to 8 more samples of the base, along that direction across the px's footprint, by the same
    // tent, give its colours by area.
    Marbled centreMarbled;
    centreMarbled.fromBase = false;
    if ((s.smoothBase & 2u) != 0u) {
        centreMarbled = marbleTracked(texelPoint(float2(gid), float2(0.0f), s), s, ops, points, base, true);
    }
    if (centreMarbled.fromBase) {
        float2x2 J = centreMarbled.J;
        float a = dot(J[0], J[0]), b = dot(J[0], J[1]), d = dot(J[1], J[1]);   // JᵀJ
        float spread = 0.5f * (a - d);
        float largest = 0.5f * (a + d) + sqrt(spread * spread + b * b);
        float sigma = sqrt(max(largest, 0.0f));
        if (sigma > 2.0f) {
            float2 v = fabs(a - largest) < fabs(d - largest) ? float2(largest - d, b) : float2(b, largest - a);
            v = dot(v, v) > 1e-12f ? normalize(v) : float2(1.0f, 0.0f);
            float2 along = J * v;   // the base's px per canvas px along v
            int extra = min(8, int(ceil(sigma)));
            for (int k = 0; k < extra; k++) {
                float t = ((float(k) + 0.5f) / float(extra) - 0.5f) * 1.25f;
                samples[n + k] = baseRead(centreMarbled.q + along * t, s, base);
                weights[n + k] = 1.0f - TENT * fabs(t);
            }
            n += extra;
        }
    }
    float total = 1.0f;
    for (int k = 0; k < n; k++) {
        total += weights[k];
    }
    // The heaviest colour first (ties: the centre's colour), then the next.
    uint first = centre;
    float firstWeight = 1.0f;
    for (int k = 0; k < n; k++) {
        firstWeight += samples[k] == centre ? weights[k] : 0.0f;
    }
    for (int k = 0; k < n; k++) {
        float sum = samples[k] == centre ? 1.0f : 0.0f;
        for (int j = 0; j < n; j++) {
            sum += samples[j] == samples[k] ? weights[j] : 0.0f;
        }
        if (sum > firstWeight + 1e-5f) {
            first = samples[k];
            firstWeight = sum;
        }
    }
    uint second = first;
    float secondWeight = 0.0f;
    for (int k = -1; k < n; k++) {
        uint candidate = k < 0 ? centre : samples[k];
        if (candidate == first) {
            continue;
        }
        float sum = candidate == centre ? 1.0f : 0.0f;
        for (int j = 0; j < n; j++) {
            sum += samples[j] == candidate ? weights[j] : 0.0f;
        }
        if (sum > secondWeight + 1e-5f) {
            second = candidate;
            secondWeight = sum;
        }
    }
    uint coverage = secondWeight > 0.0f ? max(uint(secondWeight / total * 255.0f + 0.5f), 1u) : 0u;
    live.write(uint4(first, second, coverage, 0u), gid);
}

// Step PF1: a tool's drag frames. `cache` holds the picture as the drag began (everything but the
// live path, which is last in the list). A drag frame undoes only the live path at p and reads the
// cache there (smoothly, neutralRead); a point the path carries in from beyond the canvas goes on
// through the other operations to the base as marbleTracked does. Only for frames while a tool
// moves: a cache read resamples, so these frames are near the exact picture, not it. Once the
// drag stops, its frames' evaluations are redone exactly (MarblingSimulation.replayDrag) before
// the still picture is drawn, so the still picture is the same, bit for bit.
// A comb undone at p for a drag frame: as pathInverse and segmentInverse, but summing only the two
// tines either side of p (the next ones out shift it by under 10⁻⁴ of the pull: they are summed
// once the comb stops).
static float2 dragCombInverse(float2 p, constant MarblingOp &op, device const float4 *points)
{
    float head = op.b.x;
    float n = float(op.colour);
    float k1 = op.a.z * op.a.y;
    int middle = int(op.colour - 1u) / 2;
    uint first = op.pointStart;
    for (uint i = op.pointStart + op.pointCount - 1u; i > first; i--) {
        float4 a = points[i - 1u], b = points[i];
        if (a.z >= head) {
            continue;
        }
        float full = b.z - a.z;
        if (full <= 0.0f) {
            continue;
        }
        float L = min(full, head - a.z);
        float2 m = (b.xy - a.xy) / full;
        float2 r = p - a.xy;
        float y = m.x * r.y - m.y * r.x;
        if (fabs(y) > op.c.z) {
            continue;
        }
        float x = y / op.a.w + 0.5f * (n - 1.0f);
        int lo = int(clamp(floor(x), 0.0f, n - 1.0f));
        int hi = int(clamp(ceil(x), 0.0f, n - 1.0f));
        float T = 0.0f;
        for (int k = lo; k <= hi; k++) {
            float d = (x - float(k)) * op.a.w;
            float f = exp2(k1 * (sqrt(d * d + COMB_ROUND * COMB_ROUND) - COMB_ROUND));
            T += (op.kind == 2u && ((k - middle) & 1) != 0) ? -f : f;
        }
        p -= m * (L * T * op.d.y);
    }
    return p;
}

static uint dragMarble(float2 p, constant MarblingStep &s, constant MarblingOp *ops, device const float4 *points,
                       texture2d<uint, access::read> base, texture2d<uint, access::read> cache)
{
    float2x2 J = float2x2(1.0f);
    int top = int(s.opCount) - 1;
    if (top < 0) {
        return baseRead(p, s, base);
    }
    if (ops[top].pointCount >= 2) {
        p = ops[top].colour > 1u ? dragCombInverse(p, ops[top], points) : pathInverse(p, ops[top], points, J, false);
    }
    float2 size = float2(cache.get_width(), cache.get_height());
    // The cache's texel centres are at canvas px + 0.5.
    float2 t = p - 0.5f;
    if (all(t >= float2(0.0f)) && all(t <= size - 1.0f)) {
        int2 i0 = int2(floor(t));
        float2 f = t - floor(t);
        uint c[4];
        for (int k = 0; k < 4; k++) {
            int2 at = min(i0 + int2(k & 1, k >> 1), int2(size) - 1);
            c[k] = cache.read(uint2(at)).r;
        }
        return neutralRead(c, f);
    }
    for (int i = top - 1; i >= 0; i--) {
        constant MarblingOp &op = ops[i];
        if (op.kind == 0) {
            float2 v = p - op.a.xy;
            float rho2 = dot(v, v);
            float r2 = op.a.z * op.a.z;
            if (rho2 < r2) {
                return op.colour;
            }
            p = op.a.xy + v * sqrt(max(1.0f - r2 / rho2, 0.0f));
        } else if (op.pointCount >= 2) {
            p = pathInverse(p, op, points, J, false);
        }
    }
    return baseRead(p, s, base);
}

// The cache, as a drag begins: the live picture's colour indices.
kernel void marblingDragCapture(texture2d<uint, access::read> index [[texture(0)]],
                                texture2d<uint, access::write> cache [[texture(1)]],
                                uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= cache.get_width() || gid.y >= cache.get_height()) {
        return;
    }
    cache.write(index.read(gid), gid);
}

kernel void marblingDragEvaluate(constant MarblingStep &s [[buffer(0)]],
                                 constant MarblingOp *ops [[buffer(1)]],
                                 device const float4 *points [[buffer(2)]],
                                 texture2d<uint, access::read> base [[texture(0)]],
                                 texture2d<uint, access::write> index [[texture(1)]],
                                 texture2d<uint, access::read> cache [[texture(2)]],
                                 uint2 position [[thread_position_in_grid]])
{
    uint2 gid = splitPixel(position, s);
    if (gid.x >= index.get_width() || gid.y >= index.get_height()) {
        return;
    }
    float2 p = texelPoint(float2(gid), float2(0.0f), s);
    index.write(uint4(dragMarble(p, s, ops, points, base, cache)), gid);
}

// marblingResolve for a drag frame: its samples from dragMarble, none along a stretch (a moving
// frame has none), and with s.samples 0 none at all (an edge px shows its centre's colour).
kernel void marblingDragResolve(constant MarblingStep &s [[buffer(0)]],
                                constant MarblingOp *ops [[buffer(1)]],
                                device const float4 *points [[buffer(2)]],
                                texture2d<uint, access::read> base [[texture(0)]],
                                texture2d<uint, access::read> index [[texture(1)]],
                                texture2d<uint, access::write> live [[texture(2)]],
                                texture2d<uint, access::read> cache [[texture(3)]],
                                uint2 position [[thread_position_in_grid]])
{
    uint2 gid = splitPixel(position, s);
    int2 size = int2(index.get_width(), index.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) {
        return;
    }
    int2 c = int2(gid);
    uint centre = index.read(gid).r;
    bool edge = false;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 n = clamp(c + int2(dx, dy), int2(0), size - 1);
            edge = edge || index.read(uint2(n)).r != centre;
        }
    }
    if (!edge || s.samples == 0u) {
        live.write(uint4(centre, centre, 0u, 0u), gid);
        return;
    }
    const float2 four[4] = {float2(-0.46875f, -0.15625f), float2(0.15625f, -0.46875f), float2(0.46875f, 0.15625f),
                            float2(-0.15625f, 0.46875f)};
    int n = s.samples >= 4u ? 4 : 2;
    uint samples[4];
    float weights[4];
    float total = 1.0f;
    for (int k = 0; k < n; k++) {
        float2 o = four[n == 4 ? k : 2 * k];
        samples[k] = dragMarble(texelPoint(float2(gid), o, s), s, ops, points, base, cache);
        weights[k] = (1.0f - TENT * fabs(o.x)) * (1.0f - TENT * fabs(o.y));
        total += weights[k];
    }
    uint first = centre;
    float firstWeight = 1.0f;
    for (int k = 0; k < n; k++) {
        firstWeight += samples[k] == centre ? weights[k] : 0.0f;
    }
    for (int k = 0; k < n; k++) {
        float sum = samples[k] == centre ? 1.0f : 0.0f;
        for (int j = 0; j < n; j++) {
            sum += samples[j] == samples[k] ? weights[j] : 0.0f;
        }
        if (sum > firstWeight + 1e-5f) {
            first = samples[k];
            firstWeight = sum;
        }
    }
    uint second = first;
    float secondWeight = 0.0f;
    for (int k = -1; k < n; k++) {
        uint candidate = k < 0 ? centre : samples[k];
        if (candidate == first) {
            continue;
        }
        float sum = candidate == centre ? 1.0f : 0.0f;
        for (int j = 0; j < n; j++) {
            sum += samples[j] == candidate ? weights[j] : 0.0f;
        }
        if (sum > secondWeight + 1e-5f) {
            second = candidate;
            secondWeight = sum;
        }
    }
    uint coverage = secondWeight > 0.0f ? max(uint(secondWeight / total * 255.0f + 0.5f), 1u) : 0u;
    live.write(uint4(first, second, coverage, 0u), gid);
}

// Step PF3: busy motion frames (drops spreading, or the bath drifting, while a tool drags). The
// list is B | C | M | G: B every operation under the live path C (finished when the drag began:
// the drag cache holds their picture), C the live path, M the finished operations over it (kept as
// a position map, below), G the rest (from the first still growing), composed exactly. A frame
// walks G, reads the map for M, undoes C (the comb's 2 nearest tines) and reads the cache. Only
// while things move: the picture is redrawn exactly once they stop (MarblingSimulation).
struct MarblingBusy {
    uint c;          // C's place in the list
    uint mapTop;     // M's top place (M is c + 1 ... mapTop); mapTop == c: M is empty
    uint gStart;     // G's first place
    uint oldTop;     // map updates: the top the old map holds (== c: none)
    float cacheTime; // the drift time the cache shows
    float padding0, padding1, padding2;
};

// The map: where the paint at a canvas px centre was under M (at M's bottom operation's start), or
// a colour (x below −1e29, y the colour) where a drop of M covers it.
#define MAP_COLOUR -1.0e30f
// 0 outside the map, 1 a point, 2 a colour.
static int mapRead(float2 p, texture2d<float, access::read> map, thread float2 &out, thread uint &colour)
{
    float2 size = float2(map.get_width(), map.get_height());
    float2 t = p - 0.5f;
    if (any(t < float2(0.0f)) || any(t > size - 1.0f)) {
        return 0;
    }
    int2 i0 = int2(floor(t));
    float2 f = t - floor(t);
    float2 v[4];
    bool points = true;
    for (int k = 0; k < 4; k++) {
        int2 at = min(i0 + int2(k & 1, k >> 1), int2(size) - 1);
        v[k] = map.read(uint2(at)).rg;
        points = points && v[k].x > -1.0e29f;
    }
    if (points) {
        out = mix(mix(v[0], v[1], f.x), mix(v[2], v[3], f.x), f.y);
        return 1;
    }
    float2 nearest = v[(f.x >= 0.5f ? 1 : 0) + (f.y >= 0.5f ? 2 : 0)];
    if (nearest.x < -1.0e29f) {
        colour = uint(nearest.y);
        return 2;
    }
    out = nearest;
    return 1;
}

// One operation undone at p (exactly, as marbleTracked); true when p is inside a drop (`colour`).
static bool undoOp(thread float2 &p, constant MarblingOp &op, device const float4 *points, thread uint &colour)
{
    float2x2 J = float2x2(1.0f);
    if (op.kind == 0) {
        float2 v = p - op.a.xy;
        float rho2 = dot(v, v);
        float r2 = op.a.z * op.a.z;
        if (rho2 < r2) {
            colour = op.colour;
            return true;
        }
        p = op.a.xy + v * sqrt(max(1.0f - r2 / rho2, 0.0f));
    } else if (op.pointCount >= 2) {
        p = pathInverse(p, op, points, J, false);
    }
    return false;
}

// Operations from `top` down to `bottom` undone at p, the drift undone before each from `later`.
static bool undoRange(thread float2 &p, int top, int bottom, constant MarblingStep &s, constant MarblingOp *ops,
                      device const float4 *points, thread float &later, thread uint &colour)
{
    bool drifts = s.drift[0].z != 0.0f;
    float2x2 J = float2x2(1.0f);
    for (int i = top; i >= bottom; i--) {
        if (drifts) {
            p = unswirl(p, later, ops[i].c.w, s, J, false);
            later = ops[i].c.w;
        }
        if (undoOp(p, ops[i], points, colour)) {
            return true;
        }
    }
    return false;
}

static uint busyMarble(float2 p, constant MarblingStep &s, constant MarblingOp *ops, device const float4 *points,
                       constant MarblingBusy &b, texture2d<uint, access::read> base, texture2d<uint, access::read> cache,
                       texture2d<float, access::read> map)
{
    bool drifts = s.drift[0].z != 0.0f;
    float2x2 J = float2x2(1.0f);
    float later = s.times.x;
    uint colour = 0u;
    if (undoRange(p, int(s.opCount) - 1, int(b.gStart), s, ops, points, later, colour)) {
        return colour;
    }
    if (b.mapTop > b.c) {
        if (drifts) {
            p = unswirl(p, later, ops[b.mapTop].c.w, s, J, false);
            later = ops[b.mapTop].c.w;
        }
        float2 q;
        int read = mapRead(p, map, q, colour);
        if (read == 2) {
            return colour;
        }
        if (read == 1) {
            p = q;
            later = ops[b.c + 1u].c.w;
        } else if (undoRange(p, int(b.mapTop), int(b.c) + 1, s, ops, points, later, colour)) {
            return colour;
        }
    }
    constant MarblingOp &live = ops[b.c];
    if (drifts) {
        p = unswirl(p, later, live.c.w, s, J, false);
        later = live.c.w;
    }
    if (live.pointCount >= 2) {
        p = live.colour > 1u ? dragCombInverse(p, live, points) : pathInverse(p, live, points, J, false);
    }
    float2 size = float2(cache.get_width(), cache.get_height());
    float2 inCache = drifts ? unswirl(p, later, b.cacheTime, s, J, false) : p;
    float2 t = inCache - 0.5f;
    if (all(t >= float2(0.0f)) && all(t <= size - 1.0f)) {
        int2 i0 = int2(floor(t));
        float2 f = t - floor(t);
        uint c[4];
        for (int k = 0; k < 4; k++) {
            int2 at = min(i0 + int2(k & 1, k >> 1), int2(size) - 1);
            c[k] = cache.read(uint2(at)).r;
        }
        return neutralRead(c, f);
    }
    if (undoRange(p, int(b.c) - 1, 0, s, ops, points, later, colour)) {
        return colour;
    }
    if (drifts) {
        p = unswirl(p, later, s.times.y, s, J, false);
    }
    return baseRead(p, s, base);
}

// A busy motion frame: the colour index and the live picture (no antialiasing: an edge px shows
// its centre's colour), at once.
kernel void marblingBusyFrame(constant MarblingStep &s [[buffer(0)]],
                              constant MarblingOp *ops [[buffer(1)]],
                              device const float4 *points [[buffer(2)]],
                              constant MarblingBusy &b [[buffer(3)]],
                              texture2d<uint, access::read> base [[texture(0)]],
                              texture2d<uint, access::write> index [[texture(1)]],
                              texture2d<uint, access::write> live [[texture(2)]],
                              texture2d<uint, access::read> cache [[texture(3)]],
                              texture2d<float, access::read> map [[texture(4)]],
                              uint2 position [[thread_position_in_grid]])
{
    uint2 gid = splitPixel(position, s);
    if (gid.x >= index.get_width() || gid.y >= index.get_height()) {
        return;
    }
    uint c = busyMarble(texelPoint(float2(gid), float2(0.0f), s), s, ops, points, b, base, cache, map);
    index.write(uint4(c), gid);
    live.write(uint4(c, c, 0u, 0u), gid);
}

// The map brought up to M's new top: operations b.oldTop + 1 ... b.mapTop undone at each px
// centre, then the old map read (or, with none, the point as it is).
kernel void marblingBusyMap(constant MarblingStep &s [[buffer(0)]],
                            constant MarblingOp *ops [[buffer(1)]],
                            device const float4 *points [[buffer(2)]],
                            constant MarblingBusy &b [[buffer(3)]],
                            texture2d<float, access::read> old [[texture(0)]],
                            texture2d<float, access::write> map [[texture(1)]],
                            uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= map.get_width() || gid.y >= map.get_height()) {
        return;
    }
    float2 p = float2(gid) + 0.5f;
    float later = ops[b.mapTop].c.w;
    uint colour = 0u;
    if (undoRange(p, int(b.mapTop), int(b.oldTop) + 1, s, ops, points, later, colour)) {
        map.write(float4(MAP_COLOUR, float(colour), 0.0f, 0.0f), gid);
        return;
    }
    if (b.oldTop > b.c) {
        float2x2 J = float2x2(1.0f);
        if (s.drift[0].z != 0.0f) {
            p = unswirl(p, later, ops[b.oldTop].c.w, s, J, false);
            later = ops[b.oldTop].c.w;
        }
        float2 q;
        int read = mapRead(p, old, q, colour);
        if (read == 2) {
            map.write(float4(MAP_COLOUR, float(colour), 0.0f, 0.0f), gid);
            return;
        }
        if (read == 1) {
            p = q;
        } else if (undoRange(p, int(b.oldTop), int(b.c) + 1, s, ops, points, later, colour)) {
            map.write(float4(MAP_COLOUR, float(colour), 0.0f, 0.0f), gid);
            return;
        }
    }
    map.write(float4(p, 0.0f, 0.0f), gid);
}

// Clears a colour-index texture to 0 (no paint).
kernel void marblingClear(texture2d<uint, access::write> target [[texture(0)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= target.get_width() || gid.y >= target.get_height()) {
        return;
    }
    target.write(uint4(0u), gid);
}
