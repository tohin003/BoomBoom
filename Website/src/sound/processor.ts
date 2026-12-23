import { APART, type Separation, type SoundSettings, vector } from './settings.ts';

interface Exports {
  memory: WebAssembly.Memory; alloc(bytes: number): number;
  create(rate: number): number; latency(dsp: number): number; set(dsp: number, vector: number): void; separate(dsp: number, amount: number, degrees: number): void;
  process(dsp: number, left: number, right: number, frames: number, silent: number): number;
  response(vector: number, rate: number, frequencies: number, count: number, out: number): void;
}
const RATE = 48000, POINTS = 512, BLOCK = 4800;
const EVERYWHERE = Array.from({ length: 256 }, (_, i) => 20 * 1000 ** (i / 255));

/** BoomBoom's processor on the page itself: for the curve it really makes, and for the tests. What is heard runs in station.js. */
export class Processor {
  private x: Exports; private dsp = 0; private at: { vector: number; left: number; right: number; hz: number; db: number };

  constructor(code: BufferSource) {
    const module = new WebAssembly.Module(code);
    const env = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) =>
      [name, name === 'exp2' ? (x: number) => 2 ** x : name === 'log10f' ? Math.log10 : (Math as unknown as Record<string, WebAssembly.ImportValue>)[name]!]));
    const x = this.x = new WebAssembly.Instance(module, { env }).exports as unknown as Exports;
    this.at = { vector: x.alloc(24 * 4), left: x.alloc(BLOCK * 4), right: x.alloc(BLOCK * 4), hz: x.alloc(POINTS * 8), db: x.alloc(POINTS * 8) };
  }

  private put(sound: SoundSettings, headroom = 0) { new Float32Array(this.x.memory.buffer, this.at.vector, 24).set(vector(sound, headroom)); }

  /** Decibels at each of up to 512 frequencies: what the settings do, or would do with the master switch on. */
  response(sound: SoundSettings, frequencies: number[]): Float64Array {
    this.put({ ...sound, isEnabled: true });
    new Float64Array(this.x.memory.buffer, this.at.hz, frequencies.length).set(frequencies);
    this.x.response(this.at.vector, RATE, this.at.hz, frequencies.length, this.at.db);
    return new Float64Array(this.x.memory.buffer, this.at.db, frequencies.length).slice();
  }

  /** What the curve lifts at its highest, in tenths of a decibel: the room that automatic headroom makes. */
  headroom(sound: SoundSettings): number { const peak = Math.max(...this.response(sound, EVERYWHERE)); return peak < 0.05 ? 0 : Math.ceil(peak * 10) / 10; }

  /** A song from its start, in place. Returns the delay in samples. */
  run(sound: SoundSettings, left: Float32Array, right: Float32Array, separation: Separation = APART.off): number {
    const { x, at } = this;
    this.dsp ||= x.create(RATE); this.put(sound); x.set(this.dsp, at.vector); x.separate(this.dsp, ...separation);
    for (let from = 0; from < left.length; from += BLOCK) {
      const l = left.subarray(from, from + BLOCK), r = right.subarray(from, from + BLOCK);
      new Float32Array(x.memory.buffer, at.left, l.length).set(l); new Float32Array(x.memory.buffer, at.right, l.length).set(r);
      x.process(this.dsp, at.left, at.right, l.length, 0);
      l.set(new Float32Array(x.memory.buffer, at.left, l.length)); r.set(new Float32Array(x.memory.buffer, at.right, l.length));
    }
    return x.latency(this.dsp);
  }
}
