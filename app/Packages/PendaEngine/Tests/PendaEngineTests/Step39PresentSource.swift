// The final pass exactly as it was at step 3.9, before the water surface: the reference for the
// test that a flat surface (or ripples off) renders bit-identically.
enum Step39Present {
    static let source = #"""
// The final picture: the liquid's medium with a soft vertical light, seen through the inks, with
// the inks lit (shading, self shadow, edge glow) and a fixed grain.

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
};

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
        // Thickness as height: the normal from its slope (central differences, one dye texel).
        float gx = 0.5f * (thickness.sample(linearClamp, uv + float2(texel.x, 0.0f)).r
                         - thickness.sample(linearClamp, uv - float2(texel.x, 0.0f)).r);
        float gy = 0.5f * (thickness.sample(linearClamp, uv + float2(0.0f, texel.y)).r
                         - thickness.sample(linearClamp, uv - float2(0.0f, texel.y)).r);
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

fragment half4 presentFragment(PresentVertex in [[stage_in]],
                               constant RenderUniforms &u [[buffer(0)]],
                               texture2d<float> ink [[texture(0)]],
                               texture2d<float> thickness [[texture(1)]],
                               texture2d<float> grain [[texture(2)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float4 density = max(ink.sample(linearClamp, in.uv), 0.0f);

    // Medium with a soft light from above. The prototype's gradient was in display-encoded
    // values; raising the factor to 2.2 applies the same brightening in linear light.
    float lift = 1.0f + u.medium.w * (1.0f - 2.0f * in.uv.y);
    float3 colour = u.medium.rgb * pow(lift, 2.2f);

    // Soft studio light: the background brightens toward the light side, by 3% at the corner
    // nearest the light and not at all at the opposite one.
    if (u.lightExtra.x > 0.0f) {
        float2 toLight = u.lightDirection.xy;
        float reach = 0.5f * (fabs(toLight.x) + fabs(toLight.y));
        float side = saturate(0.5f + 0.5f * dot(in.uv - 0.5f, toLight) / reach);
        colour *= 1.0f + 0.03f * side;
    }
    float3 background = colour;

    // Absorbing inks: Beer-Lambert, so overlapping inks mix like pigment.
    float3 absorbance = density.x * u.absorption0.rgb
                      + density.y * u.absorption1.rgb
                      + density.z * u.absorption2.rgb;
    colour *= exp(-absorbance);

    if (u.lightAmounts.x > 0.0f || u.lightAmounts.y > 0.0f || u.lightAmounts.z > 0.0f) {
        colour = lightInk(colour, background, in.uv, u, thickness);
    }

    // Scattering ink: blends toward its own colour.
    colour = mix(colour, u.scatter.rgb, 1.0f - exp(-density.w * u.scatter.w));
    colour = saturate(colour);

    // Grain: fixed per pixel, zero mean, in linear light.
    if (u.lightAmounts.w > 0.0f) {
        float noise = grain.read(uint2(in.position.xy) & 127u).r;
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
    float2 pixel = in.position.xy;
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);

    return half4(half3(colour), 1.0h);
}
"""#
}
