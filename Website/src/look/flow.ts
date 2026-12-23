// The Mac app's light, moved here line by line: `LightFlow` and `LightProfile` in Packages/BoomMac. This is where the
// song becomes light; light.ts only draws it.

type Drum = 'kick' | 'snare' | 'hat';
const DRUMS: Drum[] = ['kick', 'snare', 'hat'], LIFE = { kick: 0.8, snare: 0.65, hat: 0.6 }, TONES = 24, TAU = 2 * Math.PI;

/** The song at one moment, each 0...1 but `tilt` (-1 left ... 1 right). */
export interface Heard { presence: number; level: number; tilt: number; voice: number; kick: number; snare: number; hat: number; tones: number[] }
export const nothing = (): Heard => ({ presence: 0, level: 0, tilt: 0, voice: 0, kick: 0, snare: 0, hat: 0, tones: Array(TONES).fill(0) });

export const approach = (value: number, target: number, rise: number, fall: number, elapsed: number) => value + (target - value) * (1 - Math.exp(-elapsed / (target > value ? rise : fall)));

interface Swell { drum: Drum; strength: number; age: number }
const TICK = 0.025, TRAVEL = 1.4, BEATING = -0.4;

export class Flow {
  presence = 0; level = 0; tilt = 0; tones: number[] = Array(TONES).fill(0); swells: Swell[] = []; lull = BEATING; clock = 0; isCalm = false;
  private sung = 0; private held = 0; private voices: number[] = Array(60).fill(0); private heard = { kick: 0, snare: 0, hat: 0 };

  get lows() { return this.tones.slice(0, 6).reduce((a, b) => a + b) / 6; }
  get highs() { return this.tones.slice(-8).reduce((a, b) => a + b) / 8; }

  follow(now: Heard, isCalm: boolean, elapsed: number): void {
    const glide = (value: number, to: number, rise: number, fall: number) => approach(value, to, isCalm ? 0.5 : rise, isCalm ? 0.5 : fall, elapsed);
    this.isCalm = isCalm; this.presence = now.presence;
    this.level = glide(this.level, now.level, 0.05, 0.18);
    this.tilt = glide(this.tilt, isCalm ? 0 : now.tilt, 0.2, 0.2);
    let even = isCalm ? now.tones.map(() => now.level) : now.tones;
    for (let round = 0; round < 2; round++) even = even.map((x, i) => (even[Math.max(i - 1, 0)]! + 2 * x + even[Math.min(i + 1, TONES - 1)]!) / 4);
    this.tones = this.tones.map((x, i) => glide(x, even[i]!, 0.04, 0.16));

    for (const swell of this.swells) swell.age += elapsed;
    this.swells = isCalm ? [] : this.swells.filter(swell => swell.age < LIFE[swell.drum]);
    for (const drum of DRUMS) { if (!isCalm && now[drum] > this.heard[drum] + 0.03) this.swells.push({ drum, strength: now[drum], age: 0 }); this.heard[drum] = now[drum]; }
    this.swells = this.swells.slice(-12);
    this.lull = this.swells.some(swell => swell.drum !== 'hat') ? Math.max(this.lull - 3 * elapsed, BEATING) : Math.min(this.lull + 0.5 * elapsed, 1);

    const before = this.sung;
    this.held = approach(this.held, Math.abs(now.voice - before) < 0.25 * now.voice ? 1 : 0, 0.5, 0.05, elapsed);
    this.sung = glide(before, now.voice, 0.03, 0.03);
    if (isCalm) { this.voices.fill(this.sung); return; }
    const start = this.clock; this.clock += elapsed;
    for (let tick = Math.floor(start / TICK) + 1; tick <= Math.floor(this.clock / TICK); tick++) {
      const time = tick * TICK, part = elapsed > 0 ? Math.min(Math.max((time - start) / elapsed, 0), 1) : 1;
      this.voices.pop(); this.voices.unshift((before + (this.sung - before) * part) * this.roll(time));
    }
  }

