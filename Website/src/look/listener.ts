import type { Moment } from '../sound/player.ts';
import { approach, type Heard, nothing } from './flow.ts';

const decibels = (power: number) => 10 * Math.log10(power + 1e-12);
/** The hits' time to fall, as in the app (`Drum.decay`). */
const FALL = { kick: 0.16, snare: 0.12, hat: 0.06 };

/** Turns the measured moments into what the page moves by: the hits, the voice, the level, 24 tones and 8 wide bands. */
export class Listener {
  heard: Heard = nothing();
  /** One for each letter, low to high, 0...1. */ bands: number[] = Array(8).fill(0);
  private last = -1; private slow = [-60, -60, -60]; private before = [-60, -60, -60]; private quiet = { kick: 1, snare: 1, hat: 1 };
  private tones: number[] = Array(24).fill(0); private peaks: number[] = Array(24).fill(-30); private bandPeaks: number[] = Array(8).fill(-18); private wide: number[] = Array(8).fill(0);
  private level = 0; private voice = 0; private tilt = 0;

  step(moment: Moment | null, isPlaying: boolean, elapsed: number): void {
    const { heard } = this;
    for (const drum of ['kick', 'snare', 'hat'] as const) { heard[drum] *= Math.exp(-elapsed / FALL[drum]); this.quiet[drum] += elapsed; }
    if (moment && isPlaying && moment.time !== this.last) { this.last = moment.time; this.take(moment); }
    if (!isPlaying) { this.tones.fill(0); this.wide.fill(0); this.level = this.voice = this.tilt = 0; }
    heard.presence = approach(heard.presence, isPlaying ? 1 : 0, 0.3, 0.15, elapsed);
    heard.level = approach(heard.level, this.level, 0.03, 0.08, elapsed);
    heard.voice = approach(heard.voice, this.voice, 0.015, 0.03, elapsed);
    heard.tilt = approach(heard.tilt, this.tilt, 0.1, 0.1, elapsed);
    heard.tones = heard.tones.map((x, i) => approach(x, this.tones[i]!, 0.005, 0.06, elapsed));
    this.bands = this.bands.map((x, i) => approach(x, this.wide[i]!, 0.018, 0.13, elapsed));
  }

  private take({ spectrum, levels, powers }: Moment) {
    const now = powers.map(decibels), [low, mid, high] = now as [number, number, number];
    const jump = now.map((x, i) => x - Math.max(this.slow[i]!, this.before[i]! - 3));
    this.hit('kick', low > -34 && jump[0]! > 7 ? jump[0]! / 14 : 0, 0.15);
    this.hit('snare', high > -46 && mid > -40 && jump[2]! > 12 ? jump[2]! / 22 : 0, 0.2);
    this.hit('hat', high > -62 && jump[2]! > 6 ? jump[2]! / 20 : 0, 0.07);
    this.before = now; this.slow = this.slow.map((x, i) => x + (now[i]! - x) * 0.12);

    const [, , left, right] = levels as unknown as [number, number, number, number], power = (left * left + right * right) / 2;
    this.level = Math.min(1, (power / 0.06) ** 0.435);
    this.voice = Math.min(Math.max((mid - decibels(power) + 20) / 16, 0), 1) * Math.min(1, this.level * 1.6);
    this.tilt = Math.min(Math.max((decibels(right * right) - decibels(left * left)) / 8, -1), 1);
    // Each against the loudest it has been lately, so that the treble moves as much as the bass.
    const against = (loud: number, peaks: number[], i: number, reach: number) => { peaks[i] = Math.max(peaks[i]! - 0.03, loud); return Math.min(Math.max(1 + (loud - Math.max(peaks[i]!, -66)) / reach, 0), 1); };
    for (let i = 0; i < 24; i++) this.tones[i] = against(Math.max(spectrum[2 * i]!, spectrum[2 * i + 1]!), this.peaks, i, 20);
    for (let i = 0; i < 8; i++) this.wide[i] = against(Math.max(...spectrum.subarray(4 + i * 5, 9 + i * 5)), this.bandPeaks, i, [26, 26, 28, 30, 32, 32, 32, 30][i]!) ** 1.25;
  }

  private hit(drum: 'kick' | 'snare' | 'hat', strength: number, wait: number) {
    if (strength > 0 && this.quiet[drum] > wait) { this.quiet[drum] = 0; this.heard[drum] = Math.max(this.heard[drum], Math.min(strength, 1)); }
  }
}
