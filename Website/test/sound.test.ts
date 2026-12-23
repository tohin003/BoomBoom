import { readFileSync } from 'node:fs';
import { beforeAll, expect, test } from 'vitest';
import { type Loop, renderLoop } from '../src/sound/loop.ts';
import { Processor } from '../src/sound/processor.ts';
import { APART, BANDS, type Separation, untouched } from '../src/sound/settings.ts';

const code = readFileSync(new URL('../src/sound/sound.wasm', import.meta.url)), SOME = 480000;
let song: Loop;
beforeAll(() => { song = renderLoop(48000); }, 30000);
const peak = (samples: Float32Array) => samples.reduce((most, x) => Math.max(most, Math.abs(x)), 0);

test('the loop is 30 seconds of numbers under full scale, and not silence', () => {
  for (const side of [song.left, song.right]) {
    expect(side.length).toBe(30 * 48000);
    expect(side.every(Number.isFinite)).toBe(true);
    expect(peak(side)).toBeLessThan(0.8);
    expect(peak(side)).toBeGreaterThan(0.4);
  }
});

test('the end runs into the start without a click', () => {
  const step = (i: number) => Math.abs(song.left[(i + 1) % song.left.length]! - song.left[i]!);
  let usual = 0; for (let i = 0; i < 48000; i++) usual = Math.max(usual, step(i));
  expect(step(song.left.length - 1)).toBeLessThanOrEqual(usual);
});

test('with everything off the processor changes no bit, 21 ms later', () => {
  const left = song.left.slice(0, SOME), right = song.right.slice(0, SOME), delay = new Processor(code).run(untouched(), left, right);
  expect(delay / 48).toBe(21);
  expect(left.subarray(delay).every((x, i) => x === song.left[i])).toBe(true);
  expect(right.subarray(delay).every((x, i) => x === song.right[i])).toBe(true);
});

test('speaker separation reaches the engine: a sound only on the left sends its answer from the right, and off again it is bit for bit', () => {
  const processor = new Processor(code), power = (x: Float32Array) => x.reduce((sum, v) => sum + v * v, 0);
  const once = (separation: Separation) => { const left = song.left.slice(0, SOME), right = new Float32Array(SOME), delay = processor.run(untouched(), left, right, separation); return { left, right, delay }; };
  const off = once(APART.off); expect(power(off.right)).toBe(0); expect(off.left.subarray(off.delay).every((x, i) => x === song.left[i])).toBe(true);
  for (const on of [APART.laptop, APART.phone]) { const { left, right } = once(on); expect(power(right)).toBeGreaterThan(0.02 * power(left)); }
  const again = once(APART.off); // It glides back first.
  expect(again.right.subarray(48000).every(x => x === 0)).toBe(true); expect(again.left.subarray(48000 + again.delay).every((x, i) => x === song.left[48000 + i])).toBe(true);
});

test('the loop has enough left and right to hear them come apart', () => {
  // How far the two sides are from each other in each tenth of a second, over 400 Hz, where ears tell left from right.
  const high = (x: Float32Array) => { let low = 0; return x.map(v => v - (low += 0.051 * (v - low))); }, left = high(song.left), right = high(song.right), power = (x: Float32Array) => x.reduce((sum, v) => sum + v * v, 1e-9);
  let apart = 0; const parts = left.length / 4800;
  for (let i = 0; i < left.length; i += 4800) apart += Math.abs(10 * Math.log10(power(left.subarray(i, i + 4800)) / power(right.subarray(i, i + 4800)))) / parts;
  expect(apart).toBeGreaterThan(1.5);
});

test('with everything on it stays under the ceiling and is louder', () => {
  const left = song.left.slice(0, SOME), right = song.right.slice(0, SOME);
  new Processor(code).run({ ...untouched(), isEnabled: true, gains: BANDS.map(() => 12), boost: 12, isFullSoundEnabled: true }, left, right);
  expect(peak(left)).toBeLessThanOrEqual(0.96606);
  const power = (x: Float32Array) => x.reduce((sum, v) => sum + v * v, 0);
  expect(power(left)).toBeGreaterThan(2 * power(song.left.subarray(0, SOME)));
});

test('the curve passes through every slider', () => {
  const gains = [6, 5, 4, 2.5, 1, 0, -2, -4, 3, 6];
  const curve = new Processor(code).response({ ...untouched(), gains }, [...BANDS]);
  gains.forEach((gain, band) => expect(Math.abs(curve[band]! - gain)).toBeLessThan(0.1));
});
