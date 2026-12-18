// GLSL for the fluid, after the structure of WebGL-Fluid-Simulation (MIT, see LICENSES/).
// Velocity is in velocity-grid texels per second; the dye stores ink density, not colour.

const HEAD = `#version 300 es
precision highp float;
precision highp sampler2D;
`

/** One oversized triangle covering the viewport, with neighbour coordinates for finite differences. */
export const BASE_VERTEX = HEAD + `
uniform vec2 texelSize;
out vec2 vUv;
out vec2 vL;
out vec2 vR;
out vec2 vT;
out vec2 vB;
void main () {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  vUv = p;
  vL = vUv - vec2(texelSize.x, 0.0);
  vR = vUv + vec2(texelSize.x, 0.0);
  vT = vUv + vec2(0.0, texelSize.y);
  vB = vUv - vec2(0.0, texelSize.y);
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`

const FRAG_HEAD = HEAD + `
in vec2 vUv;
in vec2 vL;
in vec2 vR;
in vec2 vT;
in vec2 vB;
out vec4 o;
`

export const COPY = FRAG_HEAD + `
uniform sampler2D uTexture;
uniform float value;
void main () { o = value * texture(uTexture, vUv); }
`

/** Adds a soft round Gaussian; radius in units of the window height. */
export const SPLAT = FRAG_HEAD + `
uniform sampler2D uTarget;
uniform float aspect;
uniform vec2 point;
uniform vec4 value;
uniform float radius;
void main () {
  vec2 p = vUv - point;
  p.x *= aspect;
  float g = exp(-dot(p, p) / (radius * radius));
  o = texture(uTarget, vUv) + value * g;
}
`

export const ADVECTION = FRAG_HEAD + `
uniform sampler2D uVelocity;
uniform sampler2D uSource;
uniform vec2 velocityTexel;
uniform float dt;
uniform float dissipation;
void main () {
  vec2 coord = vUv - dt * texture(uVelocity, vUv).xy * velocityTexel;
  o = texture(uSource, coord) / (1.0 + dissipation * dt);
}
`

export const DIVERGENCE = FRAG_HEAD + `
uniform sampler2D uVelocity;
void main () {
  float L = texture(uVelocity, vL).x;
  float R = texture(uVelocity, vR).x;
  float T = texture(uVelocity, vT).y;
  float B = texture(uVelocity, vB).y;
  vec2 C = texture(uVelocity, vUv).xy;
  // Closed walls: the velocity reflects at the edges.
  if (vL.x < 0.0) L = -C.x;
  if (vR.x > 1.0) R = -C.x;
  if (vT.y > 1.0) T = -C.y;
  if (vB.y < 0.0) B = -C.y;
  o = vec4(0.5 * (R - L + T - B), 0.0, 0.0, 1.0);
}
`

export const CURL = FRAG_HEAD + `
uniform sampler2D uVelocity;
void main () {
  float L = texture(uVelocity, vL).y;
  float R = texture(uVelocity, vR).y;
  float T = texture(uVelocity, vT).x;
  float B = texture(uVelocity, vB).x;
  o = vec4(0.5 * (R - L - T + B), 0.0, 0.0, 1.0);
}
`

export const VORTICITY = FRAG_HEAD + `
uniform sampler2D uVelocity;
uniform sampler2D uCurl;
uniform float curl;
uniform float dt;
void main () {
  float L = texture(uCurl, vL).x;
  float R = texture(uCurl, vR).x;
  float T = texture(uCurl, vT).x;
  float B = texture(uCurl, vB).x;
  float C = texture(uCurl, vUv).x;
  vec2 force = 0.5 * vec2(abs(T) - abs(B), abs(R) - abs(L));
  force /= length(force) + 0.0001;
  force *= curl * C;
  force.y *= -1.0;
  vec2 v = texture(uVelocity, vUv).xy + force * dt;
  o = vec4(clamp(v, -1000.0, 1000.0), 0.0, 1.0);
}
`

