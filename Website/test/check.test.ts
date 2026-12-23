import { expect, test } from 'vitest';
import { firstLook, heroOffer } from '../src/page/parts.ts';
import { page } from '../src/page/page.ts';
import type { Release } from '../src/page/releases.ts';
import { checkBits, verdict } from '../src/sound/check.ts';
import { type Moment, Player, type State } from '../src/sound/player.ts';
import { APART } from '../src/sound/settings.ts';

const at = (compared: number, changed = 0) => ({ compared, changed }) as Moment;
/** A player that has compared so many samples more each time it is asked. */
function fake(state: State, volume = 0.7, step = 40000, changed = 0) {
  const did: string[] = []; let compared = 0;
  const player = { state, loudness: volume, play() { did.push(`play at ${this.loudness}`); this.state = 'playing'; }, pause() { did.push('pause'); this.state = 'paused'; }, setVolume(to: number) { this.loudness = to; }, compare: (on: boolean) => { did.push(`off ${on}`); }, now: () => at(compared += step, changed) };
  return { player, did };
}
const now = async () => {};

test('a check of a silent page makes no sound and leaves everything as it was', async () => {
  const { player, did } = fake('silent');
  expect(await checkBits(player, now)).toEqual({ compared: 120000, changed: 0 });
  expect(did).toEqual(['off true', 'play at 0', 'off false', 'pause']); expect([player.state, player.loudness]).toEqual(['paused', 0.7]);
});

test('a playing song plays on, and a change is told as it is', async () => {
  const { player, did } = fake('playing', 0.7, 100000, 3);
  expect(await checkBits(player, now)).toEqual({ compared: 100000, changed: 3 }); expect(did).toEqual(['off true', 'off false']); expect(player.state).toBe('playing');
});

test('a check that gets nowhere ends, says so, and puts the volume back; one the listener has set stays', async () => {
  const { player } = fake('silent', 0.7, 0); expect(await checkBits(player, now)).toBeNull(); expect(player.loudness).toBe(0.7);
  const failed = fake('silent'); failed.player.play = function () { this.state = 'failed'; }; expect(await checkBits(failed.player, now)).toBeNull(); expect(failed.player.loudness).toBe(0.7);
  const touched = fake('silent'); let waits = 0; expect(await checkBits(touched.player, async () => { if (++waits === 3) touched.player.loudness = 0.4; })).not.toBeNull(); expect(touched.player.loudness).toBe(0.4);
});

test('the check says that something is on, and that the comparison was made without it', () => {
  const player = new Player(), found = { compared: 96000, changed: 0 };
  expect(verdict(found, player)).toBe('96,000 samples compared in your browser. None changed.');
  player.separate(APART.laptop); expect(verdict(found, player)).toBe('Speaker separation is on, and that changes the song, on purpose. With everything off for a moment: 96,000 samples compared in your browser. None changed.');
  player.set({ isEnabled: true, width: 2 }); expect(verdict(found, player)).toContain('Speaker separation and your sound setting are on');
});

test('Windows is a first look and not offered beside the others, until it is out', () => {
  const release: Release = { version: '1.0', build: 1, date: '2026-12-23', url: 'https://github.com/tohin003/BoomBoom/x', sha256: 'a'.repeat(64), size: 5e6, notes: [] }, nothing = { shots: new Map(), films: new Map(), hasReplica: true };
  const also = (html: string) => html.slice(html.indexOf('Also for')).replace(/<[^>]+>/g, '');
  expect(also(heroOffer('mac', { mac: release }))).toBe('Also for Android and iPhone'); expect(also(heroOffer('ios', {}))).toBe('Also for Mac and Android');
  expect(also(heroOffer('mac', { mac: release, windows: release }))).toBe('Also for Windows, Android and iPhone'); expect(also(heroOffer('windows', {}))).toBe('Also for Mac, Android and iPhone');
  expect(page({}, nothing)).toContain('A first look. The Windows app is not out yet.'); expect(page({ windows: release }, nothing)).not.toContain('A first look'); expect(firstLook({ windows: release })).toBe('');
});
