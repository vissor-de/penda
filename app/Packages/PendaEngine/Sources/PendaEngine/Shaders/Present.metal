// The final picture: the liquid's medium with a soft vertical light, seen through the inks, with
// the inks lit (shading, self shadow, edge glow), the surface ripples bending the view and catching
// a faint sheen, and a fixed grain.

#include <metal_stdlib>
using namespace metal;

// Must match ShaderTypes.swift.
struct RenderUniforms {
    float4 absorption0;   // ink slot 1, per channel
    float4 absorption1;   // ink slot 2
    float4 absorption2;   // ink slot 3
    float4 scatter;       // ink slot 4: colour (linear Display P3), w = strength
    float4 medium;        // medium colour (linear Display P3), w = background gradient
    float2 rectMin;       // canvas corners on screen, normalised device coordinates
    float2 rectMax;
    float4 hover;         // ring centre (canvas px), radius (canvas px), opacity
    float4 hoverStyle;    // half line width, one screen pixel (both canvas px), canvas size
    float4 hoverColor;    // display-encoded: linear Display P3 raised to 1/2.2
    float4 lightDirection;   // xy: toward the light on screen (unit, +y down); z: cos, w: sin of its elevation
    float4 lightAmounts;     // shading, self shadow, edge glow, grain (0 = off)
    float4 lightExtra;       // x: soft studio light (0 or 1); y: height per unit of thickness, in dye texels; zw: one dye texel in uv
    float4 thicknessWeights; // mean absorption of ink slots 1 to 3 (0 for scatter slots)
    float4 surface;          // x: refraction, canvas px per unit of tilt; y: sheen intensity; z: tilt per unit of height per cell; w: 1 if on
    float4 surfaceTexel;     // xy: one surface cell in uv; zw: one canvas px in uv
    float4 surfaceLight;     // xyz: Blinn-Phong half vector (light and viewer); w: its lobe on flat water
    float4 saturation0;      // ink slots 1 to 3 on paper: the most absorbance per channel (masstone); 0 = none
    float4 saturation1;
    float4 saturation2;
    float4 quality;          // x: 1 for Efficient's lighter lighting (step 3.60); zw: the pixel offset of an export band (step 4.8)
    float4 base;             // step BC1, oil on water: the canvas base (linear Display P3), w 1 when set
};

// A pigment layered thickly on paper approaches its masstone, never black (step 3.21): the
// absorbance x of one slot's channel bends toward its limit Dmax, x / (1 + (x / Dmax)³)^(1/3):
// a thin wash stays as it was (Beer-Lambert), infinite density shows the masstone.
static float3 saturated(float3 x, float3 limit) {
    float3 safe = max(limit, 1e-3f);
    float3 bent = x / pow(1.0f + pow(x / safe, 3.0f), 1.0f / 3.0f);
    return select(bent, x, limit <= 0.0f);
}

struct PresentVertex {
    float4 position [[position]];
    float2 uv;   // canvas 0...1, origin top left
};

// Ink thickness at dye resolution, once per frame: T = sum of density × mean absorption over the
// absorbing slots. The final pass reads it for the slope and the shadow march.
kernel void inkThickness(texture2d<float, access::read> ink [[texture(0)]],
                         texture2d<float, access::write> thickness [[texture(1)]],
                         constant RenderUniforms &u [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= ink.get_width() || gid.y >= ink.get_height()) {
        return;
    }
    float4 density = max(ink.read(gid), 0.0f);
    thickness.write(float4(dot(density.xyz, u.thicknessWeights.xyz)), gid);
}

// Four-vertex triangle strip covering the fitted canvas rectangle.
vertex PresentVertex presentVertex(uint vid [[vertex_id]],
                                   constant RenderUniforms &u [[buffer(0)]])
{
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    PresentVertex out;
    out.position = float4(mix(u.rectMin, u.rectMax, corner), 0.0f, 1.0f);
    out.uv = float2(corner.x, 1.0f - corner.y);
    return out;
}

// Interleaved gradient noise: a stable per-pixel value in [0, 1).
static float gradientNoise(float2 pixel)
{
    return fract(52.9829189f * fract(dot(pixel, float2(0.06711056f, 0.00583715f))));
}

// Shading, self shadow and edge glow of the absorbing inks. `colour` is the background seen
// through the ink, `background` the background alone. The lit colour never exceeds the background:
// light can only lose energy on its way through ink.
static float3 lightInk(float3 colour, float3 background, float2 uv, constant RenderUniforms &u,
                       texture2d<float> thickness)
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 texel = u.lightExtra.zw;
    float2 toLight = u.lightDirection.xy;
    float t = thickness.sample(linearClamp, uv).r;
    if (t <= 0.0f) {
        return colour;
    }

    // Shading and self shadow act on the light the ink absorbed, so they fade out with the ink.
    float factor = 1.0f;
    float shading = u.lightAmounts.x;
    if (shading > 0.0f) {
        // Thickness as height: the normal from its slope (central differences, one dye texel;
        // Efficient, step 3.60: one-sided, from the thickness already read here).
        float gx, gy;
        if (u.quality.x > 0.0f) {
            gx = thickness.sample(linearClamp, uv + float2(texel.x, 0.0f)).r - t;
            gy = thickness.sample(linearClamp, uv + float2(0.0f, texel.y)).r - t;
        } else {
            gx = 0.5f * (thickness.sample(linearClamp, uv + float2(texel.x, 0.0f)).r
                       - thickness.sample(linearClamp, uv - float2(texel.x, 0.0f)).r);
            gy = 0.5f * (thickness.sample(linearClamp, uv + float2(0.0f, texel.y)).r
                       - thickness.sample(linearClamp, uv - float2(0.0f, texel.y)).r);
        }
        float3 normal = normalize(float3(-gx, -gy, 1.0f / u.lightExtra.y));
        float3 light = float3(toLight * u.lightDirection.z, u.lightDirection.w);
        float lambert = max(dot(normal, light), 0.0f);
        factor *= mix(1.0f, clamp(0.6f + 0.4f * lambert * 1.6f, 0.6f, 1.15f), shading);
    }
    float selfShadow = u.lightAmounts.y;
    if (selfShadow > 0.0f) {
        // March toward the light: ink thicker than here, between here and the light, shades it.
        float2 step = toLight * 1.5f * texel;
        float above = 0.0f;
        for (int i = 1; i <= 6; i++) {
            above += max(thickness.sample(linearClamp, uv + step * float(i)).r - t, 0.0f);
        }
        factor *= exp(-above * 0.25f * selfShadow);
    }
    float absorbed = 1.0f - exp(-t);
    colour = min(colour * mix(1.0f, factor, absorbed), background);

    // Edge glow: thin ink (0.02 < T < 0.6) passes more light, most near T = 0.2.
    float edgeGlow = u.lightAmounts.z;
    if (edgeGlow > 0.0f) {
        float bump = smoothstep(0.02f, 0.2f, t) * (1.0f - smoothstep(0.2f, 0.6f, t));
        colour = min(colour * (1.0f + edgeGlow * 0.12f * bump), background);
    }
    return colour;
}

// Step C5b: free colour in liquids. A slot given a free colour may scatter in slots 1 to 3 or
// absorb in slot 4; then every slot absorbs and scatters by its own values (LiquidSlots). Off (the
// default): the picture exactly as before.
constant bool LiquidGeneralConstant [[function_constant(16)]];
constant bool LiquidGeneral = is_function_constant_defined(LiquidGeneralConstant) ? LiquidGeneralConstant : false;
// Step D1: the ink field carries absorbance (rgb = sum of K × a); the scattering inks are in the
// scatter field, one slot (r16Float) drawn with LiquidSlots.scatter[0], or four from step D2
// (rgba16Float), each drawn with its own LiquidSlots.scatter[c]. Off (the default): as before.
constant bool LiquidCarriedConstant [[function_constant(17)]];
constant bool LiquidCarried = is_function_constant_defined(LiquidCarriedConstant) ? LiquidCarriedConstant : false;

// Must match LiquidSlots in InkPresenter.swift: per slot its absorption (−ln of its colour, zero
// for a scattering ink) and its scatter colour and strength (zero strength for an absorbing ink).
struct LiquidSlots {
    float4 absorption[4];
    float4 scatter[4];
};

// The general path's thickness: every absorbing slot, slot 4 too (weights: their mean absorption).
kernel void inkThicknessGeneral(texture2d<float, access::read> ink [[texture(0)]],
                                texture2d<float, access::write> thickness [[texture(1)]],
                                constant float4 &weights [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= ink.get_width() || gid.y >= ink.get_height()) {
        return;
    }
    float4 density = max(ink.read(gid), 0.0f);
    thickness.write(float4(dot(density, weights)), gid);
}

