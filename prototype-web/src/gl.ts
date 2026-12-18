/** Small WebGL2 helpers: programs, render targets and full-window passes. */

export class Program {
  readonly program: WebGLProgram
  private readonly uniforms = new Map<string, WebGLUniformLocation>()

  constructor(private readonly gl: WebGL2RenderingContext, vertex: WebGLShader, fragmentSource: string) {
    const fragment = compile(gl, gl.FRAGMENT_SHADER, fragmentSource)
    const program = gl.createProgram()!
    gl.attachShader(program, vertex)
    gl.attachShader(program, fragment)
    gl.linkProgram(program)
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Program link failed: ${gl.getProgramInfoLog(program)}`)
    }
    this.program = program
    const count = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS) as number
    for (let i = 0; i < count; i++) {
      const name = gl.getActiveUniform(program, i)!.name
      this.uniforms.set(name, gl.getUniformLocation(program, name)!)
    }
  }

  use(): this {
    this.gl.useProgram(this.program)
    return this
  }

  /** Uniform location, or null if the shader does not use it (the GL calls then do nothing). */
  u(name: string): WebGLUniformLocation | null {
    return this.uniforms.get(name) ?? null
  }
}

export function compile(gl: WebGL2RenderingContext, type: number, source: string): WebGLShader {
  const shader = gl.createShader(type)!
  gl.shaderSource(shader, source)
  gl.compileShader(shader)
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
    throw new Error(`Shader compile failed: ${gl.getShaderInfoLog(shader)}`)
  }
  return shader
}

export interface Format {
  internal: number
  format: number
}

export class Target {
  readonly texture: WebGLTexture
  readonly framebuffer: WebGLFramebuffer
  readonly texel: [number, number]

  constructor(private readonly gl: WebGL2RenderingContext, readonly width: number, readonly height: number, f: Format) {
    this.texture = gl.createTexture()!
    gl.bindTexture(gl.TEXTURE_2D, this.texture)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
    gl.texImage2D(gl.TEXTURE_2D, 0, f.internal, width, height, 0, f.format, gl.HALF_FLOAT, null)
    this.framebuffer = gl.createFramebuffer()!
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer)
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.texture, 0)
    gl.viewport(0, 0, width, height)
    gl.clearColor(0, 0, 0, 1)
    gl.clear(gl.COLOR_BUFFER_BIT)
    this.texel = [1 / width, 1 / height]
  }

  /** Binds the texture to a unit and returns the unit, for a sampler uniform. */
  bind(unit: number): number {
    this.gl.activeTexture(this.gl.TEXTURE0 + unit)
    this.gl.bindTexture(this.gl.TEXTURE_2D, this.texture)
    return unit
  }

  clear(): void {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer)
    gl.clearColor(0, 0, 0, 1)
    gl.clear(gl.COLOR_BUFFER_BIT)
  }

  dispose(): void {
    this.gl.deleteTexture(this.texture)
    this.gl.deleteFramebuffer(this.framebuffer)
  }
}

/** Two targets read from one and written to the other, swapped after each pass. */
export class DoubleTarget {
  read: Target
  write: Target

  constructor(gl: WebGL2RenderingContext, readonly width: number, readonly height: number, f: Format) {
    this.read = new Target(gl, width, height, f)
    this.write = new Target(gl, width, height, f)
  }

  get texel(): [number, number] {
    return this.read.texel
  }

  swap(): void {
    const t = this.read
    this.read = this.write
    this.write = t
  }

  clear(): void {
    this.read.clear()
    this.write.clear()
  }

  dispose(): void {
    this.read.dispose()
    this.write.dispose()
  }
}

/** Picks a half-float format the GPU can render to, widening to more channels if needed. */
export function renderableFormat(gl: WebGL2RenderingContext, channels: 1 | 2 | 4): Format {
  const options: Format[] = [
    { internal: gl.R16F, format: gl.RED },
    { internal: gl.RG16F, format: gl.RG },
    { internal: gl.RGBA16F, format: gl.RGBA },
  ].slice(channels === 1 ? 0 : channels === 2 ? 1 : 2)
  for (const f of options) {
    if (canRender(gl, f)) return f
  }
  throw new Error('This GPU cannot render to half-float textures')
}

function canRender(gl: WebGL2RenderingContext, f: Format): boolean {
  const tex = gl.createTexture()
  gl.bindTexture(gl.TEXTURE_2D, tex)
  gl.texImage2D(gl.TEXTURE_2D, 0, f.internal, 4, 4, 0, f.format, gl.HALF_FLOAT, null)
  const fb = gl.createFramebuffer()
  gl.bindFramebuffer(gl.FRAMEBUFFER, fb)
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0)
  const ok = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE
  gl.deleteFramebuffer(fb)
  gl.deleteTexture(tex)
  return ok
}
