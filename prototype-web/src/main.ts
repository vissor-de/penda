import { DYE_SHORT, Fluid } from './fluid'
import { GpuTimer } from './gpu-timer'
import { MATERIALS, inkPreview, type Material } from './materials'
import { Panel, type ViewSettings } from './panel'

/** Ink density per second at the centre of a held drop. */
const DROP_RATE = 3
/** A held drop grows with the square root of hold time, up to this many times its starting size. */
const DROP_GROWTH = 1.2
const DROP_MAX = 4
/** Trail ink along a held drag, so the line has about the same density at any speed. */
const TRAIL_DENSITY = 1.5
/** At most this many pointer segments are splatted per frame; more are merged. */
const MAX_SEGMENTS = 48
/** A new drop's vortex ring: each vortex's radius as a fraction of the drop radius. */
const SWIRL_VORTEX_RADIUS = 0.8
/** The ring's downward push, as a fraction of the swirl strength. */
const SWIRL_PUSH = 0.6
const SLOW_SCALE = 0.25
/** Above this GPU time per frame the dye grid drops to DYE_SHORT_REDUCED. */
const GPU_BUDGET_MS = 12
const DYE_SHORT_REDUCED = 768
/** Without GPU timing, a frame interval above this (well under 60 fps) for long enough also reduces the grid. */
const FALLBACK_FRAME_MS = 20
/** Dropper drags add only this fraction of the material's stir force. */
const DROPPER_DRAG_FORCE = 0.08
/** Dropper trail: thinner than a drop. */
const TRAIL_RADIUS = 0.5
/** Ripples: dip depth (times rippleStrength) and radius (fraction of the short side). */
const RIPPLE_PRESS = 0.4
const RIPPLE_DROP = 0.7
const RIPPLE_DRAG = 6
const RIPPLE_RADIUS = 0.012
const RIPPLE_DROP_RADIUS = 0.022
/** Hover shadows: radius (fraction of the short side) and opacity. */
const FINGER_SHADOW = { radius: 0.028, opacity: 0.12 }
const DROPPER_SHADOW = { radius: 0.01, opacity: 0.16 }
const SHADOW_SAMPLES = 8
const SHADOW_SAMPLES_REDUCED = 4
/** Density at which the swatches show each ink. */
const SWATCH_DENSITY = 3
/** Switching material fades the picture out, and the new one in, over this long. */
const FADE_MS = 400

const canvas = document.getElementById('water') as HTMLCanvasElement
const view: ViewSettings = { sharpness: true }
const panel = new Panel(document.getElementById('panel') as HTMLElement, view)
const materialList = document.getElementById('materials') as HTMLDivElement
const toolRow = document.getElementById('tools') as HTMLDivElement
const status = document.getElementById('status') as HTMLDivElement
const swatchRow = document.getElementById('swatches') as HTMLDivElement

const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, stencil: false, premultipliedAlpha: false })
if (!gl) {
  document.body.textContent = 'This browser does not support WebGL2.'
  throw new Error('WebGL2 not available')
}

function sizeCanvas(): void {
  const dpr = window.devicePixelRatio || 1
  canvas.width = Math.round(window.innerWidth * dpr)
  canvas.height = Math.round(window.innerHeight * dpr)
}
sizeCanvas()
const fluid = new Fluid(gl, window.innerWidth, window.innerHeight)
const timer = new GpuTimer(gl)

// The active material: a copy of its defaults, edited live by the D panel.
let material: Material = structuredClone(MATERIALS[0])
let switching = false

// Inks: keys 1, 2, 3 or the swatches at the bottom.
let activeInk = 0
const swatches = [0, 1, 2].map((i) => {
  const b = document.createElement('button')
  b.className = 'swatch'
  b.addEventListener('click', () => selectInk(i))
  swatchRow.append(b)
  return b
})
function selectInk(i: number): void {
  activeInk = i
  swatches.forEach((b, k) => b.setAttribute('aria-pressed', String(k === i)))
}
function showInks(): void {
  material.inks.forEach((ink, i) => {
    swatches[i].style.background = inkPreview(material, ink, SWATCH_DENSITY)
    swatches[i].setAttribute('aria-label', `Ink ${i + 1}: ${ink.name}`)
    swatches[i].title = ink.name
  })
}

// Materials: the list at the bottom left, or keys Q (Water) and W (Honey).
const materialButtons = MATERIALS.map((m, i) => {
  const b = document.createElement('button')
  b.textContent = m.name
  b.addEventListener('click', () => switchMaterial(i))
  materialList.append(b)
  return b
})
function showMaterial(): void {
  MATERIALS.forEach((m, i) => materialButtons[i].setAttribute('aria-pressed', String(m.id === material.id)))
  panel.load(material)
  showInks()
}
/** Fades the picture out, clears the water, loads the material's defaults and fades back in. */
function switchMaterial(i: number): void {
  if (switching || MATERIALS[i].id === material.id) return
  switching = true
  canvas.style.opacity = '0'
  setTimeout(() => {
    fluid.clear()
    material = structuredClone(MATERIALS[i])
    showMaterial()
    canvas.style.opacity = '1'
    setTimeout(() => { switching = false }, FADE_MS)
  }, FADE_MS)
}
selectInk(0)
showMaterial()

