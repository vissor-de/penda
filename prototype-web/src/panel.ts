import type { Material } from './materials'

type NumberKey = { [K in keyof Material]: Material[K] extends number ? K : never }[keyof Material]

const SLIDERS: { key: NumberKey; label: string; min: number; max: number; step: number }[] = [
  { key: 'absorptionStrength', label: 'Ink absorption', min: 0.1, max: 4, step: 0.01 },
  { key: 'dyeFade', label: 'Dye fade', min: 0, max: 1, step: 0.001 },
  { key: 'velocityFade', label: 'Velocity fade', min: 0, max: 6, step: 0.01 },
  { key: 'viscosity', label: 'Viscosity', min: 0, max: 200, step: 1 },
  { key: 'viscosityIterations', label: 'Viscosity steps', min: 5, max: 80, step: 1 },
  { key: 'inkSpread', label: 'Ink spread', min: 0, max: 20, step: 0.1 },
  { key: 'vorticity', label: 'Vorticity', min: 0, max: 60, step: 0.5 },
  { key: 'inkWeight', label: 'Ink weight', min: -10, max: 10, step: 0.05 },
  { key: 'dropSwirl', label: 'Drop swirl', min: 0, max: 200, step: 1 },
  { key: 'stirForce', label: 'Stir force', min: 0, max: 100, step: 0.5 },
  { key: 'stirRadius', label: 'Stir radius', min: 0.01, max: 0.2, step: 0.001 },
  { key: 'dropSize', label: 'Drop size', min: 0.005, max: 0.1, step: 0.001 },
  { key: 'driftStrength', label: 'Drift strength', min: 0, max: 5, step: 0.01 },
  { key: 'shadingStrength', label: 'Shading strength', min: 0, max: 3, step: 0.01 },
  { key: 'grainAmount', label: 'Grain amount', min: 0, max: 0.1, step: 0.001 },
  { key: 'rippleStrength', label: 'Ripple strength', min: 0, max: 3, step: 0.01 },
  { key: 'rippleDamping', label: 'Ripple damping', min: 0.2, max: 30, step: 0.1 },
  { key: 'lightAbsorption', label: 'Light absorption', min: 0, max: 3, step: 0.01 },
  { key: 'edgeGlow', label: 'Edge glow', min: 0, max: 2, step: 0.01 },
  { key: 'backgroundGradient', label: 'Background gradient', min: 0, max: 0.5, step: 0.005 },
]

function decimals(step: number): number {
  const s = String(step)
  return s.includes('.') ? s.split('.')[1].length : 0
}

/** Settings that belong to the view, not to a material. */
export interface ViewSettings {
  sharpness: boolean
}

/**
 * The tuning panel (D): readouts, a slider per material value (editing the active material live),
 * Sharpness, and "Copy values" for the full active material as JSON.
 */
export class Panel {
  private readonly readouts = new Map<string, HTMLSpanElement>()
  private readonly refreshers: (() => void)[] = []
  private material: Material | null = null

  constructor(private readonly root: HTMLElement, view: ViewSettings) {
    for (const name of ['Material', 'fps', 'GPU', 'Dye grid', 'Shadow samples', 'Time scale']) {
      const row = document.createElement('div')
      row.className = 'panel-readout'
      const label = document.createElement('span')
      label.textContent = name
      const value = document.createElement('span')
      value.textContent = '–'
      row.append(label, value)
      root.append(row)
      this.readouts.set(name, value)
    }

    for (const s of SLIDERS) {
      const row = document.createElement('label')
      row.className = 'panel-row'
      const name = document.createElement('span')
      name.textContent = s.label
      const input = document.createElement('input')
      input.type = 'range'
      input.min = String(s.min)
      input.max = String(s.max)
      input.step = String(s.step)
      const value = document.createElement('span')
      value.className = 'panel-value'
      const show = () => {
        if (!this.material) return
        value.textContent = this.material[s.key].toFixed(decimals(s.step))
      }
      this.refreshers.push(() => {
        if (!this.material) return
        input.value = String(this.material[s.key])
        show()
      })
      input.addEventListener('input', () => {
        if (!this.material) return
        this.material[s.key] = Number(input.value)
        show()
      })
      row.append(name, input, value)
      root.append(row)
    }

    const row = document.createElement('label')
    row.className = 'panel-row'
    const name = document.createElement('span')
    name.textContent = 'Sharpness'
    const input = document.createElement('input')
    input.type = 'checkbox'
    input.checked = view.sharpness
    const value = document.createElement('span')
    value.className = 'panel-value'
    const show = () => { value.textContent = view.sharpness ? 'on' : 'off' }
    show()
    input.addEventListener('change', () => {
      view.sharpness = input.checked
      show()
    })
    row.append(name, input, value)
    root.append(row)

    const copy = document.createElement('button')
    copy.textContent = 'Copy values'
    copy.addEventListener('click', async () => {
      const json = JSON.stringify(this.material, null, 2)
      try {
        await navigator.clipboard.writeText(json)
        copy.textContent = 'Copied'
      } catch {
        console.log(json)
        copy.textContent = 'Copy failed, values are in the console'
      }
      setTimeout(() => { copy.textContent = 'Copy values' }, 1500)
    })
    root.append(copy)
  }

  /** Shows and edits this material from now on (the object itself is changed by the sliders). */
  load(material: Material): void {
    this.material = material
    this.set('Material', material.name)
    for (const r of this.refreshers) r()
  }

  toggle(): void {
    this.root.hidden = !this.root.hidden
  }

  /** Sets a readout: Material, fps, GPU, Dye grid or Time scale. */
  set(name: string, text: string): void {
    const el = this.readouts.get(name)
    if (el && el.textContent !== text) el.textContent = text
  }
}
