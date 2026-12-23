import { LENGTH, type Player } from './player.ts';
import type { SoundSettings } from './settings.ts';

/** dB of full scale, floor -60; `reduction` is what the limiter holds back. */
export interface SoundLevels { peakLeft: number; peakRight: number; rmsLeft: number; rmsRight: number; reduction: number }
/** What the app in the frame (public/replica) finds as `parent.boomDemo`: this page makes the sound, both show it. */
export interface BoomDemo {
  play(): void; pause(): void; isPlaying(): boolean; /** Seconds. */ position(): number; duration: number; seek(seconds: number): void;
  /** 0...1 */ setVolume(volume: number): void; volume(): number; apply(settings: Partial<SoundSettings>): void; settings(): SoundSettings;
  levels(): SoundLevels; /** 48 values from 20 Hz to 20 kHz, -90...0. */ spectrum(): Float32Array; onChange(listener: () => void): () => void;
}

const FLOOR = -60, decibels = (factor: number) => Math.max(FLOOR, 20 * Math.log10(Math.max(factor, 1e-9)));

/** `letGo` forgets a frame's listeners when the frame goes. */
export function demo(player: Player, now = () => performance.now()): { demo: BoomDemo; letGo(): void } {
  const guests = new Set<() => void>();
  // Meters go up at once and come back down steadily, as in the apps.
  const levels: SoundLevels = { peakLeft: FLOOR, peakRight: FLOOR, rmsLeft: FLOOR, rmsRight: FLOOR, reduction: 0 }, bars = new Float32Array(48).fill(-90);
  let levelsAt = 0, barsAt = 0;
  const heard = () => player.state === 'playing' ? player.now() : null;
  return { letGo: () => { for (const leave of [...guests]) leave(); }, demo: {
    play: () => player.play(), pause: () => player.pause(), isPlaying: () => player.state === 'playing' || player.state === 'warming',
    position: () => player.place * LENGTH, duration: LENGTH, seek: seconds => player.seek(seconds / LENGTH), setVolume: volume => player.setVolume(volume), volume: () => player.loudness,
    apply: settings => player.set(settings), settings: () => ({ ...player.sound, gains: [...player.sound.gains] }),
    levels: () => {
      const time = now(), past = Math.min((time - levelsAt) / 1000, 0.25), raw = heard()?.levels; levelsAt = time;
      (['peakLeft', 'peakRight', 'rmsLeft', 'rmsRight'] as const).forEach((key, i) => { levels[key] = Math.max(raw ? decibels(raw[i]!) : FLOOR, levels[key] - 26 * past, FLOOR); });
      levels.reduction = Math.max(raw?.[4] ?? 0, levels.reduction - 12 * past, 0);
      return { ...levels };
    },
    spectrum: () => {
      const time = now(), fall = 45 * Math.min((time - barsAt) / 1000, 0.25), raw = heard()?.spectrum; barsAt = time;
      for (let i = 0; i < 48; i++) bars[i] = Math.max(raw?.[i] ?? -90, bars[i]! - fall, -90);
      return bars.slice();
    },
    onChange: listener => { const stop = player.onChange(listener), leave = () => { stop(); guests.delete(leave); }; guests.add(leave); return leave; },
  } };
}