// Tools: Dropper (A) releases ink, Finger (S) moves the water.
type Tool = 'dropper' | 'finger'
let tool: Tool = 'dropper'
const toolButtons = (['dropper', 'finger'] as Tool[]).map((t) => {
  const b = document.createElement('button')
  b.textContent = t === 'dropper' ? 'Dropper' : 'Finger'
  b.addEventListener('click', () => selectTool(t))
  toolRow.append(b)
  return { t, b }
})
function selectTool(t: Tool): void {
  tool = t
  for (const x of toolButtons) x.b.setAttribute('aria-pressed', String(x.t === t))
}
selectTool('dropper')

/** Self-shadow samples; lowered first if the GPU is over budget. */
let shadowSamples = SHADOW_SAMPLES

// Time: Space slow motion, P pause.
let slow = false
let paused = false
function showStatus(): void {
  status.textContent = paused ? 'Paused' : slow ? 'Slow' : ''
  status.hidden = !paused && !slow
}
window.addEventListener('resize', () => {
  sizeCanvas()
  fluid.resize(window.innerWidth, window.innerHeight)
})

// Pointer: moving stirs; holding releases ink, and dragging while holding draws a trail.
interface Segment { x: number; y: number; dx: number; dy: number; down: boolean }
const pointer = { down: false, downAt: 0, x: 0, y: 0, known: false, landed: false }
let segments: Segment[] = []

canvas.addEventListener('pointerdown', (e) => {
  pointer.x = e.clientX
  pointer.y = e.clientY
  pointer.known = true
  if (paused) return // while paused, the mouse does nothing
  canvas.setPointerCapture(e.pointerId)
  pointer.down = true
  pointer.landed = true
  pointer.downAt = performance.now()
  pointer.x = e.clientX
  pointer.y = e.clientY
  pointer.known = true
})
canvas.addEventListener('pointermove', (e) => {
  const events = e.getCoalescedEvents?.() ?? []
  for (const ev of events.length > 0 ? events : [e]) {
    // Hovering never touches the water: only pressed movement is used.
    if (pointer.known && pointer.down && !paused) {
      segments.push({ x: ev.clientX, y: ev.clientY, dx: ev.clientX - pointer.x, dy: ev.clientY - pointer.y, down: pointer.down })
    }
    pointer.x = ev.clientX
    pointer.y = ev.clientY
    pointer.known = true
  }
})
const release = () => { pointer.down = false }
canvas.addEventListener('pointerup', release)
canvas.addEventListener('pointercancel', release)
canvas.addEventListener('pointerleave', () => { if (!pointer.down) pointer.known = false })

window.addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey) return
  if (e.key === 'd' || e.key === 'D') panel.toggle()
  if (e.key === 'c' || e.key === 'C') fluid.clear()
  if (e.key === '1' || e.key === '2' || e.key === '3') selectInk(Number(e.key) - 1)
  if (e.key === 'q' || e.key === 'Q') switchMaterial(0)
  if (e.key === 'a' || e.key === 'A') selectTool('dropper')
  if (e.key === 's' || e.key === 'S') selectTool('finger')
  if (e.key === 'w' || e.key === 'W') switchMaterial(1)
  if (e.key === ' ') {
    e.preventDefault()
    ;(document.activeElement as HTMLElement | null)?.blur()
    slow = !slow
    showStatus()
  }
  if (e.key === 'p' || e.key === 'P') {
    paused = !paused
    pointer.down = false
    segments = []
    showStatus()
  }
})

/** Merges consecutive segments so no more than MAX_SEGMENTS are splatted in one frame. */
function limit(list: Segment[]): Segment[] {
  if (list.length <= MAX_SEGMENTS) return list
  const per = Math.ceil(list.length / MAX_SEGMENTS)
  const out: Segment[] = []
  for (let i = 0; i < list.length; i += per) {
    const group = list.slice(i, i + per)
    const last = group[group.length - 1]
    out.push({
      x: last.x, y: last.y, down: group.some((s) => s.down),
      dx: group.reduce((a, s) => a + s.dx, 0), dy: group.reduce((a, s) => a + s.dy, 0),
    })
  }
  return out
}

