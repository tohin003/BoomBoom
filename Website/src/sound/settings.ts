/** The apps' sound settings, as the browser version's src/contract.ts names them: the replica in the frame speaks this too. */
export interface SoundSettings {
  isEnabled: boolean; /** Ten bands, -12...12 dB. */ gains: number[]; /** -12...12 dB each. */ preamp: number; bass: number; treble: number;
  /** The amplifier: 0...12 dB ahead of the limiter. */ boost: number;
  isLimiterEnabled: boolean; isAutoHeadroomEnabled: boolean; isLoudnessNormalizationEnabled: boolean; isFullSoundEnabled: boolean;
  /** -1...1 */ balance: number; /** 0...2, 1 as recorded. */ width: number; /** 0...1 each. */ deepBass: number; air: number; crossfeed: number; isSpatialEnabled: boolean;
}

/** Speaker separation: 0 or 1, and how far each speaker stands to the side, in degrees. Beside the settings, as in the apps: it belongs to the device. */
export type Separation = readonly [amount: number, degrees: number];
export const APART = { off: [0, 14], laptop: [1, 14], phone: [1, 11] } as const satisfies Record<string, Separation>;

export const BANDS = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000] as const;
export const MOST = 12;
export const untouched = (): SoundSettings => ({
  isEnabled: false, gains: BANDS.map(() => 0), preamp: 0, bass: 0, treble: 0, boost: 0, isLimiterEnabled: true, isAutoHeadroomEnabled: false,
  isLoudnessNormalizationEnabled: false, isFullSoundEnabled: false, balance: 0, width: 1, deepBass: 0, air: 0, crossfeed: 0, isSpatialEnabled: false,
});
const RANGES = { preamp: [-12, 12], bass: [-12, 12], treble: [-12, 12], boost: [0, 12], balance: [-1, 1], width: [0, 2], deepBass: [0, 1], air: [0, 1], crossfeed: [0, 1] } as const;
const SWITCHES = ['isEnabled', 'isLimiterEnabled', 'isAutoHeadroomEnabled', 'isLoudnessNormalizationEnabled', 'isFullSoundEnabled', 'isSpatialEnabled'] as const;

/** Whether the curve and its company would change anything if the master switch were on. */
const hasEffect = (s: SoundSettings) => s.isSpatialEnabled || s.width !== 1 || [...s.gains, s.preamp, s.bass, s.treble, s.boost, s.balance, s.deepBass, s.air, s.crossfeed].some(value => value !== 0);
/** Nothing touches the song: the listener hears it bit for bit. */
export const isUntouched = (s: SoundSettings) => !s.isFullSoundEnabled && !(s.isEnabled && hasEffect(s));

const clamp = (value: number, [low, high]: readonly [number, number]) => Math.min(Math.max(value, low), high);
const isNumber = (value: unknown): value is number => typeof value === 'number' && Number.isFinite(value);
/** `base` with what is usable of `changes`, brought into range. What is missing or no number stays as it was. */
export function withChanges(base: SoundSettings, changes: unknown): SoundSettings {
  const next = { ...base }, from = (changes && typeof changes === 'object' ? changes : {}) as Record<string, unknown>;
  if (Array.isArray(from.gains) && from.gains.length === BANDS.length && from.gains.every(isNumber)) next.gains = from.gains.map(gain => clamp(gain, [-MOST, MOST]));
  for (const key of Object.keys(RANGES) as (keyof typeof RANGES)[]) { const value = from[key]; if (isNumber(value)) next[key] = clamp(value, RANGES[key]); }
  for (const key of SWITCHES) { const value = from[key]; if (typeof value === 'boolean') next[key] = value; }
  return next;
}

/** The processor's 24 numbers: enabled, limiter, ten bands, preamp, headroom, bass, treble, boost, balance, width, deep
 *  bass, air, crossfeed, spatial, full sound (`sound` in the browser version's native/glue.c). */
export const vector = (s: SoundSettings, headroom = 0): number[] =>
  [+(s.isEnabled && hasEffect(s)), +s.isLimiterEnabled, ...s.gains, s.preamp, headroom, s.bass, s.treble, s.boost, s.balance, s.width, s.deepBass, s.air, s.crossfeed, +s.isSpatialEnabled, +s.isFullSoundEnabled];

/** The apps' own presets (`EqualizerStore`), the seven that show the most on this song. */
export const PRESETS: [string, number[]][] = [
  ['Flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
  ['Bass boost', [6, 5, 4, 2.5, 1, 0, 0, 0, 0, 0]],
  ['Hip-hop', [5, 4, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]],
  ['Electronic', [4, 3.5, 1, 0, -2, 2, 1, 1.5, 4, 4.5]],
  ['Vocal boost', [-2, -3, -3, 1, 3.5, 3.5, 3, 1.5, 0, -1.5]],
  ['Late night', [-2, -1, 0, 1.5, 3, 3, 2, 1, 0, -1]],
  ['Small speakers', [5.5, 4.5, 3.5, 2.5, 1.5, 0.5, -0.5, -1.5, -2.5, -3.5]],
];
