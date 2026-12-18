import { HONEY } from './honey'
import type { Material } from './types'
import { WATER } from './water'

export type { Ink, Material, RGB } from './types'
export { inkPreview } from './types'

/** All materials, in the order they are listed on screen. */
export const MATERIALS: Material[] = [WATER, HONEY]