fragment half4 presentFragment(PresentVertex in [[stage_in]],
                               constant RenderUniforms &u [[buffer(0)]],
                               constant LiquidSlots &slots [[buffer(1)]],
                               texture2d<float> scatterField [[texture(4)]],
                               texture2d<float> ink [[texture(0)]],
                               texture2d<float> thickness [[texture(1)]],
                               texture2d<float> grain [[texture(2)]],
                               texture2d<float> surface [[texture(3)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

    // The surface: its normal from the ripple height (central differences, one cell), which bends
    // the view of the background and the ink (refraction) and catches the light (sheen). Flat water
    // changes nothing: the picture is exactly the one without a surface.
    float2 uv = in.uv;
    float sheen = 0.0f;
    if (u.surface.w > 0.0f) {
        float2 cell = u.surfaceTexel.xy;
        float gx = 0.5f * (surface.sample(linearClamp, in.uv + float2(cell.x, 0.0f)).r
                         - surface.sample(linearClamp, in.uv - float2(cell.x, 0.0f)).r);
        float gy = 0.5f * (surface.sample(linearClamp, in.uv + float2(0.0f, cell.y)).r
                         - surface.sample(linearClamp, in.uv - float2(0.0f, cell.y)).r);
        if (gx != 0.0f || gy != 0.0f) {
            float3 normal = normalize(float3(-gx * u.surface.z, -gy * u.surface.z, 1.0f));
            uv += normal.xy * u.surface.x * u.surfaceTexel.zw;
            // Blinn-Phong, broad lobe, above what flat water would show, so only tilts toward the light shine.
            float lobe = pow(saturate(dot(normal, u.surfaceLight.xyz)), 24.0f);
            sheen = max(lobe - u.surfaceLight.w, 0.0f) * u.surface.y;
        }
    }

    float4 density = max(ink.sample(linearClamp, uv), 0.0f);

    // Medium with a soft light from above. The prototype's gradient was in display-encoded
    // values; raising the factor to 2.2 applies the same brightening in linear light.
    float lift = 1.0f + u.medium.w * (1.0f - 2.0f * uv.y);
    float3 colour = u.medium.rgb * pow(lift, 2.2f);

    // Soft studio light: the background brightens toward the light side, by 3% at the corner
    // nearest the light and not at all at the opposite one.
    if (u.lightExtra.x > 0.0f) {
        float2 toLight = u.lightDirection.xy;
        float reach = 0.5f * (fabs(toLight.x) + fabs(toLight.y));
        float side = saturate(0.5f + 0.5f * dot(uv - 0.5f, toLight) / reach);
        colour *= 1.0f + 0.03f * side;
    }
    float3 background = colour;

    // Absorbing inks: Beer-Lambert, so overlapping inks mix like pigment.
    float3 absorbance = density.x * u.absorption0.rgb
                      + density.y * u.absorption1.rgb
                      + density.z * u.absorption2.rgb;
    if (LiquidCarried) {
        absorbance = density.rgb;
    } else if (LiquidGeneral) {
        absorbance = density.x * slots.absorption[0].rgb + density.y * slots.absorption[1].rgb
                   + density.z * slots.absorption[2].rgb + density.w * slots.absorption[3].rgb;
    }
    colour *= exp(-absorbance);

    if (u.lightAmounts.x > 0.0f || u.lightAmounts.y > 0.0f || u.lightAmounts.z > 0.0f) {
        colour = lightInk(colour, background, uv, u, thickness);
    }

    if (LiquidCarried) {
        // The scattering inks' slots, as the palette path's slot 4, one after another in slot order
        // (step D2). An unused slot has zero strength and is skipped, so one slot draws as before.
        float4 scattered = max(scatterField.sample(linearClamp, uv), 0.0f);
        colour = mix(colour, slots.scatter[0].rgb, 1.0f - exp(-scattered.x * slots.scatter[0].w));
        for (int c = 1; c < 4; c++) {
            if (slots.scatter[c].w > 0.0f) {
                colour = mix(colour, slots.scatter[c].rgb, 1.0f - exp(-scattered[c] * slots.scatter[c].w));
            }
        }
    } else if (LiquidGeneral) {
        // Scattering inks: together they blend toward their colours weighted by strength × density,
        // by their summed optical depth (one scattering ink: the palette path's blend).
        float4 depth = density * float4(slots.scatter[0].w, slots.scatter[1].w, slots.scatter[2].w, slots.scatter[3].w);
        float tau = depth.x + depth.y + depth.z + depth.w;
        if (tau > 0.0f) {
            float3 tint = (depth.x * slots.scatter[0].rgb + depth.y * slots.scatter[1].rgb
                         + depth.z * slots.scatter[2].rgb + depth.w * slots.scatter[3].rgb) / tau;
            colour = mix(colour, tint, 1.0f - exp(-tau));
        }
    } else {
        // Scattering ink: blends toward its own colour.
        colour = mix(colour, u.scatter.rgb, 1.0f - exp(-density.w * u.scatter.w));
    }
    colour = saturate(colour + sheen);

    // Grain: fixed per pixel, zero mean, in linear light.
    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = saturate(colour * (1.0f + u.lightAmounts.w * 0.025f * noise));
    }

    float3 encoded = pow(colour, 1.0f / 2.2f);

    // Hover ring: drawn on the picture only, never part of the material. Blended in display-encoded
    // values, so its opacity reads as it does in a design tool. Antialiased over one screen pixel.
    if (u.hover.w > 0.0f) {
        float2 canvasPixel = in.uv * u.hoverStyle.zw;
        float fromLine = fabs(distance(canvasPixel, u.hover.xy) - u.hover.z);
        float cover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * cover);
    }

    // Triangular dither of about one 8-bit step in perceptual space,
    // so smooth gradients stay free of banding on 8-bit panels.
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);

    return half4(half3(colour), 1.0h);
}

// MARK: - Oil on water (top view, step 3.42)

// Must match ShaderTypes.swift.
struct OilRender {
    float4 colour[4];      // each oil's own colour, linear Display P3
    float4 absorbance[4];  // each oil's absorbance per channel at unit thickness
    float4 look;           // lens depth (absorbance scale), lens body, rim brightness, edge darkening
    float4 lens;           // refraction, canvas px of offset per unit of lens slope (px of height per px); lens relief, px of
                           // height per unit of lens height; glow under the lens per unit height; film: the thickness at the edge
    float4 tray;           // mottling, overhead reflection, water tint (0...1), 1 / canvas short side in px
    float4 ol1;            // step OL1: x 1 shades oil as thin clear lenses
};

// Step C5d (docs/16 section 4, option C): the oil carries colour: rgb is its absorbance times its
// amount (Σ K φ) and a its amount φ. Off (the default): exactly the slot path.
// −ln 0.02: the most absorbance the slot path gives a channel (InkPresenter.oilRender).
constant float OilAbsorbanceLimit = 3.912023f;
constant bool OilColourCarriedConstant [[function_constant(18)]];
constant bool OilColourCarried = is_function_constant_defined(OilColourCarriedConstant) ? OilColourCarriedConstant : false;

// The oil fraction φ of an oil field's texel.
static float oilAmount(float4 value)
{
    return OilColourCarried ? value.w : value.x + value.y + value.z + value.w;
}

// The lens height. A floating oil lens is thickest in its middle and thin at its edge, and a big
// lens is thicker than a small one. We read that from the oil fraction blurred at four scales (a
// small pyramid at 1/4, 1/8, 1/16 and 1/32 of the dye grid, about 6, 11, 22 and 45 canvas px a
// cell): at each scale, 2·(blurred φ − ½) is 0 at the edge of a drop much larger than the blur
// and rises inward over about the blur's width, and it stays near 0 for a drop smaller than the
// blur. Their mean rises from the edge to the middle of any drop, over a distance that grows with
// the drop: a dome, steepest near the edge, whose slope still reaches half way in.
kernel void oilLensBase(texture2d<float, access::sample> ink [[texture(0)]],
                        texture2d<float, access::write> base [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= base.get_width() || gid.y >= base.get_height()) {
        return;
    }
    constexpr sampler linear(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 texel = 1.0f / float2(ink.get_width(), ink.get_height());
    float2 uv = (float2(gid) + 0.5f) / float2(base.get_width(), base.get_height());
    float sum = 0.0f;
    for (int k = 0; k < 4; k++) {
        float4 value = ink.sample(linear, uv + texel * float2(k & 1 ? 1.0f : -1.0f, k & 2 ? 1.0f : -1.0f));
        sum += saturate(oilAmount(value));
    }
    base.write(float4(sum * 0.25f), gid);
}

// One level down: a [1 3 3 1] / 8 tent each way over the four source cells around each new cell.
kernel void oilLensDown(texture2d<float, access::read> source [[texture(0)]],
                        texture2d<float, access::write> level [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= level.get_width() || gid.y >= level.get_height()) {
        return;
    }
    int2 size = int2(source.get_width(), source.get_height());
    const float w[4] = {1.0f, 3.0f, 3.0f, 1.0f};
    float sum = 0.0f;
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            int2 p = clamp(int2(gid) * 2 + int2(x - 1, y - 1), int2(0), size - 1);
            sum += w[x] * w[y] * source.read(uint2(p)).x;
        }
    }
    level.write(float4(sum / 64.0f), gid);
}

