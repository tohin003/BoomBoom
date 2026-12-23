// The sound's last station, on the browser's own sound thread: BoomBoom's processor (sound.wasm) over the loop, and
// everything the page shows, measured here on what leaves for the loudspeaker.
const BLOCK = 128, FADE = 960, METER = 6 /* 16 ms */;
/** The wave's height between the samples as well as at them: four points for each sample, 12 taps each. */
const TAPS = 12;
const WEIGHTS = [0.25, 0.5, 0.75].map(part => {
  const row = Array.from({ length: TAPS }, (_, i) => { const x = i - TAPS / 2 + 1 - part; return Math.sin(Math.PI * x) / (Math.PI * x) * (0.5 + 0.5 * Math.cos(Math.PI * x / (TAPS / 2 + 1))); });
  const sum = row.reduce((a, b) => a + b); return row.map(w => w / sum);
});

const LISTENING = [1 - Math.exp(-2 * Math.PI * 110 / sampleRate), 2 * Math.sin(Math.PI * 700 / sampleRate), 1 - Math.exp(-2 * Math.PI * 7000 / sampleRate)];

registerProcessor('station', class extends AudioWorkletProcessor {
  constructor({ processorOptions: { code, left, right, place } }) {
    super();
    const module = new WebAssembly.Module(code);
    const env = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) => [name, name === 'exp2' ? x => 2 ** x : name === 'log10f' ? Math.log10 : Math[name]]));
    const x = this.x = new WebAssembly.Instance(module, { env }).exports;
    this.dsp = x.create(sampleRate);
    this.at = { left: x.alloc(4 * BLOCK), right: x.alloc(4 * BLOCK), vector: x.alloc(4 * 24), levels: x.alloc(4 * 8), spectrum: x.alloc(4 * 48) };
    const view = (at, n) => new Float32Array(x.memory.buffer, at, n);
    this.left = view(this.at.left, BLOCK); this.right = view(this.at.right, BLOCK); this.vector = view(this.at.vector, 24);
    this.levels = view(this.at.levels, 8); this.spectrum = view(this.at.spectrum, 48);
    this.song = [left, right]; this.place = Math.floor(place * left.length) % left.length; /** Where the listener wants to be: the sound fades out, jumps and comes back. */ this.jump = null; this.seeks = 0; this.fade = 0; this.isPlaying = false; this.blocks = 0;
    /** What went in, kept for as long as the processor takes. */
    this.delay = x.latency(this.dsp); this.past = [0, 1].map(() => new Float32Array(this.delay + BLOCK)); this.pastAt = 0;
    this.isUntouched = true; this.isSettled = false; this.compared = 0; this.changed = 0;
    this.tail = [0, 1].map(() => new Float32Array(BLOCK + TAPS)); this.truePeak = 0;
    /** Three filters for the hits: the kick under 110 Hz, the voice around 700 Hz, the hats over 7 kHz. */
    this.low = 0; this.mid = [0, 0]; this.high = 0; this.powers = [0, 0, 0];
    this.port.onmessage = ({ data }) => {
      if (data.t === 'play') this.isPlaying = data.on;
      else if (data.t === 'seek') this.jump = data;
      else { this.vector.set(data.vector); this.separation = data.separation; this.isNew = true; this.isUntouched = data.isUntouched; this.isSettled = false; this.compared = this.changed = 0; }
    };
  }

  /** Every sample that leaves against the one that came in: the same 32 bits, or not. After a change the sound glides back
   *  first; counting starts with the first whole block that is itself again, and from then on nothing is forgiven. */
  check() {
    if (!this.isUntouched) return;
    const size = this.delay + BLOCK; let changed = 0, isSound = false;
    for (let i = 0, then = (this.pastAt + BLOCK) % size; i < BLOCK; i++, then = then + 1 === size ? 0 : then + 1) {
      if (this.past[0][then] !== this.left[i] || this.past[1][then] !== this.right[i]) changed++;
      if (this.left[i] !== 0) isSound = true;
    }
    if (!this.isSettled) this.isSettled = isSound && changed === 0;
    else { this.compared += BLOCK; this.changed += changed; }
  }

  measure(samples, tail) {
    tail.copyWithin(0, BLOCK); tail.set(samples, TAPS);
    let peak = this.truePeak;
    for (let i = 0; i < BLOCK; i++) {
      const here = Math.abs(samples[i]); if (here > peak) peak = here;
      for (const row of WEIGHTS) { let sum = 0; for (let k = 0; k < TAPS; k++) sum += row[k] * tail[i + k]; if (sum < 0) sum = -sum; if (sum > peak) peak = sum; }
    }
    this.truePeak = peak;
  }

  listen() {
    const [a, b, c] = LISTENING;
    for (let i = 0; i < BLOCK; i++) {
      const x = 0.5 * (this.left[i] + this.right[i]);
      this.low += a * (x - this.low); this.high += c * (x - this.high);
      this.mid[0] += b * this.mid[1]; this.mid[1] += b * (x - this.mid[0] - 1.2 * this.mid[1]);
      const sharp = x - this.high;
      this.powers[0] += this.low * this.low; this.powers[1] += this.mid[1] * this.mid[1]; this.powers[2] += sharp * sharp;
    }
  }

  process(_, [out]) {
    if (this.isNew) { this.isNew = false; this.x.set(this.dsp, this.at.vector); this.x.separate(this.dsp, ...this.separation); }
    if (this.jump && this.fade === 0) { this.place = Math.floor(this.jump.place * this.song[0].length) % this.song[0].length; this.seeks = this.jump.count; this.jump = null; }
    const [songLeft, songRight] = this.song, isOn = this.isPlaying && !this.jump, isHeard = this.isPlaying || this.fade > 0, size = this.delay + BLOCK;
    for (let i = 0; i < BLOCK; i++) {
      this.fade = isOn ? Math.min(1, this.fade + 1 / FADE) : Math.max(0, this.fade - 1 / FADE);
      this.left[i] = songLeft[this.place] * this.fade; this.right[i] = songRight[this.place] * this.fade;
      if (isHeard && ++this.place === songLeft.length) this.place = 0;
      const j = (this.pastAt + i) % size; this.past[0][j] = this.left[i]; this.past[1][j] = this.right[i];
    }
    const isSilent = this.x.process(this.dsp, this.at.left, this.at.right, BLOCK, isHeard ? 0 : 1);
    if (isSilent) { this.left.fill(0); this.right.fill(0); }
    if (isHeard) this.check();
    this.pastAt = (this.pastAt + BLOCK) % size;
    out[0].set(this.left); out[1]?.set(this.right);
    this.measure(this.left, this.tail[0]); this.measure(this.right, this.tail[1]); this.listen();
    if (++this.blocks % METER === 0 && (isHeard || !isSilent)) {
      this.x.levels(this.dsp, this.at.levels); this.x.spectrum(this.dsp, this.at.spectrum, 48);
      this.port.postMessage({ time: currentTime, place: this.place / songLeft.length, seeks: this.seeks, levels: this.levels.slice(), truePeak: this.truePeak, powers: this.powers.map(p => p / (BLOCK * METER)), spectrum: this.spectrum.slice(), compared: this.compared, changed: this.changed, delay: this.delay });
      this.truePeak = 0; this.powers = [0, 0, 0];
    }
    return true;
  }
});