export const PRESSURE = FRAG_HEAD + `
uniform sampler2D uPressure;
uniform sampler2D uDivergence;
void main () {
  float L = texture(uPressure, vL).x;
  float R = texture(uPressure, vR).x;
  float T = texture(uPressure, vT).x;
  float B = texture(uPressure, vB).x;
  float div = texture(uDivergence, vUv).x;
  o = vec4((L + R + B + T - div) * 0.25, 0.0, 0.0, 1.0);
}
`

export const GRADIENT_SUBTRACT = FRAG_HEAD + `
uniform sampler2D uPressure;
uniform sampler2D uVelocity;
void main () {
  float L = texture(uPressure, vL).x;
  float R = texture(uPressure, vR).x;
  float T = texture(uPressure, vT).x;
  float B = texture(uPressure, vB).x;
  vec2 v = texture(uVelocity, vUv).xy - vec2(R - L, T - B);
  o = vec4(v, 0.0, 1.0);
}
`

const NOISE = `
float hash13 (vec3 p) {
  p = fract(p * 0.1031);
  p += dot(p, p.zyx + 31.32);
  return fract((p.x + p.y) * p.z);
}
float noise3 (vec3 x) {
  vec3 i = floor(x);
  vec3 f = fract(x);
  f = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(mix(hash13(i), hash13(i + vec3(1, 0, 0)), f.x),
        mix(hash13(i + vec3(0, 1, 0)), hash13(i + vec3(1, 1, 0)), f.x), f.y),
    mix(mix(hash13(i + vec3(0, 0, 1)), hash13(i + vec3(1, 0, 1)), f.x),
        mix(hash13(i + vec3(0, 1, 1)), hash13(i + vec3(1, 1, 1)), f.x), f.y),
    f.z);
}
`

/** Background drift: the curl of slowly changing noise, so the water is never completely still. */
export const DRIFT = FRAG_HEAD + NOISE + `
uniform sampler2D uVelocity;
uniform float aspect;
uniform float time;
uniform float strength;
uniform float dt;
void main () {
  vec3 q = vec3(vUv * vec2(aspect, 1.0) * 2.2, time * 0.04);
  float e = 0.02;
  float dy = noise3(q + vec3(0.0, e, 0.0)) - noise3(q - vec3(0.0, e, 0.0));
  float dx = noise3(q + vec3(e, 0.0, 0.0)) - noise3(q - vec3(e, 0.0, 0.0));
  vec2 force = vec2(dy, -dx) / (2.0 * e);
  o = vec4(texture(uVelocity, vUv).xy + force * strength * dt, 0.0, 1.0);
}
`

/**
 * One Jacobi iteration of implicit diffusion, (1 - alpha x laplacian) x = source.
 * Used for viscosity on the velocity and for ink spread on the dye.
 */
export const DIFFUSE = FRAG_HEAD + `
uniform sampler2D uSource;
uniform sampler2D uX;
uniform float alpha;
void main () {
  vec4 L = texture(uX, vL);
  vec4 R = texture(uX, vR);
  vec4 T = texture(uX, vT);
  vec4 B = texture(uX, vB);
  o = (texture(uSource, vUv) + alpha * (L + R + T + B)) / (1.0 + 4.0 * alpha);
}
`

/** Ink is heavier than water: velocity.y -= buoyancy x total density x dt (y is up in the grid). */
export const BUOYANCY = FRAG_HEAD + `
uniform sampler2D uVelocity;
uniform sampler2D uDye;
uniform float buoyancy;
uniform float dt;
void main () {
  vec3 d = max(texture(uDye, vUv).rgb, 0.0);
  vec2 v = texture(uVelocity, vUv).xy;
  v.y -= buoyancy * (d.r + d.g + d.b) * dt;
  o = vec4(v, 0.0, 1.0);
}
`

/** Adds a soft vortex: rotation about point, positive strength counter-clockwise on screen. */
export const VORTEX = FRAG_HEAD + `
uniform sampler2D uTarget;
uniform float aspect;
uniform vec2 point;
uniform float radius;
uniform float strength;
void main () {
  vec2 p = vUv - point;
  p.x *= aspect;
  float g = exp(-dot(p, p) / (radius * radius));
  vec2 v = texture(uTarget, vUv).xy + strength * vec2(-p.y, p.x) / radius * g;
  o = vec4(v, 0.0, 1.0);
}
`

