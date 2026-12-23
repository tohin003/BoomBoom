import { expect, test } from 'vitest';
import { asksToClose } from '../src/look/stage.ts';
import { demo } from '../src/sound/demo.ts';
import { Player } from '../src/sound/player.ts';
import { isUntouched, untouched, vector, withChanges } from '../src/sound/settings.ts';

const HOME = 'https://getboomboom.vercel.app', frame = {} as Window;

test('only the frame itself, from this site, may close the full screen', () => {
  const event = { origin: HOME, source: frame, data: { boom: 'close' } };
  expect(asksToClose(event, HOME, frame)).toBe(true);
  for (const other of [{ origin: 'https://example.com' }, { source: {} as Window }, { data: 'close' }, { data: null }, { data: { boom: 'open' } }]) expect(asksToClose({ ...event, ...other }, HOME, frame)).toBe(false);
  expect(asksToClose({ ...event, source: null }, HOME, null)).toBe(false);
});

test('what the frame sends is brought into range, and nonsense changes nothing', () => {
  const now = withChanges(untouched(), { boost: 99, balance: -3, gains: Array(10).fill(40), isEnabled: true });
  expect([now.boost, now.balance, now.gains[0]]).toEqual([12, -1, 12]);
  for (const nonsense of [null, 7, { boost: NaN }, { gains: [1, 2] }, { gains: Array(10).fill('6') }, { isEnabled: 'yes' }]) expect(withChanges(now, nonsense)).toEqual(now);
});

test('with the master switch off the song is untouched, whatever the sliders say; Full Sound is its own switch', () => {
  const loud = { ...untouched(), gains: Array(10).fill(6), boost: 6 };
  expect(isUntouched(loud)).toBe(true); expect(vector(loud)[0]).toBe(0);
  expect(isUntouched({ ...loud, isEnabled: true })).toBe(false); expect(vector({ ...loud, isEnabled: true })[0]).toBe(1);
  expect(isUntouched({ ...untouched(), isFullSoundEnabled: true })).toBe(false);
});

test('the frame and the page see the same sound and place, and a frame that is gone hears nothing more', () => {
  const player = new Player(), { demo: seen, letGo } = demo(player, () => 0); let calls = 0;
  seen.onChange(() => calls++); seen.apply({ isEnabled: true, boost: 3 }); seen.seek(12);
  expect(player.sound.boost).toBe(3); expect(seen.position()).toBeCloseTo(12); expect(calls).toBe(2);
  seen.seek(-5); expect(seen.position()).toBe(0); seen.seek(Infinity); expect(seen.position()).toBe(0);
  expect([seen.isPlaying(), seen.duration, seen.levels().peakLeft, seen.spectrum().length, seen.spectrum()[0]]).toEqual([false, 30, -60, 48, -90]);
  calls = 0; letGo(); player.setVolume(0.5); expect(calls).toBe(0);
});