  private roll(time: number) { return 1 - 0.4 * this.held * (1 - Math.sin(TAU * time / 2.2)); }

  voice(out: number): number {
    const part = (this.clock / TICK) % 1, now = this.isCalm ? this.sung : this.sung * this.roll(this.clock);
    const sung = (ago: number) => {
      ago = Math.max(ago, 0);
      if (ago < part) return now + (this.voices[0]! - now) * ago / part;
      const place = Math.min(ago - part, this.voices.length - 1), index = Math.min(Math.floor(place), this.voices.length - 2);
      return this.voices[index]! + (this.voices[index + 1]! - this.voices[index]!) * (place - index);
    };
    const ago = out * TRAVEL / TICK;
    return (sung(ago - 1.5) + 2 * sung(ago) + sung(ago + 1.5)) / 4;
  }
}

export const SAMPLES = 96;
const DRAPE_WIDTH = 110, DRAPE_POWER = 1.7, TITLE_LIGHT = 0.105;
const distance = (index: number, half: number) => half * (index / (SAMPLES - 1)) ** 1.5;
const soft = (x: number) => 16 * Math.log(1 + Math.exp(x / 16));
const MOVING = { body: 0.42, line: 0, reach: 0.2, highs: 0.3, deep: 5.5 }, STILL = { body: 1.05, line: 0.75, reach: 0.55, highs: 1.1, deep: 12 };

function restOf(flow: Flow) {
  if (flow.isCalm) return STILL;
  const part = Math.min(Math.max(flow.lull, 0), 1), smooth = part * part * (3 - 2 * part), mix = (key: keyof typeof STILL) => MOVING[key] + (STILL[key] - MOVING[key]) * smooth;
  return { body: mix('body'), line: mix('line'), reach: mix('reach'), highs: mix('highs'), deep: mix('deep') };
}

function run(swell: Swell, half: number, middle: number) {
  const [start, narrow, wider, most] = swell.drum === 'kick' ? [0, 80, 0.17, 1] : swell.drum === 'snare' ? [middle / 2, 42, 0.1, 0.6] : [middle / 2 + 0.12 * half, 60, 0.1, 0.6];
  const way = 1 - Math.max(1 - swell.age / LIFE[swell.drum], 0) ** 1.6, crest = start! + (half - start!) * way, width = narrow! + wider! * crest;
  const behind = width * (1.3 + 0.8 * Math.exp(-((crest / 250) ** 2))), strength = most! * swell.strength * (1 - way ** 5) * (0.5 + 0.5 * Math.min(swell.age / 0.05, 1));
  return { isHat: swell.drum === 'hat', hit: swell.strength, strength, shape: (x: number) => Math.exp(-(((x - crest) / (x > crest ? width : behind)) ** 2)) };
}

function toneAt(tones: number[], out: number) {
  const place = Math.min(out / 0.8, 1) * (TONES - 1), index = Math.min(Math.floor(place), TONES - 2), part = place - index, smooth = part * part * (3 - 2 * part);
  return tones[index]! + (tones[index + 1]! - tones[index]!) * smooth;
}

/** About how much light one column holds, for the colours' places. */
function lightOf(halo: number, depth: number, rim: number, x: number, half: number, notch: number) {
  const solid = (light: number) => Math.log(1 + 1.6 * light), beside = Math.max(x - half, 0), drape = Math.exp(-((beside / DRAPE_WIDTH) ** DRAPE_POWER));
  const inside = x - half + 8, along = 0.5 * (inside - Math.sqrt(inside * inside + 700)), full = notch > 0 && beside === 0 ? Math.min(Math.exp(5.8 - 1.1 * Math.sqrt(Math.max(along + 52, 0))), 1) : 0;
  const strength = 8 * rim + 2 * halo, core = 1.5 * strength / Math.sqrt(1 + 0.4 * strength), most = 0.8 * TITLE_LIGHT / 0.35;
  const spared = 1.31 * depth * most * Math.asinh(halo / most) + (beside > 0 ? notch * drape * halo / Math.hypot(1, halo / most) : 0) + (notch > 0 ? 0.8 : 2.8) * solid(core * (0.25 + 0.4 * drape));
  return full * ((2.4 + 4 * depth / (depth + 15)) * solid(core) + 1.31 * depth * solid(2.4 * halo)) + (1 - full) * spared;
}