/**
 * MacCormack advection in one pass: a forward step, a backward step of that result, half the error
 * corrected, then clamped to the four source texels around the back-traced point so it never overshoots.
 */
export const MACCORMACK = FRAG_HEAD + `
uniform sampler2D uVelocity;
uniform sampler2D uSource;
uniform vec2 velocityTexel;
uniform vec2 sourceTexel;
uniform float dt;
uniform float dissipation;

vec2 back (vec2 uv) { return uv - dt * texture(uVelocity, uv).xy * velocityTexel; }

void main () {
  vec2 c = back(vUv);
  vec4 hat = texture(uSource, c);
  vec2 ahead = vUv + dt * texture(uVelocity, vUv).xy * velocityTexel;
  vec4 bar = texture(uSource, back(ahead));
  vec4 r = hat + 0.5 * (texture(uSource, vUv) - bar);

  ivec2 m = textureSize(uSource, 0) - 1;
  ivec2 i = ivec2(floor(c / sourceTexel - 0.5));
  vec4 a = texelFetch(uSource, clamp(i, ivec2(0), m), 0);
  vec4 b = texelFetch(uSource, clamp(i + ivec2(1, 0), ivec2(0), m), 0);
  vec4 e = texelFetch(uSource, clamp(i + ivec2(0, 1), ivec2(0), m), 0);
  vec4 f = texelFetch(uSource, clamp(i + ivec2(1, 1), ivec2(0), m), 0);
  r = clamp(r, min(min(a, b), min(e, f)), max(max(a, b), max(e, f)));
  o = r / (1.0 + dissipation * dt);
}
`

/**
 * Surface waves: a damped height field. R is the height now, G the height one step ago.
 * h_next = (sum of neighbours) / 2 - h_previous, times damping. Clamped edges reflect.
 */
export const WAVES = FRAG_HEAD + `
uniform sampler2D uWaves;
uniform float damping;
void main () {
  vec2 C = texture(uWaves, vUv).rg;
  float L = texture(uWaves, vL).r;
  float R = texture(uWaves, vR).r;
  float T = texture(uWaves, vT).r;
  float B = texture(uWaves, vB).r;
  float h = ((L + R + T + B) * 0.5 - C.g) * damping;
  o = vec4(h, C.r, 0.0, 1.0);
}
`

/**
 * The final picture.
 * - Surface: the ripple height field's gradient shifts where everything below is looked up (refraction),
 *   and a soft light from above leaves a very faint highlight.
 * - Behind the liquid: the medium colour with a soft vertical light gradient, brighter at the top.
 * - Inks: absorbing inks sum their absorbance (Beer-Lambert, mixing like pigment); scattering inks blend
 *   toward their own colour by 1 - exp(-density x strength).
 * - Light through the ink: light from the top is absorbed by the ink above each point (a few samples
 *   marched upward), so dense cores and lower parts darken while thin edges stay bright and glow a little.
 * - Gentle relief shading from the ink's density gradient, the hover shadow, and a faint grain.
 */
