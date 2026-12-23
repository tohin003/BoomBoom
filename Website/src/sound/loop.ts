// BoomBoom's own song: 16 bars of two-step in F minor, drums, bass, chords and a hook, made of arithmetic.
// No sample and nobody else's melody. Every note wraps round the end, so the loop has no seam.

export const BPM = 128, BARS = 16, STEPS = 16;
export interface Loop { left: Float32Array; right: Float32Array; rate: number }

type Chord = { bass: number; notes: number[] };
const CHORDS: Chord[] = [
  { bass: 29, notes: [56, 60, 63, 67] },
  { bass: 37, notes: [56, 60, 63, 65] },
  { bass: 34, notes: [56, 60, 61, 65] },
  { bass: 36, notes: [52, 58, 63, 67] },
];
/** Step, half tones over the chord's root, length in steps, strength. */
const BASS: [number, number, number, number][][] = [
  [[0, 0, 2.6, 1], [3, 0, 1.4, 0.8], [6, 12, 1.2, 0.8], [10, 0, 2.2, 1], [13, 7, 1.2, 0.7], [14.5, 12, 1, 0.65]],
  [[0, 0, 2.6, 1], [5, 0, 1, 0.7], [6, 12, 1.4, 0.8], [9, 10, 0.8, 0.6], [10, 0, 2.6, 1], [14, 7, 1.4, 0.8]],
];
const STABS = [[3, 6, 11, 14], [2, 6, 9, 14]];
/** Four bars of hook: step, note. */
const HOOK: [number, number][] = [
  [0, 72], [3, 72], [6, 75], [10, 72], [12, 70], [14, 68],
  [16, 72], [19, 70], [22, 68], [27, 63], [30, 65],
  [32, 72], [35, 72], [38, 75], [42, 77], [44, 75], [46, 72],
  [48, 70], [51, 67], [54, 70], [58, 64], [62, 67],
];
/** "Boom": step in four bars, note, length in steps. */
export const BOOMS: [number, number, number][] = [[0, 53, 5], [24, 56, 2.2], [27, 53, 4], [32, 53, 5], [56, 55, 2.2], [59, 52, 4]];
const BOOM_BARS = [0, 8, 12], HOOK_BARS = [4, 8, 12];

const hertz = (note: number) => 440 * 2 ** ((note - 69) / 12);
const TAU = 2 * Math.PI;

