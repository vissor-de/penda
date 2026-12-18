// GPU Navier-Stokes fluid, after WebGL-Fluid-Simulation by Pavel Dobryakov (MIT, see LICENSES/).
import { DoubleTarget, Program, Target, compile, renderableFormat, type Format } from './gl'
import * as S from './shaders'

const SIM_SHORT = 256
/** Ripple height field: about half the velocity grid. */
const WAVE_SHORT = 128
/** The wave equation runs at a fixed rate (one texel per step is its speed). */
const WAVE_STEP = 1 / 60
/** Dye grid short side; the app can lower it (to 768) if the GPU is too slow. */
export const DYE_SHORT = 1024
const PRESSURE_ITERATIONS = 25
/** Pressure is kept between frames, scaled down, as a warm start for the solve. */
const PRESSURE_KEEP = 0.8
/** Jacobi iterations for ink spread (dye diffusion). */
const SPREAD_ITERATIONS = 10

export interface StepSettings {
  dyeFade: number
  velocityFade: number
  vorticity: number
  drift: number
  /** Ink weight: positive sinks, negative rises. */
  buoyancy: number
  /** MacCormack dye advection (sharper threads) instead of plain semi-Lagrangian. */
  sharp: boolean
  /** Velocity diffusion in velocity texels squared per second; 0 skips it. */
  viscosity: number
  viscosityIterations: number
  /** Dye diffusion in dye texels squared per second; 0 skips it. */
  inkSpread: number
  /** Ripple decay per second. */
  rippleDamping: number
}

/** A display ink: absorbing (Beer-Lambert) or scattering (blends toward its colour). */
export type DisplayInk =
  | { mode: 'absorb'; absorption: [number, number, number] }
  | { mode: 'scatter'; colour: [number, number, number]; strength: number }

export interface DisplaySettings {
  medium: [number, number, number]
  inks: DisplayInk[]
  absorptionStrength: number
  shading: number
  grain: number
  lightAbsorption: number
  edgeGlow: number
  backgroundGradient: number
  /** Self-shadow samples, 1 to 8. */
  shadowSamples: number
  /** Pointer shadow: position 0..1 from the top left, opacity, radius as a fraction of the short side. */
  hover: { x: number; y: number; opacity: number; radius: number } | null
}

function gridSize(w: number, h: number, short: number): [number, number] {
  const aspect = w / h
  return aspect >= 1 ? [Math.round(short * aspect), short] : [short, Math.round(short / aspect)]
}

export class Fluid {
  private readonly vao: WebGLVertexArrayObject
  private readonly p: Record<string, Program>
  private readonly f1: Format
  private readonly f2: Format
  private readonly f4: Format
  private dyeShort = DYE_SHORT
  private width = 1
  private height = 1
  private velocity!: DoubleTarget
  private dye!: DoubleTarget
  private pressure!: DoubleTarget
  private divergence!: Target
  private curl!: Target
  /** Scratch targets for the diffusion solves. */
  private velocityTmp!: DoubleTarget
  private dyeTmp: DoubleTarget | null = null
  private waves!: DoubleTarget
  private waveClock = 0
  private aspect = 1
  private time = 0

  constructor(private readonly gl: WebGL2RenderingContext, width: number, height: number) {
    if (!gl.getExtension('EXT_color_buffer_float') && !gl.getExtension('EXT_color_buffer_half_float')) {
      throw new Error('This browser cannot render to floating point textures')
    }
    this.f1 = renderableFormat(gl, 1)
    this.f2 = renderableFormat(gl, 2)
    this.f4 = renderableFormat(gl, 4)
    const vertex = compile(gl, gl.VERTEX_SHADER, S.BASE_VERTEX)
    const make = (src: string) => new Program(gl, vertex, src)
    this.p = {
      copy: make(S.COPY), splat: make(S.SPLAT), advection: make(S.ADVECTION), divergence: make(S.DIVERGENCE),
      curl: make(S.CURL), vorticity: make(S.VORTICITY), pressure: make(S.PRESSURE),
      gradient: make(S.GRADIENT_SUBTRACT), drift: make(S.DRIFT), display: make(S.DISPLAY),
      buoyancy: make(S.BUOYANCY), diffuse: make(S.DIFFUSE), waves: make(S.WAVES), vortex: make(S.VORTEX), maccormack: make(S.MACCORMACK),
    }
    this.vao = gl.createVertexArray()!
    gl.disable(gl.BLEND)
    this.resize(width, height)
  }