export const DISPLAY = FRAG_HEAD + `
uniform sampler2D uDye;
uniform sampler2D uWaves;
uniform vec2 dyeTexel;
uniform vec2 waveTexel;
uniform float aspect;
uniform vec3 medium;
/** Columns: each ink's absorption (zero for scattering inks). */
uniform mat3 absorption;
/** Per ink: 1 if it scatters. */
uniform vec3 scatterMask;
/** Columns: each scattering ink's colour. */
uniform mat3 scatterColour;
uniform vec3 scatterStrength;
uniform float absorptionStrength;
uniform float shading;
uniform float grain;
uniform float time;
uniform float lightAbsorption;
uniform float edgeGlow;
uniform float backgroundGradient;
uniform int shadowSamples;
/** Pointer shadow: x, y in uv, z opacity (0 for none). */
uniform vec3 hover;
/** Pointer shadow radius in window heights. */
uniform float hoverRadius;

const float REFRACTION = 0.03;
const float SURFACE_TILT = 3.0;
const float SPECULAR = 0.3;
/** How far up the self-shadow looks, in window heights. */
const float SHADOW_REACH = 0.12;

float total (vec2 uv) {
  vec3 d = max(texture(uDye, uv).rgb, 0.0);
  return d.r + d.g + d.b;
}

float cover (vec2 uv) { return 1.0 - exp(-total(uv) * 0.6); }

float height (vec2 uv) { return texture(uWaves, uv).r; }

float hash12 (vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

void main () {
  // Surface ripples bend the view of everything below.
  float hx = height(vUv + vec2(waveTexel.x, 0.0)) - height(vUv - vec2(waveTexel.x, 0.0));
  float hy = height(vUv + vec2(0.0, waveTexel.y)) - height(vUv - vec2(0.0, waveTexel.y));
  vec2 uv = clamp(vUv + vec2(hx, hy) * REFRACTION, 0.0, 1.0);

  vec3 back = medium * (1.0 + backgroundGradient * (uv.y - 0.5) * 2.0);
  vec3 d = max(texture(uDye, uv).rgb, 0.0);
  float dt = d.r + d.g + d.b;
  float c = 1.0 - exp(-dt * 0.8);

  vec3 col = back * exp(-(absorption * d) * absorptionStrength);
  for (int i = 0; i < 3; i++) {
    if (scatterMask[i] > 0.5) col = mix(col, scatterColour[i], 1.0 - exp(-d[i] * scatterStrength[i]));
  }

  // Self-shadow: ink above this point takes light away (Beer-Lambert along a short upward march).
  float stepLen = SHADOW_REACH / float(shadowSamples);
  float acc = 0.0;
  for (int i = 1; i <= 8; i++) {
    if (i > shadowSamples) break;
    acc += total(uv + vec2(0.0, stepLen * float(i)));
  }
  acc *= stepLen;
  col *= mix(1.0, exp(-acc * lightAbsorption * 4.0), c);

  // Thin ink lets light through and glows a little, like backlit wisps.
  col += back * edgeGlow * 4.0 * c * (1.0 - c) * 0.12;

  // Relief: treat the ink cover as a height field lit gently from above.
  vec2 s = dyeTexel * 1.5;
  float gx = cover(uv + vec2(s.x, 0.0)) - cover(uv - vec2(s.x, 0.0));
  float gy = cover(uv + vec2(0.0, s.y)) - cover(uv - vec2(0.0, s.y));
  vec3 n = normalize(vec3(-gx * shading * 12.0, -gy * shading * 12.0, 1.0));
  vec3 light = normalize(vec3(-0.25, 0.8, 1.0));
  col *= mix(1.0, clamp(dot(n, light) / light.z, 0.45, 1.5), c);

  // A very faint highlight where the rippled surface faces the soft light above.
  vec3 sn = normalize(vec3(-hx * SURFACE_TILT, -hy * SURFACE_TILT, 1.0));
  vec3 halfway = normalize(normalize(vec3(0.0, 0.6, 1.0)) + vec3(0.0, 0.0, 1.0));
  col += SPECULAR * max(pow(max(dot(sn, halfway), 0.0), 80.0) - pow(halfway.z, 80.0), 0.0);

  // Soft shadow of the fingertip or dropper tip, cast slightly below it by the light from above.
  if (hover.z > 0.0) {
    vec2 p = vUv - hover.xy + vec2(0.0, hoverRadius * 0.4);
    p.x *= aspect;
    col *= 1.0 - hover.z * exp(-dot(p, p) / (hoverRadius * hoverRadius));
  }

  float g = hash12(gl_FragCoord.xy + fract(time * 7.13) * vec2(113.7, 71.3)) - 0.5;
  col += g * grain;
  o = vec4(clamp(col, 0.0, 1.0), 1.0);
}
`