export function renderLoop(rate: number): Loop {
  const step = Math.round(rate * 60 / BPM / 4), length = step * STEPS * BARS;
  const bus = () => new Float32Array(length);
  const drums = bus(), apart = bus(), bass = bus(), chordLeft = bus(), chordRight = bus(), lead = bus(), leadApart = bus(), voice = bus(), echo = bus();
  let seed = 7;
  const noise = () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 2147483648 - 1; };
  /** Every other sixteenth comes a little late: that is the shuffle. */
  const at = (bar: number, s: number) => { const whole = Math.floor(s); return Math.round((bar * STEPS + s + (whole % 2 ? 0.2 : 0)) * step); };
  /** Each different note is worked out once, by its name, and laid down wherever it comes again. */
  const made = new Map<string, Float32Array>();
  const play = (name: string, to: Float32Array, start: number, seconds: number, hard: number, sound: (t: number) => number) => {
    let note = made.get(name);
    if (!note) { note = new Float32Array(Math.round(seconds * rate)); for (let i = 0; i < note.length; i++) note[i] = sound(i / rate); made.set(name, note); }
    for (let i = 0, j = start % length; i < note.length; i++) { to[j]! += hard * note[i]!; if (++j === length) j = 0; }
  };

  /** The small drums stand to one side, 1 left and -1 right, as strong together as in the middle: `apart` is what left has more than right. */
  const small = (side: number, name: string, start: number, seconds: number, hard: number, sound: (t: number) => number) => {
    play(name, drums, start, seconds, side ? 0.85 * hard : hard, sound); if (side) play(name, apart, start, seconds, 0.53 * side * hard, sound);
  };

  const kick = (start: number, hard: number) => {
    let phase = 0;
    play('kick', drums, start, 0.42, hard, t => {
      phase += TAU * (46 + 105 * Math.exp(-t * 34) + 420 * Math.exp(-t * 260)) / rate;
      return 0.86 * Math.tanh(1.7 * Math.sin(phase)) * Math.exp(-t * 7.2) * Math.min(1, (0.42 - t) * 40);
    });
  };
  const snare = (start: number, hard: number) => {
    let low = 0, band = 0; const cut = 2 * Math.sin(Math.PI * 1900 / rate);
    play('snare', drums, start, 0.26, hard, t => {
      const claps = Math.exp(-t * 170) + (t > 0.011 ? Math.exp(-(t - 0.011) * 170) : 0) + (t > 0.023 ? Math.exp(-(t - 0.023) * 21) : 0);
      low += cut * band; const high = noise() - low - 0.75 * band; band += cut * high;
      return (0.44 * band * claps + 0.2 * high * claps + 0.42 * Math.sin(TAU * (178 * t - 1.1 * Math.exp(-t * 60))) * Math.exp(-t * 30));
    });
  };
  const hat = (start: number, hard: number, decay: number, side = 0) => {
    let a = 0, b = 0;
    small(side, `hat ${decay}`, start, Math.min(6 / decay, 0.3), hard, t => {
      const n = noise(), once = n - a, twice = once - b; a = n; b = once;
      return 0.15 * twice * Math.exp(-t * decay) * Math.min(1, t * 3000);
    });
  };
  const tok = (start: number, pitch: number, hard: number) =>
    small(pitch === 640 ? 1 : -1, `tok ${pitch}`, start, 0.12, hard, t => Math.sin(TAU * (pitch * t - 0.6 * Math.exp(-t * 90))) * Math.exp(-t * 42));

  const boomNote = (start: number, note: number, seconds: number) => {
    const formants = [[0, 0], [0, 0], [0, 0]], levels = [1, 0.55, 0.16];
    let phase = 0;
    play(`boom ${note} ${seconds}`, voice, start, seconds + 0.09, 1, t => {
      const f = hertz(note) * (1 - 0.05 * Math.exp(-t * 26)) * (1 + 0.006 * Math.sin(TAU * 5.3 * t) * Math.min(1, t * 3));
      phase = (phase + f / rate) % 1;
      // From the closed lips of the b through the oo to the hum of the m.
      const open = Math.min(1, t / 0.035), hum = Math.min(1, Math.max(0, (t - seconds * 0.62) / 0.07));
      const throat = (phase < 0.42 ? Math.sin(Math.PI * phase / 0.42) ** 2 : 0) - 0.2 + (phase < 0.5 ? 0.1 : -0.1);
      const places = [230 + 130 * open - 90 * hum, 620 + 260 * open * Math.exp(-t * 7) + 60 * open - 60 * hum, 2250];
      let sum = 0;
      for (let k = 0; k < 3; k++) {
        const s = formants[k]!, cut = 2 * Math.sin(Math.PI * places[k]! / rate);
        s[0]! += cut * s[1]!; s[1]! += cut * (throat - s[0]! - [0.16, 0.13, 0.1][k]! * s[1]!);
        sum += levels[k]! * s[1]! * (k ? 1 - 0.85 * hum : 1);
      }
      return 0.25 * sum * open * (1 - 0.45 * hum) * Math.min(1, (seconds + 0.09 - t) / 0.09);
    });
  };

  for (let bar = 0; bar < BARS; bar++) {
    const chord = CHORDS[bar % 4]!, isLast = bar === BARS - 1;
    for (const s of isLast ? [0, 3] : bar % 4 === 3 ? [0, 7, 10, 13] : bar % 2 ? [0, 7, 10] : [0, 10]) kick(at(bar, s), s === 0 ? 1 : 0.88);
    for (const [s, hard] of [[4, 1], [12, 1], ...(bar % 2 ? [[7, 0.16], [15, 0.24]] : [[9, 0.14]]), ...(isLast ? [[10, 0.5], [13, 0.6], [14, 0.75], [15, 0.9]] : [])]) snare(at(bar, s!), hard!);
    for (let s = 0; s < STEPS; s++) {
      if (s % 4 === 2) hat(at(bar, s), 1, bar >= 8 && s === 14 ? 14 : 42);
      else if (bar >= 2) hat(at(bar, s), [0.42, 0.3, 0, 0.36][s % 4]!, 85, [0, 1, 0, -1][s % 4]);
    }
    for (const [s, pitch, hard] of [[3, 640, 0.1], [8, 480, 0.09], [11, 640, 0.12], [15, 760, 0.07]]) if (bar >= 4) tok(at(bar, s!), pitch!, hard!);

    for (const [s, up, steps, hard] of BASS[bar % 2]!) {
      if (isLast && s > 9) continue;
      const f = hertz(chord.bass + up), seconds = steps * step / rate;
      play(`bass ${f} ${steps}`, bass, at(bar, s), seconds + 0.03, hard, t => {
        const p = TAU * f * t, bite = 1.5 * Math.exp(-t * 11) + 0.35;
        return 0.32 * (Math.sin(p + bite * Math.sin(2 * p)) + 0.28 * Math.exp(-t * 6) * Math.sin(3 * p) + (f < 50 ? 0.35 * Math.sin(2 * p) : 0))
          * Math.min(1, t * 400) * Math.min(1, (seconds + 0.03 - t) / 0.03);
      });
    }

    const stabs = STABS[bar % 2]!;
    for (const [index, s] of stabs.entries()) for (const [side, to] of [chordLeft, chordRight].entries()) {
      const phases = chord.notes.flatMap((_, i) => [(i * 0.37 + side * 0.21) % 1, (i * 0.61 + side * 0.43) % 1]);
      const steps = chord.notes.flatMap((note, i) => [hertz(note) * (1 + (side ? 1 : -1) * 0.0031 * (i % 2 ? 1 : 0.7)), hertz(note) * (1.0016 + side * 0.002)].map(f => f / rate));
      let low = 0, band = 0; const length = 0.34, /** The chords answer each other, left and right. */ hard = (index % 2 ? 0.85 : 1) * (index % 2 === side ? 1.36 : 0.38);
      play(`stab ${bar % 4} ${side}`, to, at(bar, s), length, hard, t => {
        let saw = 0;
        for (let i = 0; i < phases.length; i++) {
          const d = steps[i]!; let p = phases[i]! + d; if (p >= 1) p -= 1; phases[i] = p;
          saw += 2 * p - 1;
          // Rounds the saw's corner, which would sound back as false notes.
          if (p < d) { const x = p / d; saw -= x + x - x * x - 1; } else if (p > 1 - d) { const x = (p - 1) / d; saw -= x * x + x + x + 1; }
        }
        const cut = 2 * Math.sin(Math.PI * (520 + 4200 * Math.exp(-t * 13)) / rate);
        low += cut * band; band += cut * (saw - low - 0.62 * band);
        return 0.115 * low * Math.min(1, t * 500) * Math.exp(-t * 5.5) * Math.min(1, (length - t) * 25);
      });
    }
  }

  for (const from of HOOK_BARS) for (const [index, [s, note]] of HOOK.entries()) {
    const f = hertz(note), start = at(from, s);
    // One note from the left, the next from the right.
    for (const [to, hard] of [[lead, 0.85], [leadApart, index % 2 ? -0.53 : 0.53]] as const) play(`lead ${note}`, to, start, 0.5, hard, t => 0.27 * (Math.sin(TAU * f * t + 1.9 * Math.exp(-t * 17) * Math.sin(TAU * 3 * f * t)) + 0.3 * Math.sin(TAU * f * 0.5 * t)) * Math.exp(-t * 8.5) * Math.min(1, t * 900) * Math.min(1, (0.5 - t) * 20));
  }
  for (const from of BOOM_BARS) for (const [s, note, steps] of BOOMS) boomNote(at(from, s), note, steps * step / rate);

  // The kick makes room for itself.
  const room = new Float32Array(length).fill(1);
  for (let bar = 0; bar < BARS; bar++) for (const s of bar === BARS - 1 ? [0, 3] : bar % 4 === 3 ? [0, 7, 10, 13] : bar % 2 ? [0, 7, 10] : [0, 10]) {
    const start = at(bar, s);
    for (let i = 0; i < rate * 0.24; i++) { const j = (start + i) % length; room[j] = Math.min(room[j]!, 1 - 0.6 * Math.exp(-i / rate / 0.075) * Math.min(1, i / 90)); }
  }

  // Echoes three sixteenths apart, side to side, and a small room; both go round the loop's end like the notes.
  for (let i = 0; i < length; i++) echo[i] = 0.5 * (chordLeft[i]! + chordRight[i]!) + 1.35 * lead[i]! + 0.5 * voice[i]!;
  const left = bus(), right = bus();
  for (let k = 1; k <= 4; k++) {
    const away = 3 * step * k, level = 0.34 * 0.52 ** (k - 1), to = k % 2 ? right : left, other = k % 2 ? left : right;
    let soft = 0; const dull = 0.55 / k ** 0.6;
    for (let i = 0, j = away; i < length; i++) { soft += dull * (echo[i]! - soft); to[j]! += level * soft; other[j]! += 0.25 * level * soft; if (++j === length) j = 0; }
  }
  for (const [side, to] of [left, right].entries()) {
    const line = (n: number) => new Float32Array(Math.round((n + side * 23) * rate / 44100));
    const combs = [1557, 1617, 1491, 1422].map(line), dull = [0, 0, 0, 0], combAt = [0, 0, 0, 0], spreads = [225, 556].map(line), spreadAt = [0, 0];
    // The song's last two seconds first, only to fill the room.
    for (let from = -2 * rate; from < length; from++) {
      const i = from >= 0 ? from : length + from, dry = echo[i]! + 0.05 * drums[i]!;
      let wet = 0;
      for (let k = 0; k < 4; k++) {
        const c = combs[k]!, j = combAt[k]!, was = c[j]!, soft = dull[k]! + 0.6 * (was - dull[k]!);
        dull[k] = soft; c[j] = dry + 0.74 * soft; wet += was; combAt[k] = j + 1 === c.length ? 0 : j + 1;
      }
      for (let k = 0; k < 2; k++) { const c = spreads[k]!, j = spreadAt[k]!, was = c[j]!; c[j] = wet + 0.5 * was; wet = was - 0.5 * wet; spreadAt[k] = j + 1 === c.length ? 0 : j + 1; }
      if (from >= 0) to[i]! += 0.055 * wet;
    }
  }

  for (let i = 0; i < length; i++) {
    const give = room[i]!, aside = apart[i]! + 0.85 * leadApart[i]! * (0.4 + 0.6 * give), middle = drums[i]! + bass[i]! * (0.25 + 0.75 * give) + (0.85 * lead[i]! + voice[i]!) * (0.4 + 0.6 * give);
    left[i] = 0.7 * Math.tanh(0.95 * (middle + aside + (left[i]! + chordLeft[i]!) * give));
    right[i] = 0.7 * Math.tanh(0.95 * (middle + (right[i]! + chordRight[i]!) * give - aside));
  }
  return { left, right, rate };
}
