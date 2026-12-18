import type { Material } from './types'

/** Ink in clear water: soft billowing clouds that sink slowly and linger for about a minute. */
export const WATER: Material = {
  id: 'water',
  name: 'Water',
  mediumColour: [0.953, 0.945, 0.925],
  viscosity: 0,
  viscosityIterations: 20,
  inkWeight: 1.5,
  velocityFade: 0.15,
  dyeFade: 0.05,
  vorticity: 15,
  dropSwirl: 40,
  stirForce: 25,
  stirRadius: 0.06,
  dropSize: 0.03,
  driftStrength: 0.6,
  shadingStrength: 1.0,
  grainAmount: 0.02,
  inkSpread: 0,
  absorptionStrength: 1.0,
  rippleStrength: 1.0,
  rippleDamping: 2.3,
  lightAbsorption: 0.6,
  edgeGlow: 0.5,
  backgroundGradient: 0.12,
  inks: [
    { name: 'Blue-black', mode: 'absorb', absorption: [0.95, 0.78, 0.48] },
    { name: 'Crimson', mode: 'absorb', absorption: [0.12, 0.95, 0.75] },
    { name: 'Ochre', mode: 'absorb', absorption: [0.06, 0.2, 0.85] },
  ],
}
