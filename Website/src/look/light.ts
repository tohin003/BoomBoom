import { Flow, type Heard, profile, SAMPLES } from './flow.ts';

export type Palette = { colors: string[]; shares: number[] };
const COLORS = 64, BLEND = 0.2;

const linear = (hex: string) => [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255).map(c => c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);

/** The cover's colours in a row from the middle out, each as long as its share (`LightStrip`). */
function strip({ colors, shares }: Palette): Float32Array {
  const row = new Float32Array(COLORS * 4), all = colors.map(linear);
  for (let i = 0; i < COLORS; i++) for (let sample = 0; sample < 15; sample++) {
    let rest = (i + 0.5) / COLORS + ((sample + 0.5) / 15 - 0.5) * BLEND, at = shares.findIndex(share => { if (rest < share) return true; rest -= share; return false; });
    if (at < 0) at = shares.length - 1;
    for (let c = 0; c < 3; c++) row[4 * i + c]! += all[at]![c]! / 15;
  }
  return row;
}

const VERTEX = `#version 300 es
out vec2 at; void main() { vec2 c = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2); gl_Position = vec4(c * 2. - 1., 0, 1); at = vec2(c.x, 1. - c.y); }`;
/** The Mac app's shader (`LightShader`), from Metal to GLSL, for a screen that goes no brighter than white. */
const FRAGMENT = `#version 300 es
precision highp float;
in vec2 at; out vec4 color_;
uniform vec2 size; uniform float middle, half_, height, corner, tilt, drift; uniform highp sampler2D rows;
const float titleLight = .105;
float hash(vec2 p) { vec3 q = fract(p.xyx * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
vec3 encoded(vec3 c) { return mix(1.055 * pow(max(c, 0.), vec3(1. / 2.4)) - .055, 12.92 * c, lessThanEqual(c, vec3(.0031308))); }
float rounded_(float a, float b, float k) { float h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k / 4.; }
vec4 curve(int row, int count, float place) {
  int i = int(floor(place)); float t = place - floor(place), u = 1. - t;
  vec4 w = vec4(u * u * u, 3. * t * t * t - 6. * t * t + 4., 3. * u * u * u - 6. * u * u + 4., t * t * t) / 6., sum = vec4(0);
  for (int k = 0; k < 4; k++) sum += w[k] * texelFetch(rows, ivec2(clamp(i + k - 1, 0, count - 1), row), 0);
  return sum;
}
void main() {
  vec2 p = at * size; float x = p.x - middle, out_ = abs(x), whole = max(middle, size.x - middle);
  float edge = p.y, d = p.y, beside = max(out_ - half_, 0.), drape = exp(-pow(beside / 110., 1.7));
  float room = 0., full = 0., cover = 0., near = 1. - smoothstep(0., height > 0. ? 4. : 7., p.y);
  if (height > 0.) {
    vec2 q = vec2(out_ - (half_ - corner), p.y - (height - corner));
    float far = length(max(q, 0.)), box = far + min(max(q.x, q.y), 0.) - corner;
    edge = max(rounded_(p.y, box, 6.), 0.); near = max(near, clamp(1. - .25 * box, 0., 1.));
    float over = p.y - height * drape; d = .5 * (over + sqrt(over * over + 16.));
    float turn = 1. - max(q.y, 0.) / max(far, .001), along = .5 * (q.x - sqrt(q.x * q.x + 700.)) + 62. * turn, below = max(p.y - height, 0.);
    room = exp(5.8 - 1.1 * sqrt(max(along + 60. - 30. * below / (32. + below), 0.))); full = min(room, 1.);
    cover = 1. - smoothstep(-10., 24. + 3. * below, along);
  }
  vec4 here = curve(0, ${SAMPLES}, pow(clamp(out_ / whole, 0., 1.), 1. / 1.5) * ${SAMPLES - 1}.);
  float seen = clamp(here.w + (x < 0. ? -1. : 1.) * drift * sin(3.14159265 * clamp(here.w, 0., 1.)), 0., 1.);
  vec3 color = curve(1, ${COLORS}, seen * ${COLORS}. - .5).rgb;
  here.xz *= 1. + .35 * tilt * x / sqrt(x * x + 14400.);
  float bright = max(dot(color, vec3(.2126, .7152, .0722)), .1), depth = max(here.y, .5), core = 8. * here.z + 2. * here.x;
  core *= 1.5 / sqrt(1. + .4 * core);
  float down = mix(d, edge, full) / depth, body = here.x * (.6 * exp(-down) + .4 * exp(-.25 * down * down)), rim = exp(-edge / (2.4 + 4. * depth / (depth + 15.)));
  float most = titleLight / bright * (.6 + 12. / (30. + edge)), more = 1.9 * body + core * rim;
  body = body * most / sqrt(body * body + most * most) + more * room / sqrt(more * more + room * room + 1e-12);
  float thin = height > 0. ? clamp(1. - edge * edge / 4.5, 0., 1.) : 1., line = near * thin * thin, e = body + core * (.25 + .4 * drape) * line * line;
  float way = p.y / size.y, left = 1. - way * way * way; e *= left * left;
  float hit = max(near, full); vec3 lit = mix(color, vec3(1), .4 * hit * rim * rim * clamp((here.x - 1.2) / 1.8, 0., 1.));
  float strength = 1. - exp(-e); vec3 shown = encoded(lit * strength);
  float peak = max(max(shown.r, shown.g), shown.b), grain = (hash(gl_FragCoord.xy) + hash(gl_FragCoord.yx + 71.) - 1.) / 255.;
  shown = max(shown + grain * clamp(peak / .03, 0., 1.), 0.);
  float solid = sqrt(min(strength, 1.)); color_ = vec4(shown, mix(solid * .12 / (solid + .12), solid, max(near, cover)));
}`;

