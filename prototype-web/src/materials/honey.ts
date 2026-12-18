import type { Material } from './types'

/**
 * Ink in honey: a warm amber medium, slow and heavy. Strong viscosity and fast velocity fade stop motion
 * within about a second, so ink is drawn into thick folding ribbons rather than clouds.
 */
export const HONEY: Material = {
  id: 'honey',
  name: 'Honey',
  mediumColour: [0.88, 0.62, 0.26],
  viscosity: 60,
  viscosityIterations: 40,
  inkWeight: 0.25,
  velocityFade: 2.5,
  dyeFade: 0.002,
  vorticity: 0,
  dropSwirl: 6,
  stirForce: 10,
  stirRadius: 0.06,
  dropSize: 0.03,
  driftStrength: 0.05,
  shadingStrength: 1.6,
  grainAmount: 0.02,
  inkSpread: 0,
  absorptionStrength: 1.0,
  rippleStrength: 0.25,
  rippleDamping: 11.5,
  lightAbsorption: 0.9,
  edgeGlow: 0.8,
  backgroundGradient: 0.2,
  inks: [
    { name: 'Brown-black', mode: 'absorb', absorption: [0.55, 0.75, 0.95] },
    { name: 'Deep red', mode: 'absorb', absorption: [0.08, 0.9, 0.8] },
    { name: 'Cream', mode: 'scatter', colour: [0.97, 0.91, 0.78], strength: 0.8 },
  ],
}