// A smooth (cubic B-spline) sample from four bilinear ones, so that coarse levels have no creases.
static float4 bsplineWeights(float v)
{
    float4 n = float4(1.0f, 2.0f, 3.0f, 4.0f) - v;
    float4 s = n * n * n;
    float x = s.x;
    float y = s.y - 4.0f * s.x;
    float z = s.z - 4.0f * s.y + 6.0f * s.x;
    return float4(x, y, z, 6.0f - x - y - z) / 6.0f;
}

static float smoothSample(texture2d<float> t, float2 uv)
{
    constexpr sampler linear(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 size = float2(t.get_width(), t.get_height());
    float2 coord = uv * size - 0.5f;
    float2 f = fract(coord);
    coord -= f;
    float4 xc = bsplineWeights(f.x), yc = bsplineWeights(f.y);
    float4 c = coord.xxyy + float2(-0.5f, 1.5f).xyxy;
    float4 s = float4(xc.xz + xc.yw, yc.xz + yc.yw);
    float4 offset = (c + float4(xc.yw, yc.yw) / s) / size.xxyy;
    float s0 = t.sample(linear, offset.xz).x, s1 = t.sample(linear, offset.yz).x;
    float s2 = t.sample(linear, offset.xw).x, s3 = t.sample(linear, offset.yw).x;
    float sx = s.x / (s.x + s.y), sy = s.z / (s.z + s.w);
    return mix(mix(s3, s2, sx), mix(s1, s0, sx), sy);
}

// The lens height at 1/4 of the dye grid: the mean over the four levels (see above), 0...1.
kernel void oilLensHeight(texture2d<float> level0 [[texture(0)]],
                          texture2d<float> level1 [[texture(1)]],
                          texture2d<float> level2 [[texture(2)]],
                          texture2d<float> level3 [[texture(3)]],
                          texture2d<float, access::write> height [[texture(4)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= height.get_width() || gid.y >= height.get_height()) {
        return;
    }
    float2 uv = (float2(gid) + 0.5f) / float2(height.get_width(), height.get_height());
    float h = saturate(2.0f * level0.read(gid).x - 1.0f)
            + saturate(2.0f * smoothSample(level1, uv) - 1.0f)
            + saturate(2.0f * smoothSample(level2, uv) - 1.0f)
            + saturate(2.0f * smoothSample(level3, uv) - 1.0f);
    height.write(float4(0.25f * h), gid);
}

// Value noise, smooth, from a hashed lattice: never repeats across the canvas.
static float latticeHash(int2 p)
{
    uint h = uint(p.x) * 0x8da6b343u ^ uint(p.y) * 0xd8163841u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return float(h >> 8) * (1.0f / 16777216.0f) * 2.0f - 1.0f;
}

static float valueNoise(float2 p)
{
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0f - 2.0f * f);
    int2 c = int2(i);
    return mix(mix(latticeHash(c), latticeHash(c + int2(1, 0)), u.x),
               mix(latticeHash(c + int2(0, 1)), latticeHash(c + int2(1, 1)), u.x), u.y);
}

// The tray's bottom at canvas position `px` (canvas px): glazed porcelain, a gentle large-scale
// light and a faint, low-contrast mottling (three octaves, 420, 170 and 70 px).
static float3 trayBottomOver(float3 medium, float2 px, float2 uv, constant RenderUniforms &u, float mottling)
{
    float3 colour = medium * pow(1.0f + u.medium.w * (1.0f - 2.0f * uv.y), 2.2f);
    float2 toLight = u.lightDirection.xy;
    float reach = 0.5f * (fabs(toLight.x) + fabs(toLight.y));
    colour *= 1.0f + 0.05f * saturate(0.5f + 0.5f * dot(uv - 0.5f, toLight) / reach);
    float mottle = 0.55f * valueNoise(px / 420.0f) + 0.3f * valueNoise(px / 170.0f + 17.3f)
                 + 0.15f * valueNoise(px / 70.0f - 41.7f);
    return colour * (1.0f + mottling * mottle);
}

static float3 trayBottom(float2 px, float2 uv, constant RenderUniforms &u, float mottling)
{
    return trayBottomOver(u.medium.rgb, px, uv, u, mottling);
}

// MARK: Step OL1: oil as thin clear lenses

// A texel's oil per unit of oil: its absorbance K and its colour exp(−K) (carried), or its slots'
// shares mixed (slots).
static void oilColourOf(float4 value, constant OilRender &oil, thread float3 &k, thread float3 &tint)
{
    float phi = max(oilAmount(value), 1e-6f);
    float4 share = value / phi;
    if (OilColourCarried) {
        k = min(share.rgb, OilAbsorbanceLimit);
        tint = exp(-share.rgb);
    } else {
        k = oil.absorbance[0].rgb * share.x + oil.absorbance[1].rgb * share.y
          + oil.absorbance[2].rgb * share.z + oil.absorbance[3].rgb * share.w;
        tint = oil.colour[0].rgb * share.x + oil.colour[1].rgb * share.y
             + oil.colour[2].rgb * share.z + oil.colour[3].rgb * share.w;
    }
}

// Step OL2: one oil sample, canvas px: its oil fraction and its colour per unit of oil.
struct OilProbe {
    float phi;
    float3 k;
    float3 tint;
};

static OilProbe oilProbe(texture2d<float> ink, float2 p, float2 canvasSize, constant OilRender &oil)
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float4 value = ink.sample(linearClamp, p / canvasSize);
    OilProbe probe;
    probe.phi = saturate(oilAmount(value));
    oilColourOf(value, oil, probe.k, probe.tint);
    return probe;
}

// Whether two oils' absorbances are clearly different colours.
static bool otherOil(float3 a, float3 b)
{
    return length(a - b) > 0.12f + 0.15f * max(length(a), length(b));
}

// Whether `q` is still the same body as a pixel of absorbance `k`: oil, and (when `ownColour`) oil of
// its colour.
static bool sameBody(OilProbe q, float3 k, bool ownColour)
{
    return q.phi >= 0.5f && !(ownColour && otherOil(q.k, k));
}

// How far from `p` along `direction` the body goes on, canvas px, from `start` (inside) up to 600:
// coarse steps, then halved three times between the last step in and the first out.
static float bodyRun(texture2d<float> ink, float2 p, float2 direction, float start, float3 k, bool ownColour,
                     float2 canvasSize, constant OilRender &oil)
{
    const float steps[16] = {3.0f, 6.0f, 10.0f, 16.0f, 24.0f, 34.0f, 46.0f, 62.0f, 84.0f, 112.0f, 150.0f,
                             200.0f, 260.0f, 340.0f, 450.0f, 600.0f};
    float last = start;
    for (int i = 0; i < 16; i++) {
        if (steps[i] <= start) {
            continue;
        }
        if (!sameBody(oilProbe(ink, p + direction * steps[i], canvasSize, oil), k, ownColour)) {
            float a = last, b = steps[i];
            for (int n = 0; n < 3; n++) {
                float m = 0.5f * (a + b);
                if (sameBody(oilProbe(ink, p + direction * m, canvasSize, oil), k, ownColour)) {
                    a = m;
                } else {
                    b = m;
                }
            }
            return 0.5f * (a + b);
        }
        last = steps[i];
    }
    return 600.0f;
}

// The water under the oil at canvas px `p`: the tray, tinted, over the base when there is one.
static float3 ol1Water(float2 p, float2 canvasSize, constant RenderUniforms &u, constant OilRender &oil)
{
    float3 medium = u.base.w > 0.0f ? u.base.rgb : u.medium.rgb;
    float3 bottom = trayBottomOver(medium, p, p / canvasSize, u, oil.tray.x);
    return bottom * mix(float3(1.0f), float3(0.93f, 0.97f, 1.0f), oil.tray.z);
}