  /** Sets the grid sizes for a window size (CSS pixels), keeping the ink and motion already there. */
  resize(width: number, height: number): void {
    const gl = this.gl
    this.width = width
    this.height = height
    this.aspect = width / height
    const [sw, sh] = gridSize(width, height, SIM_SHORT)
    const [dw, dh] = gridSize(width, height, this.dyeShort)
    const [ww, wh] = gridSize(width, height, WAVE_SHORT)
    if (this.velocity && this.velocity.width === sw && this.velocity.height === sh &&
      this.dye.width === dw && this.dye.height === dh) return
    this.velocity = this.resample(this.velocity, sw, sh, this.f2)
    this.waves = this.resample(this.waves, ww, wh, this.f2)
    this.dye = this.resample(this.dye, dw, dh, this.f4)
    this.pressure?.dispose()
    this.divergence?.dispose()
    this.curl?.dispose()
    this.pressure = new DoubleTarget(gl, sw, sh, this.f1)
    this.divergence = new Target(gl, sw, sh, this.f1)
    this.curl = new Target(gl, sw, sh, this.f1)
    this.velocityTmp?.dispose()
    this.velocityTmp = new DoubleTarget(gl, sw, sh, this.f2)
    this.dyeTmp?.dispose()
    this.dyeTmp = null
  }

  private resample(old: DoubleTarget | undefined, w: number, h: number, f: Format): DoubleTarget {
    const next = new DoubleTarget(this.gl, w, h, f)
    if (old) {
      const p = this.p.copy.use()
      this.gl.uniform2f(p.u('texelSize'), 1 / w, 1 / h)
      this.gl.uniform1i(p.u('uTexture'), old.read.bind(0))
      this.gl.uniform1f(p.u('value'), 1)
      this.pass(next.write)
      next.swap()
      old.dispose()
    }
    return next
  }

  get velocityGridShort(): number {
    return SIM_SHORT
  }

  get dyeGridShort(): number {
    return this.dyeShort
  }

  /** Changes the dye grid's short side, keeping the ink already there. */
  setDyeShort(short: number): void {
    this.dyeShort = short
    this.resize(this.width, this.height)
  }

  /** Clears all ink and motion. */
  clear(): void {
    this.velocity.clear()
    this.dye.clear()
    this.pressure.clear()
    this.waves.clear()
  }

  /** Dips the water surface at a point; radius as a fraction of the short side. */
  addRipple(x: number, y: number, depth: number, radius: number): void {
    this.splat(this.waves, x, y, [-depth, -depth, 0, 0], radius)
  }

  /**
   * Adds force at a point. x, y in 0..1 from the top left of the window; force in velocity-grid
   * texels per second (x right, y down); radius as a fraction of the window's short side.
   */
  addForce(x: number, y: number, fx: number, fy: number, radius: number): void {
    this.splat(this.velocity, x, y, [fx, -fy, 0, 0], radius)
  }

  /** Adds density of one ink (0, 1 or 2) at a point, same units as addForce. */
  addInk(x: number, y: number, ink: number, amount: number, radius: number): void {
    const value = [0, 0, 0, 0]
    value[ink] = amount
    this.splat(this.dye, x, y, value, radius)
  }

  /**
   * Adds a soft vortex at a point. Strength in velocity-grid texels per second at about the radius;
   * positive turns counter-clockwise on screen.
   */
  addVortex(x: number, y: number, strength: number, radius: number): void {
    const gl = this.gl
    const p = this.p.vortex.use()
    gl.uniform2f(p.u('texelSize'), this.velocity.texel[0], this.velocity.texel[1])
    gl.uniform1i(p.u('uTarget'), this.velocity.read.bind(0))
    gl.uniform1f(p.u('aspect'), this.aspect)
    gl.uniform2f(p.u('point'), x, 1 - y)
    gl.uniform1f(p.u('radius'), radius * Math.min(1, this.aspect))
    gl.uniform1f(p.u('strength'), strength)
    this.pass(this.velocity.write)
    this.velocity.swap()
  }

