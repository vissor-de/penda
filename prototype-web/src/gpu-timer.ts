/**
 * Measures GPU time per frame with EXT_disjoint_timer_query_webgl2 where the browser offers it.
 * Results arrive a few frames late; ms() is the average of the recent ones, or null if unavailable.
 */
export class GpuTimer {
  private readonly ext: { TIME_ELAPSED_EXT: number; GPU_DISJOINT_EXT: number } | null
  private readonly pending: WebGLQuery[] = []
  private active: WebGLQuery | null = null
  private readonly samples: number[] = []

  constructor(private readonly gl: WebGL2RenderingContext) {
    this.ext = gl.getExtension('EXT_disjoint_timer_query_webgl2')
  }

  get available(): boolean {
    return this.ext !== null
  }

  begin(): void {
    if (!this.ext || this.active || this.pending.length >= 4) return
    this.active = this.gl.createQuery()
    if (this.active) this.gl.beginQuery(this.ext.TIME_ELAPSED_EXT, this.active)
  }

  end(): void {
    if (!this.ext || !this.active) return
    this.gl.endQuery(this.ext.TIME_ELAPSED_EXT)
    this.pending.push(this.active)
    this.active = null
  }

  /** Collects finished results; returns how many samples are held. */
  poll(): number {
    const gl = this.gl
    if (!this.ext) return 0
    const disjoint = gl.getParameter(this.ext.GPU_DISJOINT_EXT) as boolean
    while (this.pending.length > 0 && gl.getQueryParameter(this.pending[0], gl.QUERY_RESULT_AVAILABLE)) {
      const q = this.pending.shift()!
      const ns = gl.getQueryParameter(q, gl.QUERY_RESULT) as number
      gl.deleteQuery(q)
      if (!disjoint) {
        this.samples.push(ns / 1e6)
        if (this.samples.length > 60) this.samples.shift()
      }
    }
    return this.samples.length
  }

  ms(): number | null {
    if (this.samples.length === 0) return null
    return this.samples.reduce((a, b) => a + b, 0) / this.samples.length
  }

  reset(): void {
    this.samples.length = 0
  }
}