// Steps OL1 and OL2: each body a thin clear lens over the water, as in macro photos of oil on water.
// Its colour at 0.30 cover in the middle to 0.70 at the edge (less where thin), so the water shows
// through; a dome's light and shade; a bright meniscus and, inside it, a darker band, both sized by
// the body's local radius; one highlight toward the light; what lies beneath seen up to 4 px nearer
// the middle. Two colours merged in one body blend across a soft band with no edge between them; a
// lens of another colour inside a body has its own rim. The edge distances, radius and thickness
// come from the oil field and its lens height; the physics is untouched (oil.ol1.y 0: no dark band,
// for tests).
static half4 ol1Oil(PresentVertex in, constant RenderUniforms &u, constant OilRender &oil, texture2d<float> ink,
                    texture2d<float> grain, texture2d<float> lensHeight, float4 density, float phi, float cover,
                    float h, float2 slope)
{
    float2 uv = in.uv;
    float2 canvasSize = u.hoverStyle.zw;
    float2 px = uv * canvasSize;
    float2 dyePx = u.lightExtra.zw * canvasSize;
    const float3 lum = float3(0.2126f, 0.7152f, 0.0722f);

    float lensThickness = saturate(oil.lens.w + (1.0f - oil.lens.w) * h);
    // Refraction: up to 4 px toward the middle (up the dome), by the thickness.
    float tilt = length(slope);
    float2 inward = tilt > 1e-6f ? slope / tilt : float2(0.0f);
    float2 offset = inward * 4.0f * lensThickness * saturate(tilt * oil.lens.y * 4.0f) * cover;
    float3 water = ol1Water(px, canvasSize, u, oil);
    float3 under = ol1Water(px + offset, canvasSize, u, oil);

    float2 lamp = (px - canvasSize * float2(0.42f, 0.3f)) * oil.tray.w;
    float reflection = oil.tray.y * exp(-dot(lamp, lamp) * 1.2f);
    float3 colour = water;
    if (cover > 1e-3f) {
        // This pixel's own oil colour: that of the purest of the five dye texels at and around it
        // (the one most of a 2.5 px ring agrees with). A bilinear sample on a seam is a mix of the
        // two sides, like neither; a texel is mostly one or the other.
        float3 kHere, tintHere;
        {
            int2 size = int2(ink.get_width(), ink.get_height());
            int2 texel = clamp(int2(uv * float2(size)), int2(0), size - 1);
            const int2 around[5] = {int2(0, 0), int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1)};
            float3 ringK[8];
            bool ringOil[8];
            for (int a = 0; a < 8; a++) {
                float angle = float(a) * (M_PI_F / 4.0f);
                OilProbe q = oilProbe(ink, px + 2.5f * float2(cos(angle), sin(angle)), canvasSize, oil);
                ringK[a] = q.k;
                ringOil[a] = q.phi >= 0.5f;
            }
            float best = -1.0f;
            oilColourOf(density, oil, kHere, tintHere);
            for (int c = 0; c < 5; c++) {
                float4 value = ink.read(uint2(clamp(texel + around[c], int2(0), size - 1)));
                if (oilAmount(value) < 0.5f) {
                    continue;
                }
                float3 k, t;
                oilColourOf(value, oil, k, t);
                float agree = c == 0 ? 0.5f : 0.0f;
                for (int a = 0; a < 8; a++) {
                    agree += ringOil[a] && length(ringK[a] - k) < 0.5f * (0.12f + 0.15f * max(length(ringK[a]), length(k)))
                        ? 1.0f : 0.0f;
                }
                if (agree > best) {
                    best = agree;
                    kHere = k;
                    tintHere = t;
                }
            }
        }

        // The edges near: rings of eight samples at 2.5, 6, 10 and 14 px. On the first ring that
        // reaches water (or oil of another colour), a straight edge at distance d leaves a share
        // s = acos(d / r) / π of the ring outside, so d = r cos(π s); the outside samples' mean
        // direction is the outward normal. Within 2.5 px of the water the oil fraction's own tanh
        // profile places the edge to a fraction of a pixel.
        const float radii[4] = {2.5f, 6.0f, 10.0f, 14.0f};
        float dWater = 16.0f, dColour = 16.0f;
        float2 nWater = float2(0.0f), nColour = float2(0.0f);
        bool nearWater = false, nearColour = false;
        for (int ring = 0; ring < 4 && !(nearWater && nearColour); ring++) {
            float outW = 0.0f, outC = 0.0f;
            float2 sumW = float2(0.0f), sumC = float2(0.0f);
            for (int a = 0; a < 8; a++) {
                float angle = (float(a) + 0.5f * float(ring & 1)) * (M_PI_F / 4.0f);
                float2 direction = float2(cos(angle), sin(angle));
                OilProbe q = oilProbe(ink, px + radii[ring] * direction, canvasSize, oil);
                if (q.phi < 0.5f) {
                    outW += 1.0f;
                    sumW += direction;
                } else if (otherOil(q.k, kHere)) {
                    outC += 1.0f;
                    sumC += direction;
                }
            }
            if (!nearWater && outW > 0.0f) {
                nearWater = true;
                nWater = sumW;
                dWater = max(radii[ring] * cos(M_PI_F * outW / 8.0f), 0.0f);
                if (ring == 0) {
                    float x = atanh(clamp(2.0f * phi - 1.0f, -0.999f, 0.999f)) * max(dyePx.x, dyePx.y);
                    dWater = min(dWater, max(x + 0.5f * max(dyePx.x, dyePx.y), 0.0f));
                }
            }
            if (!nearColour && outC > 0.0f) {
                nearColour = true;
                nColour = sumC;
                dColour = max(radii[ring] * cos(M_PI_F * outC / 8.0f), 0.0f);
            }
        }

        // Oil with no water within 2.5 px is all oil: a thin film or pocket left where two bodies
        // merged (oil fraction a little over ½) shows no water through it. Real edges keep their
        // soft cover.
        if (!nearWater || dWater > 2.5f) {
            cover = 1.0f;
        }

        // Near another colour: is this a lens inside another body (its own colour little of a ring
        // 80 px round), or one side of a seam between merged bodies (each side a good share)? A
        // scrap of one colour folded into the other beside its own body counts as seam, and blends.
        float inner = 0.0f, blendOther = 0.0f;
        float3 outerTint = tintHere;
        if (nearColour) {
            float own = 0.0f, other = 0.0f, seen = 0.0f;
            float3 otherSum = float3(0.0f);
            float3 ringK[16];
            for (int a = 0; a < 16; a++) {
                float angle = float(a) * (M_PI_F / 8.0f);
                OilProbe q = oilProbe(ink, px + 80.0f * float2(cos(angle), sin(angle)), canvasSize, oil);
                if (q.phi < 0.5f) {
                    continue;
                }
                ringK[int(seen)] = q.k;
                seen += 1.0f;
                if (otherOil(q.k, kHere)) {
                    other += 1.0f;
                    otherSum += q.tint;
                } else {
                    own += 1.0f;
                }
            }
            inner = 1.0f - smoothstep(0.12f, 0.22f, own / 16.0f);
            blendOther = smoothstep(0.2f, 0.32f, other / 16.0f) * (1.0f - inner);
            // A mix of the colours around (on the line between the two most different of them) is
            // where they met and folded together, not a lens of its own: it blends.
            if (seen >= 2.0f) {
                float3 c1 = ringK[0], c2 = ringK[0];
                float spread = 0.0f;
                for (int a = 1; a < int(seen); a++) {
                    float apart = length(ringK[a] - c1);
                    if (apart > spread) {
                        spread = apart;
                        c2 = ringK[a];
                    }
                }
                float3 segment = c2 - c1;
                float along = saturate(dot(kHere - c1, segment) / max(dot(segment, segment), 1e-6f));
                float off = length(kHere - (c1 + along * segment));
                if (otherOil(c1, c2) && off < 0.12f + 0.15f * length(kHere)) {
                    inner = 0.0f;
                    blendOther = 1.0f;
                }
            }
            outerTint = other > 0.0f ? otherSum / other : tintHere;
        }
        bool lensInside = inner > 0.5f && dColour < dWater;

        // The edge this pixel belongs to, its outward normal, and how far in the body runs: the
        // local radius is half the chord through the pixel along the normal.
        float thickness = saturate(oil.lens.w + (1.0f - oil.lens.w) * h);
        float2 tiltDirection = length(slope) > 1e-6f ? -normalize(slope) : float2(0.0f, -1.0f);
        bool near = lensInside ? nearColour : nearWater;
        float2 nOut = lensInside ? nColour : nWater;
        nOut = near && length(nOut) > 1e-3f ? normalize(nOut) : tiltDirection;
        float d = lensInside ? dColour : dWater;
        if (!near) {
            d = bodyRun(ink, px, nOut, 16.0f, kHere, lensInside, canvasSize, oil);
        }
        float run = bodyRun(ink, px, -nOut, 0.0f, kHere, lensInside, canvasSize, oil);
        float r = 0.5f * (d + run);

        // The colour: where two colours meet in one body they blend across a band 10 to 24 px wide
        // (wider where thicker): the mean over a disc half the band round, oil of the other colour
        // counted only on a seam (never a lens inside, nor around one).
        float3 tint = tintHere;
        float bandWidth = mix(10.0f, 24.0f, thickness);
        if (nearColour && blendOther > 0.0f && dColour < 0.5f * bandWidth + 1.0f) {
            float3 sum = tintHere;
            float weight = 1.0f;
            for (int ring = 1; ring <= 2; ring++) {
                for (int a = 0; a < 8; a++) {
                    float angle = (float(a) + 0.5f * float(ring)) * (M_PI_F / 4.0f);
                    OilProbe q = oilProbe(ink, px + 0.25f * float(ring) * bandWidth * float2(cos(angle), sin(angle)),
                                          canvasSize, oil);
                    if (q.phi < 0.5f) {
                        continue;
                    }
                    float w = otherOil(q.k, kHere) ? blendOther : 1.0f;
                    sum += w * q.tint;
                    weight += w;
                }
            }
            tint = sum / weight;
        }

        // Opacity: 0.30 in the middle to 0.70 at the edge, over the outer 30% of the radius (as
        // Fresnel), less where the oil is thin. A lens inside a body sees that body beneath it.
        float fresnel = 1.0f - smoothstep(0.0f, 0.3f * r, d);
        float alpha = mix(0.30f, 0.70f, fresnel * fresnel) * mix(0.55f, 1.0f, thickness);
        float3 beneath = lensInside ? mix(under, outerTint, 0.3f * mix(0.55f, 1.0f, thickness)) : under;
        float3 body = mix(beneath, tint, alpha);

        // A dome: lighter on the side toward the light (up to 8%), darker away (up to 10%), by the
        // edge distance.
        float2 toLight = u.lightDirection.xy;
        float facing = dot(nOut, toLight);
        float rim01 = 1.0f - smoothstep(0.0f, 0.6f * r, d);
        body *= 1.0f + 0.08f * max(facing, 0.0f) * rim01 - 0.10f * max(-facing, 0.0f) * rim01;

        // The meniscus and the darker band inside it, by the local radius: r ≥ 80 a 2.5 px rim and a
        // 12 px band at 0.22; 24 to 80 px, 1.5 to 2.5 px and 4 to 12 px at 0.15; under 24, a 1 px rim
        // and no band. A lens inside another body has its rim only.
        float rimWidth, band, bandStrength;
        if (r >= 80.0f) {
            rimWidth = 2.5f;
            band = 12.0f;
            bandStrength = 0.22f;
        } else if (r >= 24.0f) {
            float t = (r - 24.0f) / 56.0f;
            rimWidth = 1.5f + t;
            band = 4.0f + 8.0f * t;
            bandStrength = 0.15f;
        } else {
            rimWidth = 1.0f;
            band = 0.0f;
            bandStrength = 0.0f;
        }
        if (lensInside || oil.ol1.y <= 0.0f) {
            bandStrength = 0.0f;
        }
        if (bandStrength > 0.0f) {
            float fade = min(3.0f, 0.5f * band);
            float inBand = smoothstep(rimWidth - 0.5f, rimWidth + 1.0f, d)
                         * (1.0f - smoothstep(rimWidth + band - fade, rimWidth + band, d));
            body *= 1.0f - bandStrength * inBand;
        }

        // One highlight per body of r ≥ 24, where its dome (the lens height, which is as smooth
        // as the body and as big as it up to about 90 px) turns toward the light: Blinn-Phong on the
        // dome's normal. On a pale body pure white at 0.9 with a faint cool tint around it.
        if (r >= 24.0f) {
            float3 normal = normalize(float3(-slope * oil.lens.y * 6.0f, 1.0f));
            float3 light = normalize(float3(toLight * u.lightDirection.z, u.lightDirection.w));
            float3 halfway = normalize(light + float3(0.0f, 0.0f, 1.0f));
            float facingHalf = saturate(dot(normal, halfway));
            float spec = pow(facingHalf, 90.0f) * smoothstep(24.0f, 30.0f, r);
            float pale = smoothstep(0.55f, 0.75f, dot(tint, lum));
            float halo = pow(facingHalf, 18.0f) * pale * smoothstep(24.0f, 30.0f, r);
            body = mix(body, body * float3(0.9f, 0.96f, 1.06f), 0.35f * halo * (1.0f - spec));
            body = mix(body, float3(1.0f), mix(0.6f, 0.9f, pale) * spec);
        }

        // The meniscus: the oil's own colour 40% toward white.
        float rim = 1.0f - smoothstep(rimWidth - 0.6f, rimWidth + 0.6f, d);
        body = mix(body, mix(tintHere, float3(1.0f), 0.4f), 0.9f * rim);
        colour = mix(water, body, cover);
    }
    // The overhead reflection: on a base it scales the bare water (step BC2), on the oil it adds.
    if (u.base.w > 0.0f) {
        float own = max(dot(trayBottom(px, uv, u, oil.tray.x), lum), 1e-3f);
        colour += reflection * cover + water * (reflection / own) * (1.0f - cover);
    } else {
        colour += reflection;
    }

    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = colour * (1.0f + u.lightAmounts.w * 0.025f * noise);
    }
    float3 encoded = pow(saturate(colour), 1.0f / 2.2f);
    if (u.hover.w > 0.0f) {
        float fromLine = fabs(distance(px, u.hover.xy) - u.hover.z);
        float hoverCover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * hoverCover);
    }
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);
    return half4(half3(colour), 1.0h);
}