function applyInput(dt: number, now: number): void {
  const w = window.innerWidth
  const h = window.innerHeight
  const short = Math.min(w, h)
  const toTexels = fluid.velocityGridShort / short
  const m = material
  if (pointer.landed) {
    pointer.landed = false
    const x = pointer.x / w
    const y = pointer.y / h
    if (tool === 'dropper') {
      // The drop lands with a vortex ring: two opposite vortices a drop diameter apart, and a push down.
      const r = m.dropSize
      const dx = (r * short) / w
      const vr = r * SWIRL_VORTEX_RADIUS
      fluid.addVortex(x - dx, y, -m.dropSwirl, vr)
      fluid.addVortex(x + dx, y, m.dropSwirl, vr)
      fluid.addForce(x, y, 0, m.dropSwirl * SWIRL_PUSH, r)
      fluid.addRipple(x, y, RIPPLE_DROP * m.rippleStrength, RIPPLE_DROP_RADIUS)
    } else {
      fluid.addRipple(x, y, RIPPLE_PRESS * m.rippleStrength, RIPPLE_RADIUS)
    }
  }
  for (const s of limit(segments)) {
    const x = s.x / w
    const y = s.y / h
    const dist = Math.hypot(s.dx, s.dy) / short
    const force = tool === 'finger' ? m.stirForce : m.stirForce * DROPPER_DRAG_FORCE
    fluid.addForce(x, y, s.dx * toTexels * force, s.dy * toTexels * force, m.stirRadius)
    if (tool === 'dropper') {
      const r = m.dropSize * TRAIL_RADIUS
      fluid.addInk(x, y, activeInk, (TRAIL_DENSITY * dist) / r, r)
    }
    // A dip along the path, deeper the faster it moves.
    fluid.addRipple(x, y, Math.min(RIPPLE_DRAG * dist, 0.5) * m.rippleStrength, RIPPLE_RADIUS)
  }
  segments = []
  if (pointer.down && tool === 'dropper') {
    const held = (now - pointer.downAt) / 1000
    const radius = m.dropSize * Math.min(1 + DROP_GROWTH * Math.sqrt(held), DROP_MAX)
    fluid.addInk(pointer.x / w, pointer.y / h, activeInk, DROP_RATE * dt, radius)
  }
}

let last = performance.now()
let frames = 0
let fpsSince = last
/** Frame-interval fallback for the dye grid check when GPU timing is unavailable. */
let slowSince: number | null = null
const startedAt = last

/** If the GPU cannot keep up: first fewer self-shadow samples, then a smaller dye grid. */
function reduceLoad(): void {
  if (shadowSamples > SHADOW_SAMPLES_REDUCED) shadowSamples = SHADOW_SAMPLES_REDUCED
  else if (fluid.dyeGridShort === DYE_SHORT) fluid.setDyeShort(DYE_SHORT_REDUCED)
}

function checkBudget(now: number, frameMs: number): void {
  if (shadowSamples === SHADOW_SAMPLES_REDUCED && fluid.dyeGridShort !== DYE_SHORT) return
  if (timer.available) {
    const ms = timer.ms()
    if (timer.poll() >= 30 && ms !== null && ms > GPU_BUDGET_MS) {
      reduceLoad()
      timer.reset()
    }
    return
  }
  if (now - startedAt < 3000 || document.hidden) return
  if (frameMs > FALLBACK_FRAME_MS) {
    slowSince ??= now
    if (now - slowSince > 2000) {
      reduceLoad()
      slowSince = null
    }
  } else {
    slowSince = null
  }
}

function frame(now: number): void {
  const frameMs = now - last
  const dt = Math.min(frameMs / 1000, 1 / 60) * (slow ? SLOW_SCALE : 1)
  last = now
  timer.poll()
  timer.begin()
  if (!paused) {
    applyInput(dt, now)
    const m = material
    fluid.step(dt, {
      dyeFade: m.dyeFade, velocityFade: m.velocityFade, vorticity: m.vorticity, drift: m.driftStrength,
      buoyancy: m.inkWeight, sharp: view.sharpness,
      viscosity: m.viscosity, viscosityIterations: m.viscosityIterations, inkSpread: m.inkSpread,
      rippleDamping: m.rippleDamping,
    })
  }
  fluid.render(canvas.width, canvas.height, {
    medium: material.mediumColour, inks: material.inks, absorptionStrength: material.absorptionStrength,
    shading: material.shadingStrength, grain: material.grainAmount,
    lightAbsorption: material.lightAbsorption, edgeGlow: material.edgeGlow,
    backgroundGradient: material.backgroundGradient, shadowSamples,
    hover: pointer.known ? {
      x: pointer.x / window.innerWidth, y: pointer.y / window.innerHeight,
      ...(tool === 'finger' ? FINGER_SHADOW : DROPPER_SHADOW),
    } : null,
  })
  timer.end()
  checkBudget(now, frameMs)

  frames++
  if (now - fpsSince >= 500) {
    const gpu = timer.ms()
    panel.set('fps', ((frames * 1000) / (now - fpsSince)).toFixed(0))
    panel.set('GPU', gpu !== null ? `${gpu.toFixed(1)} ms` : timer.available ? '–' : 'not available')
    panel.set('Dye grid', String(fluid.dyeGridShort))
    panel.set('Shadow samples', String(shadowSamples))
    panel.set('Time scale', paused ? 'paused' : slow ? `${SLOW_SCALE}` : '1')
    frames = 0
    fpsSince = now
  }
  requestAnimationFrame(frame)
}
requestAnimationFrame(frame)
