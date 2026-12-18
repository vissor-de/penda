/** Colours are display RGB in 0..1. */
export type RGB = [number, number, number]

/**
 * An ink. "absorb" inks take light away (Beer-Lambert): colour x exp(-density x absorption).
 * "scatter" inks add light: the colour blends toward the ink's colour by 1 - exp(-density x strength).
 */
export type Ink =
  | { name: string; mode: 'absorb'; absorption: RGB }
  | { name: string; mode: 'scatter'; colour: RGB; strength: number }

/** Everything that makes a liquid look and move the way it does. Edit a material file to change its defaults. */
export interface Material {
  id: string
  name: string
  /** The colour of the liquid itself; everything is seen through it. */
  mediumColour: RGB
  /** Implicit velocity diffusion, in velocity-grid texels squared per second. 0 skips the pass. */
  viscosity: number
  /** Jacobi iterations for the viscosity solve; more for high viscosity. */
  viscosityIterations: number
  /** Buoyancy: positive sinks, negative rises. */
  inkWeight: number
  /** Velocity dissipation per second. */
  velocityFade: number
  /** Dye dissipation per second: density / (1 + fade x dt). */
  dyeFade: number
  /** Vorticity confinement strength. */
  vorticity: number
  /** Strength of the vortex ring a new drop lands with. */
  dropSwirl: number
  /** Force added per velocity-grid texel the pointer moves. */
  stirForce: number
  /** Stir radius as a fraction of the window's short side. */
  stirRadius: number
  /** Starting radius of a held drop, fraction of the short side. */
  dropSize: number
  /** Background drift force. */
  driftStrength: number
  /** Strength of the gentle top light on the ink. */
  shadingStrength: number
  /** Grain amplitude over the whole image. */
  grainAmount: number
  /** Dye diffusion, in dye-grid texels squared per second. 0 skips the pass. */
  inkSpread: number
  /** Multiplies every absorbing ink's absorption. */
  absorptionStrength: number
  /** How deep a touch dips the surface; ripples scale with it. */
  rippleStrength: number
  /** How fast ripples die, per second: about 4.6 / rippleDamping seconds until they are gone. */
  rippleDamping: number
  /** Self-shadowing: how strongly ink above a point darkens it, with light from the top of the screen. */
  lightAbsorption: number
  /** How much thin, wispy ink glows as if backlit. */
  edgeGlow: number
  /** Soft vertical light behind the liquid: how much brighter the top is than the bottom. */
  backgroundGradient: number
  /** Ink 1, 2, 3. */
  inks: [Ink, Ink, Ink]
}

/** The colour an ink shows at a density in a material, for the swatches. */
export function inkPreview(m: Material, ink: Ink, density: number): string {
  let c: number[]
  if (ink.mode === 'absorb') {
    c = m.mediumColour.map((w, i) => w * Math.exp(-ink.absorption[i] * density * m.absorptionStrength))
  } else {
    const t = 1 - Math.exp(-density * ink.strength)
    c = m.mediumColour.map((w, i) => w + (ink.colour[i] - w) * t)
  }
  const [r, g, b] = c.map((v) => Math.round(255 * Math.min(Math.max(v, 0), 1)))
  return `rgb(${r}, ${g}, ${b})`
}