// Water seen from above in a porcelain tray, and oil lenses on it: each lens is see-through. The
// tray bottom under it is seen through its curved top, shifted toward its middle (magnified) by the
// lens slope; the light through it is absorbed by the oil's colour in proportion to its thickness
// (Beer-Lambert), so the thick middle is rich and the thin edge light; it gathers a little light
// toward the middle (glow). A bright thin specular rim sits on the edge facing the light, and a
// thin darker ring just inside the edge, where the steep surface bends light away. No outlines: the
// rim and ring follow the oil fraction's own slope.
fragment half4 oilFragment(PresentVertex in [[stage_in]],
                           constant RenderUniforms &u [[buffer(0)]],
                           constant OilRender &oil [[buffer(1)]],
                           texture2d<float> ink [[texture(0)]],
                           texture2d<float> grain [[texture(2)]],
                           texture2d<float> lensHeight [[texture(4)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float2 texel = u.lightExtra.zw;
    float2 canvasSize = u.hoverStyle.zw;
    float2 px = uv * canvasSize;

    float4 density = max(ink.sample(linearClamp, uv), 0.0f);
    float phi = oilAmount(density);
    float cover = saturate(phi);

    // The lens: height (0...1) and its slope per canvas px, from the smooth height field.
    float2 step = 2.0f / float2(lensHeight.get_width(), lensHeight.get_height());
    float h = 0.0f;
    float2 slope = float2(0.0f);
    if (cover > 0.0f) {
        h = smoothSample(lensHeight, uv);
        float hx = smoothSample(lensHeight, uv + float2(step.x, 0.0f)) - smoothSample(lensHeight, uv - float2(step.x, 0.0f));
        float hy = smoothSample(lensHeight, uv + float2(0.0f, step.y)) - smoothSample(lensHeight, uv - float2(0.0f, step.y));
        slope = float2(hx, hy) / (2.0f * step * canvasSize);
    }
    if (oil.ol1.x > 0.0f) {
        return ol1Oil(in, u, oil, ink, grain, lensHeight, density, phi, cover, h, slope);
    }
    // Refraction: the bottom is seen from nearer the middle (the slope points inward), by the
    // surface tilt (relief × slope) times the refraction, only where there is oil.
    float2 offset = oil.lens.x * oil.lens.y * slope * cover;
    float3 bottom = trayBottom(px + offset, (px + offset) / canvasSize, u, oil.tray.x);
    // The water's faint cool tint.
    float3 water = bottom * mix(float3(1.0f), float3(0.93f, 0.97f, 1.0f), oil.tray.z);

    float3 colour = water;
    if (cover > 1e-3f) {
        float4 share = density / max(phi, 1e-6f);
        float3 tint, absorbance;
        if (OilColourCarried) {
            // Carried (step C5d): the oil's mean absorbance per unit of oil, its colour exp(−K);
            // the lens's absorbance is held to the slots' limit (a colour channel of 0.02).
            float3 k = share.rgb;
            tint = exp(-k);
            absorbance = min(k, OilAbsorbanceLimit);
        } else {
            tint = oil.colour[0].rgb * share.x + oil.colour[1].rgb * share.y
                 + oil.colour[2].rgb * share.z + oil.colour[3].rgb * share.w;
            absorbance = oil.absorbance[0].rgb * share.x + oil.absorbance[1].rgb * share.y
                       + oil.absorbance[2].rgb * share.z + oil.absorbance[3].rgb * share.w;
        }
        float thickness = oil.lens.w + (1.0f - oil.lens.w) * h;
        float3 lens = water * exp(-oil.look.x * thickness * absorbance);
        lens = mix(lens, tint * dot(water, float3(0.2126f, 0.7152f, 0.0722f)), oil.look.y * thickness);
        lens *= 1.0f + oil.lens.z * h;

        // The darker ring: oil just inside the edge (within about 4 px), from the oil 3 dye
        // texels around.
        float around = 0.0f;
        for (int k = 0; k < 8; k++) {
            float angle = float(k) * (M_PI_F / 4.0f);
            float4 value = ink.sample(linearClamp, uv + 3.0f * texel * float2(cos(angle), sin(angle)));
            around += saturate(oilAmount(value));
        }
        float ring = smoothstep(0.6f, 1.0f, cover) * saturate(1.6f * (1.0f - around / 8.0f));
        lens *= 1.0f - oil.look.w * ring;
        colour = mix(water, lens, cover);
    }
    // A very soft broad reflection of an overhead light on the water.
    float2 lamp = (px - canvasSize * float2(0.42f, 0.3f)) * oil.tray.w;
    float reflection = oil.tray.y * exp(-dot(lamp, lamp) * 1.2f);
    float3 baseWater = water;
    if (u.base.w > 0.0f) {
        // Step BC1: the oil as over its own water, composited over the canvas base by its cover:
        // the base shows where there is no oil, and a light oil stays light on a dark base.
        float3 baseBottom = trayBottomOver(u.base.rgb, px + offset, (px + offset) / canvasSize, u, oil.tray.x);
        baseWater = baseBottom * mix(float3(1.0f), float3(0.93f, 0.97f, 1.0f), oil.tray.z);
        colour += (baseWater - water) * (1.0f - cover);
    }

    // The specular rim: the oil fraction's slope, highest on the interface (a sharp interface's
    // steepest slope is about 0.55 per dye texel), on the side whose edge faces the light.
    float4 r = ink.sample(linearClamp, uv + float2(texel.x, 0.0f));
    float4 l = ink.sample(linearClamp, uv - float2(texel.x, 0.0f));
    float4 d = ink.sample(linearClamp, uv + float2(0.0f, texel.y));
    float4 t = ink.sample(linearClamp, uv - float2(0.0f, texel.y));
    float2 grad = OilColourCarried ? 0.5f * float2(r.w - l.w, d.w - t.w)
                                   : 0.5f * float2(dot(r - l, float4(1.0f)), dot(d - t, float4(1.0f)));
    float steep = length(grad);
    if (steep > 1e-3f) {
        float edge = pow(saturate(steep / 0.45f), 2.0f);
        float facing = saturate(dot(-grad / steep, u.lightDirection.xy));
        colour += oil.look.z * edge * (0.15f + 0.85f * facing * facing);
    }

    if (u.base.w > 0.0f) {
        // Step BC2: on a base, the overhead reflection scales the bare water instead of lifting it
        // (by its share of the material's own water there, so a light base looks as before and a
        // dark one stays dark); on the oil it is added as before.
        float own = max(dot(water, float3(0.2126f, 0.7152f, 0.0722f)), 1e-3f);
        colour += reflection * cover + baseWater * (reflection / own) * (1.0f - cover);
    } else {
        colour += reflection;
    }

    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = colour * (1.0f + u.lightAmounts.w * 0.025f * noise);
    }
    float3 encoded = pow(saturate(colour), 1.0f / 2.2f);
    if (u.hover.w > 0.0f) {
        float fromLine = fabs(distance(px, u.hover.xy) - u.hover.z);
        float hoverCover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * hoverCover);
    }
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);
    return half4(half3(colour), 1.0h);
}