  private splat(target: DoubleTarget, x: number, y: number, value: number[], radius: number): void {
    const gl = this.gl
    const p = this.p.splat.use()
    // The shader measures the radius in window heights.
    const r = radius * Math.min(1, this.aspect)
    gl.uniform2f(p.u('texelSize'), target.texel[0], target.texel[1])
    gl.uniform1i(p.u('uTarget'), target.read.bind(0))
    gl.uniform1f(p.u('aspect'), this.aspect)
    gl.uniform2f(p.u('point'), x, 1 - y)
    gl.uniform4f(p.u('value'), value[0], value[1], value[2], value[3])
    gl.uniform1f(p.u('radius'), r)
    this.pass(target.write)
    target.swap()
  }

  step(dt: number, s: StepSettings): void {
    const gl = this.gl
    this.time += dt
    this.stepWaves(dt, s.rippleDamping)
    const v = this.velocity
    const [tx, ty] = v.texel

    let p = this.p.curl.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
    this.pass(this.curl)

    p = this.p.vorticity.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
    gl.uniform1i(p.u('uCurl'), this.curl.bind(1))
    gl.uniform1f(p.u('curl'), s.vorticity)
    gl.uniform1f(p.u('dt'), dt)
    this.pass(v.write)
    v.swap()

    if (s.drift > 0) {
      p = this.p.drift.use()
      gl.uniform2f(p.u('texelSize'), tx, ty)
      gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
      gl.uniform1f(p.u('aspect'), this.aspect)
      gl.uniform1f(p.u('time'), this.time)
      gl.uniform1f(p.u('strength'), s.drift)
      gl.uniform1f(p.u('dt'), dt)
      this.pass(v.write)
      v.swap()
    }

    if (s.buoyancy !== 0) {
      p = this.p.buoyancy.use()
      gl.uniform2f(p.u('texelSize'), tx, ty)
      gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
      gl.uniform1i(p.u('uDye'), this.dye.read.bind(1))
      gl.uniform1f(p.u('buoyancy'), s.buoyancy)
      gl.uniform1f(p.u('dt'), dt)
      this.pass(v.write)
      v.swap()
    }

    if (s.viscosity > 0) this.diffuse(v, this.velocityTmp, s.viscosity * dt, Math.max(1, Math.round(s.viscosityIterations)))

    p = this.p.divergence.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
    this.pass(this.divergence)

    p = this.p.copy.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uTexture'), this.pressure.read.bind(0))
    gl.uniform1f(p.u('value'), PRESSURE_KEEP)
    this.pass(this.pressure.write)
    this.pressure.swap()

    p = this.p.pressure.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uDivergence'), this.divergence.bind(0))
    for (let i = 0; i < PRESSURE_ITERATIONS; i++) {
      gl.uniform1i(p.u('uPressure'), this.pressure.read.bind(1))
      this.pass(this.pressure.write)
      this.pressure.swap()
    }

    p = this.p.gradient.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform1i(p.u('uPressure'), this.pressure.read.bind(0))
    gl.uniform1i(p.u('uVelocity'), v.read.bind(1))
    this.pass(v.write)
    v.swap()

    p = this.p.advection.use()
    gl.uniform2f(p.u('texelSize'), tx, ty)
    gl.uniform2f(p.u('velocityTexel'), tx, ty)
    gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
    gl.uniform1i(p.u('uSource'), v.read.bind(0))
    gl.uniform1f(p.u('dt'), dt)
    gl.uniform1f(p.u('dissipation'), s.velocityFade)
    this.pass(v.write)
    v.swap()

    // Dye: MacCormack keeps thin threads sharp; semi-Lagrangian when sharpness is off.
    if (s.sharp) {
      p = this.p.maccormack.use()
      gl.uniform2f(p.u('velocityTexel'), tx, ty)
      gl.uniform2f(p.u('sourceTexel'), this.dye.texel[0], this.dye.texel[1])
      gl.uniform1f(p.u('dt'), dt)
    }
    gl.uniform2f(p.u('texelSize'), this.dye.texel[0], this.dye.texel[1])
    gl.uniform1i(p.u('uVelocity'), v.read.bind(0))
    gl.uniform1i(p.u('uSource'), this.dye.read.bind(1))
    gl.uniform1f(p.u('dissipation'), s.dyeFade)
    this.pass(this.dye.write)
    this.dye.swap()

    if (s.inkSpread > 0) {
      this.dyeTmp ??= new DoubleTarget(gl, this.dye.width, this.dye.height, this.f4)
      this.diffuse(this.dye, this.dyeTmp, s.inkSpread * dt, SPREAD_ITERATIONS)
    }
  }