/** The light from the middle of the edge out to a corner, into `to`: halo, depth, rim and seen for each place. */
export function profile(flow: Flow, half: number, middle: number, notch: number, intensity: number, to: Float32Array): void {
  const gain = (0.16 + 0.84 * intensity ** 1.4) * flow.presence, spread = 0.62 + 0.38 * intensity, rest = restOf(flow), hang = spread * (notch > 0 ? 1 : 1.35);
  const { level, lows, highs } = flow, body = 0.05 + rest.body * level ** 1.15, line = 0.34 + rest.line * level, loud = 0.15 + 0.85 * level;
  const mean = flow.tones.reduce((a, b) => a + b) / TONES, runs = flow.swells.map(swell => run(swell, half, middle));
  let total = 0;
  for (let i = 0; i < SAMPLES; i++) {
    const x = distance(i, half), out = soft(x - middle / 2) / soft(half - middle / 2), end = Math.max(1 - out ** 3, 0) ** 2.4;
    const voice = flow.voice(out), stretch = Math.min(0.12 + rest.reach * level * level + 0.38 * voice, 1) * spread, fall = 7.5 * (1 - stretch) ** 1.6 + 0.4;
    const wave = 1 + 0.55 * (toneAt(flow.tones, out) - mean);
    let unlit = 1, glint = 0, carried = 0;
    for (const one of runs) {
      const shape = one.shape(x);
      if (one.isHat) glint += one.strength * shape; else { unlit *= 1 - one.strength * shape; carried = Math.max(carried, one.hit * shape); }
    }
    const swell = (1 - unlit) * loud;
    const shimmer = flow.isCalm ? 1 : 1 + 0.4 * Math.sin(TAU * (2.3 * out - 0.7 * flow.clock)) + 0.25 * Math.sin(TAU * (3.7 * out - 1.3 * flow.clock));
    const calm = body * Math.exp(-fall * out) * wave, slope = 0.26 + 0.74 * Math.max(1 - out, 0) ** 2.2;
    const edge = Math.exp(-0.8 * fall * out) * (line + highs * (0.25 + rest.highs * Math.min(1, 2.2 * out)) * shimmer), far = end ** 0.6;
    const halo = gain * (end * calm + far * 2 * swell), rim = gain * (end * edge + far * (1.5 * swell + 0.6 * glint * loud));
    const depth = hang * (slope * (5 + rest.deep * (level + lows) / 2) * (0.85 + 0.15 * wave) + Math.hypot(flow.isCalm ? 0 : 28 * voice * (1 - 0.7 * out), 18 * swell * (1 - 0.6 * out)));
    let usualHalo = halo, usualRim = rim;
    if (!flow.isCalm) { const passing = far * loud * 0.22 * Math.exp(-1.2 * out); usualHalo = gain * (end * calm + 2 * passing); usualRim = gain * (end * edge + 1.5 * passing); }
    total += (x - (i ? distance(i - 1, half) : 0)) * lightOf(usualHalo, depth, usualRim, x, middle / 2, notch);
    to[4 * i] = halo; to[4 * i + 1] = depth; to[4 * i + 2] = rim; to[4 * i + 3] = total * (1 - 0.4 * carried * (1 - out) * (1 - out));
  }
  if (total > 0) for (let i = 0; i < SAMPLES; i++) to[4 * i + 3]! /= total;
}