// MARK: - Marbling (top view, step 3.43)

// Must match ShaderTypes.swift.
struct MarblingRender {
    float4 tray;        // mottling, overhead reflection, water tint, 1 / canvas short side
    float4 look;        // sheen: how much of the overhead light the paint film reflects
};

// Marbling: paint films on thickened water in the 3.42 tray. The live picture holds per canvas px
// its colour index, a second one at its edges and how much of the px that one covers (written by
// marblingResolve). Paint is flat and opaque, with a faint sheen of the overhead light; between
// px the colours blend bilinearly, so an edge is antialiased over about one px.
fragment half4 marblingFragment(PresentVertex in [[stage_in]],
                                constant RenderUniforms &u [[buffer(0)]],
                                constant MarblingRender &marbling [[buffer(1)]],
                                constant float4 *table [[buffer(2)]],   // step C3: 256 colours, linear Display P3; index 0 the bath
                                texture2d<uint> live [[texture(0)]],
                                texture2d<float> grain [[texture(2)]])
{
    float2 uv = in.uv;
    float2 canvasSize = u.hoverStyle.zw;
    float2 px = uv * canvasSize;

    float3 bottom = trayBottom(px, uv, u, marbling.tray.x);
    float3 water = bottom * mix(float3(1.0f), float3(0.93f, 0.97f, 1.0f), marbling.tray.z);
    float2 lamp = (px - canvasSize * float2(0.42f, 0.3f)) * marbling.tray.w;
    float reflection = marbling.tray.y * exp(-dot(lamp, lamp) * 1.2f);

    // Bilinear over the four px around this point, each px its two colours mixed by coverage.
    float2 size = float2(live.get_width(), live.get_height());
    float2 coord = uv * size - 0.5f;
    float2 f = fract(coord);
    int2 c = int2(floor(coord));
    float3 colour = float3(0.0f);
    for (int k = 0; k < 4; k++) {
        int2 offset = int2(k & 1, k >> 1);
        uint4 texel = live.read(uint2(clamp(c + offset, int2(0), int2(size) - 1)));
        float3 first = texel.x == 0u ? water : table[texel.x].rgb * (1.0f + marbling.look.x * reflection * 8.0f);
        float3 second = texel.y == 0u ? water : table[texel.y].rgb * (1.0f + marbling.look.x * reflection * 8.0f);
        float3 mixed = mix(first, second, float(texel.z) / 255.0f);
        float2 w = mix(1.0f - f, f, float2(offset));
        colour += mixed * w.x * w.y;
    }
    colour += reflection;

    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = colour * (1.0f + u.lightAmounts.w * 0.025f * noise);
    }
    float3 encoded = pow(saturate(colour), 1.0f / 2.2f);
    if (u.hover.w > 0.0f) {
        float fromLine = fabs(distance(px, u.hover.xy) - u.hover.z);
        float hoverCover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * hoverCover);
    }
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);
    return half4(half3(colour), 1.0h);
}

// MARK: - Paper (surfaces seen from above, step 3.15)

// The paper's tooth in the light, made once per paper and light (not per frame): how much brighter
// or darker each texel is than flat paper, from its normal (central differences of the height).
// surface.x = relief (slope per unit of paper height per texel).
constant float FibreShade = 0.12f;

kernel void paperShade(texture2d<float, access::read> paper [[texture(0)]],
                       texture2d<float, access::write> shade [[texture(1)]],
                       texture2d<float, access::read> fibres [[texture(2)]],
                       constant RenderUniforms &u [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]])
{
    uint width = paper.get_width(), height = paper.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    uint2 left = uint2(gid.x > 0 ? gid.x - 1 : 0, gid.y), right = uint2(min(gid.x + 1, width - 1), gid.y);
    uint2 up = uint2(gid.x, gid.y > 0 ? gid.y - 1 : 0), down = uint2(gid.x, min(gid.y + 1, height - 1));
    float px = 0.5f * (paper.read(right).r - paper.read(left).r);
    float py = 0.5f * (paper.read(down).r - paper.read(up).r);
    float3 normal = normalize(float3(-px * u.surface.x, -py * u.surface.x, 1.0f));
    float3 light = float3(u.lightDirection.xy * u.lightDirection.z, u.lightDirection.w);
    // Long fibres (step 3.25, rice paper) read slightly darker than the paper around them.
    shade.write(float4(dot(normal, light) - light.z - FibreShade * fibres.read(gid).r), gid);
}