  /** Advances the ripples at their fixed rate, as many steps as dt covers. */
  private stepWaves(dt: number, dampingPerSecond: number): void {
    const gl = this.gl
    this.waveClock = Math.min(this.waveClock + dt, WAVE_STEP * 4)
    const p = this.p.waves.use()
    gl.uniform2f(p.u('texelSize'), this.waves.texel[0], this.waves.texel[1])
    gl.uniform1f(p.u('damping'), Math.exp(-dampingPerSecond * WAVE_STEP))
    while (this.waveClock >= WAVE_STEP) {
      this.waveClock -= WAVE_STEP
      gl.uniform1i(p.u('uWaves'), this.waves.read.bind(0))
      this.pass(this.waves.write)
      this.waves.swap()
    }
  }

  /** Implicit diffusion by Jacobi iterations; the result replaces target.read. */
  private diffuse(target: DoubleTarget, tmp: DoubleTarget, alpha: number, iterations: number): void {
    const gl = this.gl
    const p = this.p.diffuse.use()
    gl.uniform2f(p.u('texelSize'), target.texel[0], target.texel[1])
    gl.uniform1f(p.u('alpha'), alpha)
    gl.uniform1i(p.u('uSource'), target.read.bind(0))
    for (let i = 0; i < iterations; i++) {
      gl.uniform1i(p.u('uX'), (i === 0 ? target.read : tmp.read).bind(1))
      this.pass(tmp.write)
      tmp.swap()
    }
    const solved = tmp.read
    tmp.read = target.read
    target.read = solved
  }

  /** Draws the water to the canvas at its full (device pixel) size. */
  render(width: number, height: number, d: DisplaySettings): void {
    const gl = this.gl
    const p = this.p.display.use()
    gl.uniform2f(p.u('texelSize'), 1 / width, 1 / height)
    gl.uniform2f(p.u('dyeTexel'), this.dye.texel[0], this.dye.texel[1])
    gl.uniform1i(p.u('uDye'), this.dye.read.bind(0))
    gl.uniform1i(p.u('uWaves'), this.waves.read.bind(1))
    gl.uniform2f(p.u('waveTexel'), this.waves.texel[0], this.waves.texel[1])
    gl.uniform1f(p.u('aspect'), this.aspect)
    gl.uniform1f(p.u('lightAbsorption'), d.lightAbsorption)
    gl.uniform1f(p.u('edgeGlow'), d.edgeGlow)
    gl.uniform1f(p.u('backgroundGradient'), d.backgroundGradient)
    gl.uniform1i(p.u('shadowSamples'), Math.max(1, Math.min(8, Math.round(d.shadowSamples))))
    if (d.hover) {
      gl.uniform3f(p.u('hover'), d.hover.x, 1 - d.hover.y, d.hover.opacity)
      gl.uniform1f(p.u('hoverRadius'), d.hover.radius * Math.min(1, this.aspect))
    } else {
      gl.uniform3f(p.u('hover'), 0, 0, 0)
    }
    const absorption: number[] = []
    const scatterColour: number[] = []
    const mask: number[] = []
    const strength: number[] = []
    for (const ink of d.inks) {
      absorption.push(...(ink.mode === 'absorb' ? ink.absorption : [0, 0, 0]))
      scatterColour.push(...(ink.mode === 'scatter' ? ink.colour : [0, 0, 0]))
      mask.push(ink.mode === 'scatter' ? 1 : 0)
      strength.push(ink.mode === 'scatter' ? ink.strength : 0)
    }
    gl.uniform3f(p.u('medium'), ...d.medium)
    gl.uniformMatrix3fv(p.u('absorption'), false, absorption)
    gl.uniformMatrix3fv(p.u('scatterColour'), false, scatterColour)
    gl.uniform3fv(p.u('scatterMask'), mask)
    gl.uniform3fv(p.u('scatterStrength'), strength)
    gl.uniform1f(p.u('absorptionStrength'), d.absorptionStrength)
    gl.uniform1f(p.u('shading'), d.shading)
    gl.uniform1f(p.u('grain'), d.grain)
    gl.uniform1f(p.u('time'), this.time)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    gl.viewport(0, 0, width, height)
    gl.bindVertexArray(this.vao)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
  }

  private pass(target: Target): void {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.framebuffer)
    gl.viewport(0, 0, target.width, target.height)
    gl.bindVertexArray(this.vao)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
  }
}