/** One WebGL picture for all the lights of the page: setting one up can hold a page for a good part of a second, so it
 *  happens once, when nobody waits for it, and the shader is made beside the page where the browser can. */
class Painter {
  private canvas = document.createElement('canvas'); private gl: WebGL2RenderingContext | null; private where: Record<string, WebGLUniformLocation | null> = {};
  private program: WebGLProgram | null = null; private isReady = false; private beside: { COMPLETION_STATUS_KHR: number } | null = null;

  constructor() {
    const gl = this.gl = this.canvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true, antialias: false, depth: false, powerPreference: 'low-power' });
    if (gl) this.build(gl);
    this.canvas.addEventListener('webglcontextlost', event => { event.preventDefault(); this.gl = null; });
    this.canvas.addEventListener('webglcontextrestored', () => { this.gl = gl; if (gl) this.build(gl); });
  }

  private build(gl: WebGL2RenderingContext) {
    this.isReady = false; this.beside = gl.getExtension('KHR_parallel_shader_compile');
    const program = this.program = gl.createProgram();
    for (const [kind, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]] as const) { const shader = gl.createShader(kind)!; gl.shaderSource(shader, source); gl.compileShader(shader); gl.attachShader(program, shader); }
    gl.linkProgram(program);
  }

  /** False until the shader is made; without WebGL 2, for good. */
  private ready(gl: WebGL2RenderingContext): boolean {
    const program = this.program;
    if (this.isReady || !program) return this.isReady;
    if (this.beside && !gl.getProgramParameter(program, this.beside.COMPLETION_STATUS_KHR)) return false;
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) { this.program = null; return false; }
    gl.useProgram(program);
    for (const name of ['size', 'middle', 'half_', 'height', 'corner', 'tilt', 'drift']) this.where[name] = gl.getUniformLocation(program, name);
    gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
    for (const [key, value] of [[gl.TEXTURE_MIN_FILTER, gl.NEAREST], [gl.TEXTURE_MAG_FILTER, gl.NEAREST], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]] as const) gl.texParameteri(gl.TEXTURE_2D, key, value);
    return this.isReady = true;
  }

  /** Paints one light and puts it on that light's own canvas. */
  paint(to: CanvasRenderingContext2D, rows: Float32Array, numbers: { width: number; height: number; middle: number; notch: number; tilt: number; drift: number }): boolean {
    const { gl, canvas, where } = this, { width, height } = to.canvas;
    if (!gl || !this.ready(gl)) return false;
    // It only grows: the lights take turns on it.
    if (canvas.width < width || canvas.height < height) { canvas.width = Math.max(canvas.width, width); canvas.height = Math.max(canvas.height, height); }
    gl.viewport(0, 0, width, height);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, SAMPLES, 2, 0, gl.RGBA, gl.FLOAT, rows);
    gl.uniform2f(where.size!, numbers.width, numbers.height); gl.uniform1f(where.middle!, numbers.width / 2); gl.uniform1f(where.half_!, numbers.middle / 2);
    gl.uniform1f(where.height!, numbers.notch); gl.uniform1f(where.corner!, 8); gl.uniform1f(where.tilt!, numbers.tilt); gl.uniform1f(where.drift!, numbers.drift);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    to.clearRect(0, 0, width, height); to.drawImage(canvas, 0, canvas.height - height, width, height, 0, 0, width, height);
    return true;
  }
}
let painter: Painter | undefined;
export const prepareLight = () => painter ??= new Painter();

/** Where the light hangs: a notch in CSS pixels, or none. */
export interface Place { notch: { width: number; height: number } | null }

/** The light along the top of the screen, on a canvas as wide as that screen. Without WebGL 2 the canvas stays clear. */
export class Light {
  private pen: CanvasRenderingContext2D; private flow = new Flow(); private rows = new Float32Array(SAMPLES * 4 * 2); private wanted: Float32Array; private colors: Float32Array; private isDark = true;
  private width = 0; private height = 0;

  constructor(private canvas: HTMLCanvasElement, palette: Palette, public place: Place, private intensity = 0.6) {
    this.colors = strip(palette); this.wanted = this.colors.slice(); this.pen = canvas.getContext('2d')!;
    new ResizeObserver(() => { this.width = 0; }).observe(canvas);
  }

  setPalette(palette: Palette): void { this.wanted = strip(palette); }

  draw(heard: Heard, isCalm: boolean, elapsed: number, time: number): void {
    this.flow.follow(heard, isCalm, elapsed);
    if (this.flow.presence < 0.002) { if (!this.isDark) { this.pen.clearRect(0, 0, this.canvas.width, this.canvas.height); this.isDark = true; } return; }
    if (!this.width) {
      this.width = this.canvas.clientWidth; this.height = this.canvas.clientHeight; if (!this.width) return;
      // The light is soft: half the pixels of a sharp screen are enough.
      const scale = Math.min(devicePixelRatio, 1.5);
      this.canvas.width = Math.round(this.width * scale); this.canvas.height = Math.round(this.height * scale);
    }
    const { width, height } = this, notch = this.place.notch, middle = notch?.width ?? 190, step = 1 - Math.exp(-elapsed / 0.45);
    for (let i = 0; i < this.colors.length; i++) this.colors[i]! += (this.wanted[i]! - this.colors[i]!) * step;
    profile(this.flow, width / 2, middle, notch?.height ?? 0, this.intensity, this.rows);
    this.rows.set(this.colors, SAMPLES * 4);
    if (prepareLight().paint(this.pen, this.rows, { width, height, middle, notch: notch?.height ?? 0, tilt: this.flow.tilt, drift: isCalm ? 0 : 0.07 * Math.sin(2 * Math.PI * (time / 46)) })) this.isDark = false;
  }
}