// The paper's colour lit softly by its tooth, seen through the pigment settled on it and the
// pigment in the water (Beer-Lambert for slots 1 to 3, scatter for slot 4); wet paper slightly
// darker, standing water with a small sheen. Uniforms as for the liquids, with: medium = paper
// colour; surface.y = sheen intensity, surface.z = water slope per unit of water depth per texel;
// surfaceTexel.xy = one texel. Five samples a pixel: shade, water, dampness and both pigments.
// Silk's resist line (step 3.39): its relief (slope per unit of resist per texel), how strongly
// that relief is lit, and its sheen in linear light.
constant float ResistRelief = 0.6f;
// The pencil's graphite (step 3.48), HB: absorbance at full density (a cool dark grey, about L* 40
// on the papers), the density over which it burnishes, and its sheen (linear light per unit of the
// light's grazing, at the default shading 0.55) and that sheen's slightly cool colour.
constant float3 GraphiteAbsorption = float3(2.6f, 2.53f, 2.37f);
constant float2 GraphiteBurnish = float2(0.45f, 0.8f);
constant float GraphiteSheen = 0.03f;
constant float3 GraphiteSheenColour = float3(0.92f, 0.96f, 1.0f);
// The pen's India ink (step 3.47): carbon black in a warm binder, near-black and slightly warm.
// Absorbance per unit of density (linear Display P3; blue a little more than red, so a thin line
// reads warm) and the absorbance it saturates at (its masstone). Must match PenModel.indiaInk.
constant float3 IndiaInkAbsorption = float3(4.6f, 4.75f, 5.0f);
constant float3 IndiaInkSaturation = float3(4.6f, 4.75f, 5.0f);
constant float ResistShade = 0.5f;
constant float ResistSheen = 0.04f;

// Empty channels (step 3.58): while no pen ink, graphite or resist line has been laid since the last
// clear, the picture is built without reading them. A zero channel adds exactly nothing, so the
// pixels are the same bits. Built with all three by default.
constant bool PaperPenConstant [[function_constant(10)]];
constant bool PaperGraphiteConstant [[function_constant(11)]];
constant bool PaperResistConstant [[function_constant(12)]];
constant bool PaperHasPen = is_function_constant_defined(PaperPenConstant) ? PaperPenConstant : true;
constant bool PaperHasGraphite = is_function_constant_defined(PaperGraphiteConstant) ? PaperGraphiteConstant : true;
constant bool PaperHasResist = is_function_constant_defined(PaperResistConstant) ? PaperResistConstant : true;
// Step C4b: free colour on paper. General slots (a slot given a free colour may absorb in slot 4 or
// scatter in slots 1 to 3), the locked paint's four frozen channels (after the first lock) and the
// folded absorbance (after the first fold). Off: the picture exactly as before.
constant bool PaperGeneralConstant [[function_constant(13)]];
constant bool PaperLockedConstant [[function_constant(14)]];
constant bool PaperFoldedConstant [[function_constant(15)]];
constant bool PaperGeneral = is_function_constant_defined(PaperGeneralConstant) ? PaperGeneralConstant : true;
constant bool PaperLocked = is_function_constant_defined(PaperLockedConstant) ? PaperLockedConstant : true;
constant bool PaperFolded = is_function_constant_defined(PaperFoldedConstant) ? PaperFoldedConstant : true;

// The paper's slots (step C4b; PaperSlots in PaperPresenter.swift): per live slot its absorption
// (−ln of its colour), the absorbance its masstone saturates at, and its scatter colour and
// strength; then the same for the four locked channels.
struct PaperSlots {
    float4 absorption[4];
    float4 saturation[4];
    float4 scatter[4];
    float4 lockedAbsorption[4];
    float4 lockedSaturation[4];
    float4 lockedScatter[4];
    // Separations (step C4c): x 1 draws only the folded cells whose dominant colour is index y
    // (y below 1: none); x 0 draws the folded absorbance whole.
    float4 foldedView;
};

fragment half4 paperFragment(PresentVertex in [[stage_in]],
                             constant RenderUniforms &u [[buffer(0)]],
                             texture2d<float> shade [[texture(0)]],
                             texture2d<float> water [[texture(1)]],
                             texture2d<float> damp [[texture(2)]],
                             texture2d<float> pigment [[texture(3)]],
                             texture2d<float> deposit [[texture(4)]],
                             texture2d<float> grain [[texture(5)]],
                             texture2d<float> resist [[texture(6)]],
                             texture2d<float> pen [[texture(7)]],
                             texture2d<float> graphite [[texture(8)]],
                             constant float4 &resistColour [[buffer(1)]],
                             constant PaperSlots &slots [[buffer(2)]],
                             texture2d<float> locked [[texture(9)]],
                             texture2d<float> folded [[texture(10)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 colour = u.medium.rgb;
    if (u.lightExtra.x > 0.0f) {
        float2 toLight = u.lightDirection.xy;
        float reach = 0.5f * (fabs(toLight.x) + fabs(toLight.y));
        float side = saturate(0.5f + 0.5f * dot(uv - 0.5f, toLight) / reach);
        colour *= 1.0f + 0.03f * side;
    }

    float depth = water.sample(linearClamp, uv).r;
    float wet = saturate(depth / 0.1f);

    // The tooth in the light: soft, a few percent either way, flattened where water fills it.
    float relit = shade.sample(linearClamp, uv).r;
    colour *= 1.0f + u.lightAmounts.x * 0.6f * relit * (1.0f - 0.7f * wet);

    // Pigment, settled and in the water. Wet pigment reads deeper than the same pigment dried (the
    // water's surface fills the paper's pores, so less light scatters back unabsorbed): watercolour
    // dries lighter than it looks wet (step 3.16).
    float4 density = max(deposit.sample(linearClamp, uv), 0.0f) + 1.15f * max(pigment.sample(linearClamp, uv), 0.0f);
    // Each slot saturates at its masstone; mixed slots still combine subtractively (step 3.21).
    float3 absorbance = saturated(density.x * slots.absorption[0].rgb, slots.saturation[0].rgb)
        + saturated(density.y * slots.absorption[1].rgb, slots.saturation[1].rgb)
        + saturated(density.z * slots.absorption[2].rgb, slots.saturation[2].rgb);
    // A free colour in slot 4 that absorbs (step C4b).
    if (PaperGeneral) {
        absorbance += saturated(density.w * slots.absorption[3].rgb, slots.saturation[3].rgb);
    }
    // Locked paint (step C4b): four frozen channels, each its own colour, sampled and saturated as
    // the live slots are; then the folded absorbance of older locked colours.
    float4 lockedDensity = 0.0f;
    if (PaperLocked) {
        lockedDensity = max(locked.sample(linearClamp, uv), 0.0f);
        for (int m = 0; m < 4; m++) {
            absorbance += saturated(lockedDensity[m] * slots.lockedAbsorption[m].rgb, slots.lockedSaturation[m].rgb);
        }
    }
    if (PaperFolded) {
        float3 foldedAbsorbance = max(folded.sample(linearClamp, uv).rgb, 0.0f);
        if (slots.foldedView.x != 0.0f) {
            // A separation: a cell shared by folded colours goes to its dominant one.
            constexpr sampler nearestClamp(filter::nearest, address::clamp_to_edge);
            float dominant = folded.sample(nearestClamp, uv).a;
            foldedAbsorbance = fabs(dominant - slots.foldedView.y) < 0.5f ? foldedAbsorbance : 0.0f;
        }
        absorbance += foldedAbsorbance;
    }
    // The pen's India ink (step 3.47), from its own channel: settled (y) and in the water (x).
    // Only where there is ink (step R1): a zero term still let fast math order the sum otherwise,
    // so a picture reading an empty pen channel was one half-float step off on a few pixels.
    if (PaperHasPen) {
        float2 ink = max(pen.sample(linearClamp, uv).rg, 0.0f);
        if (ink.x > 0.0f || ink.y > 0.0f) {
            absorbance += saturated((ink.y + 1.15f * ink.x) * IndiaInkAbsorption, IndiaInkSaturation);
        }
    }
    // The pencil's graphite (step 3.48): a cool dark grey, in the paper under any wash.
    float lead = PaperHasGraphite ? saturate(graphite.sample(linearClamp, uv).r) : 0.0f;
    if (PaperHasGraphite) {
        absorbance += lead * GraphiteAbsorption;
    }
    colour *= exp(-absorbance);
    // Locked scattering colours, then live ones in slots 1 to 3 (step C4b), then slot 4's.
    if (PaperLocked) {
        for (int m = 0; m < 4; m++) {
            colour = mix(colour, slots.lockedScatter[m].rgb, 1.0f - exp(-lockedDensity[m] * slots.lockedScatter[m].w));
        }
    }
    if (PaperGeneral) {
        for (int i = 0; i < 3; i++) {
            colour = mix(colour, slots.scatter[i].rgb, 1.0f - exp(-density[i] * slots.scatter[i].w));
        }
    }
    colour = mix(colour, slots.scatter[3].rgb, 1.0f - exp(-density.w * slots.scatter[3].w));

    // Burnished graphite (dense, pressed smooth) has a faint metallic sheen: it catches the light
    // when the light comes at an angle (the cosine of its elevation), none when it is head-on.
    if (PaperHasGraphite) {
        float burnish = smoothstep(GraphiteBurnish.x, GraphiteBurnish.y, lead);
        colour += GraphiteSheen * burnish * u.lightDirection.z * GraphiteSheenColour * u.lightAmounts.x / 0.55f;
    }

    // Wet paper is a little darker; damp paper without standing water a little less so.
    float dampness = damp.sample(linearClamp, uv).r;
    colour *= 1.0f - 0.08f * max(wet, 0.5f * dampness);

    // Sheen: standing water curves at its edge and follows the tooth; where it tilts toward the
    // light it catches a small highlight. The water's slope comes from the screen-space derivatives
    // of its depth, converted to texels.
    float sheen = 0.0f;
    if (u.surface.y > 0.0f) {
        float2 texelsPerPixel = float2(dfdx(uv.x), dfdy(uv.y)) / u.surfaceTexel.xy;
        float2 slope = float2(dfdx(depth), dfdy(depth)) / max(texelsPerPixel, 1e-4f) * u.surface.z;
        float3 normal = normalize(float3(-slope, 1.0f));
        float lobe = pow(saturate(dot(normal, u.surfaceLight.xyz)), 24.0f);
        sheen = wet * u.surface.y * (0.5f + lobe * 4.0f) * saturate(1.0f + 2.0f * relit);
    }
    colour = saturate(colour + sheen);

    // Silk's resist line (step 3.39): clear gutta standing a little proud of the silk. No colour of
    // its own (the dye never reaches it); its rounded top is lit by its slope and carries a faint
    // sheen. The derivatives are taken everywhere (they need the whole quad); paper has none.
    float line = PaperHasResist ? resist.sample(linearClamp, uv).r : 0.0f;
    float2 lineTexels = float2(dfdx(uv.x), dfdy(uv.y)) / u.surfaceTexel.xy;
    float2 lineSlope = float2(dfdx(line), dfdy(line)) / max(lineTexels, 1e-4f) * ResistRelief;
    if (PaperHasResist && line > 0.0f) {
        float3 normal = normalize(float3(-lineSlope, 1.0f));
        float3 light = float3(u.lightDirection.xy * u.lightDirection.z, u.lightDirection.w);
        float lit = dot(normal, light) - light.z;
        float lobe = pow(saturate(dot(normal, u.surfaceLight.xyz)), 32.0f);
        // A coloured gutta (step 4.3, resistColour.a 1) covers the silk with its own colour first.
        if (resistColour.a > 0.0f) {
            colour = mix(colour, resistColour.rgb, saturate(line * 2.0f));
        }
        colour = saturate(colour * (1.0f + ResistShade * lit * line) + ResistSheen * line * (0.3f + lobe));
    }

    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = saturate(colour * (1.0f + u.lightAmounts.w * 0.025f * noise));
    }

    float3 encoded = pow(colour, 1.0f / 2.2f);
    if (u.hover.w > 0.0f) {
        float2 canvasPixel = in.uv * u.hoverStyle.zw;
        float fromLine = fabs(distance(canvasPixel, u.hover.xy) - u.hover.z);
        float cover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * cover);
    }
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);
    return half4(half3(colour), 1.0h);
}

// MARK: - Paint on canvas (step 3.28)

// The canvas and the paint on it as one relief, lit: the weave (0...1, times surface.x canvas px
// high) sinks under the paint as it thickens, the paint (height in canvas px, times surface.z)
// stands on it. Uniforms as for the liquids, with: medium = primed canvas colour; surface.x =
// weave height in canvas px, y = sheen intensity, z = paint relief, w = cover depth (canvas px);
// surfaceTexel.xy = one cell in uv; lightExtra.y = cells per canvas px; surfaceLight = half vector.
constant float PaintGloss = 0.08f;

static float paintRelief(texture2d<float> weave, texture2d<float> height, float2 uv, constant RenderUniforms &u)
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float h = max(height.sample(linearClamp, uv).r, 0.0f);
    // Paint fills the weave's valleys first: thick paint hides it.
    float level = exp(-h / max(2.0f * u.surface.w, 1e-3f));
    return u.surface.x * weave.sample(linearClamp, uv).r * level + u.surface.z * h;
}

fragment half4 paintFragment(PresentVertex in [[stage_in]],
                             constant RenderUniforms &u [[buffer(0)]],
                             texture2d<float> weave [[texture(0)]],
                             texture2d<float> height [[texture(1)]],
                             texture2d<float> paint [[texture(2)]],
                             texture2d<float> grain [[texture(3)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float h = max(height.sample(linearClamp, uv).r, 0.0f);
    float4 painted = paint.sample(linearClamp, uv);
    // Opaque paint covers what is below by its thickness; thin paint lets the canvas show.
    float cover = 1.0f - exp(-h / max(u.surface.w, 1e-4f));
    float3 colour = mix(u.medium.rgb, painted.rgb, cover);

    // The relief's normal: central differences one cell apart, as slope per canvas px.
    float2 cell = u.surfaceTexel.xy;
    float gx = paintRelief(weave, height, uv + float2(cell.x, 0.0f), u) - paintRelief(weave, height, uv - float2(cell.x, 0.0f), u);
    float gy = paintRelief(weave, height, uv + float2(0.0f, cell.y), u) - paintRelief(weave, height, uv - float2(0.0f, cell.y), u);
    float2 slope = 0.5f * float2(gx, gy) * u.lightExtra.y;
    float3 normal = normalize(float3(-slope, 1.0f));
    float3 light = float3(u.lightDirection.xy * u.lightDirection.z, u.lightDirection.w);
    float lambert = max(dot(normal, light), 0.0f) / max(light.z, 1e-3f);
    colour *= max(mix(1.0f, lambert, u.lightAmounts.x), 0.0f);

    if (u.lightExtra.x > 0.0f) {
        float2 toLight = u.lightDirection.xy;
        float reach = 0.5f * (fabs(toLight.x) + fabs(toLight.y));
        float side = saturate(0.5f + 0.5f * dot(uv - 0.5f, toLight) / reach);
        colour *= 1.0f + 0.03f * side;
    }

    // Paint has a satin gloss (step 3.29): a broad highlight where its relief turns toward the
    // light, so ridges and stroke edges catch it even on white, which the diffuse light cannot
    // brighten further. Scaled with the shading, so flat-shaded paint shows none.
    float gloss = pow(saturate(dot(normal, u.surfaceLight.xyz)), 16.0f);
    colour += cover * PaintGloss * u.lightAmounts.x * gloss;

    // Wet paint has a soft sheen where its relief turns toward the light; it fades as it dries.
    if (u.surface.y > 0.0f) {
        float lobe = pow(saturate(dot(normal, u.surfaceLight.xyz)), 40.0f);
        colour += painted.a * cover * u.surface.y * lobe;
    }
    colour = saturate(colour);

    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2((in.position.xy + u.quality.zw)) & 127u).r;
        colour = saturate(colour * (1.0f + u.lightAmounts.w * 0.025f * noise));
    }

    float3 encoded = pow(colour, 1.0f / 2.2f);
    if (u.hover.w > 0.0f) {
        float2 canvasPixel = in.uv * u.hoverStyle.zw;
        float fromLine = fabs(distance(canvasPixel, u.hover.xy) - u.hover.z);
        float coverRing = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * coverRing);
    }
    float2 pixel = (in.position.xy + u.quality.zw);
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);
    return half4(half3(colour), 1.0h);
}

// MARK: - Upscale (step 3.60)

// The Balanced and Efficient tiers draw the picture at 0.85 or 0.7 of the display's resolution;
// this pass scales it up to the drawable, bilinear (smooth), over the whole target.
struct UpscaleVertex {
    float4 position [[position]];
    float2 uv;
};

vertex UpscaleVertex upscaleVertex(uint vid [[vertex_id]])
{
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    UpscaleVertex out;
    out.position = float4(corner * 2.0f - 1.0f, 0.0f, 1.0f);
    out.uv = float2(corner.x, 1.0f - corner.y);
    return out;
}

fragment half4 upscaleFragment(UpscaleVertex in [[stage_in]],
                               texture2d<half> picture [[texture(0)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    return picture.sample(linearClamp, in.uv);
}
