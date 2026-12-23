import { readFileSync } from 'node:fs';
import { expect, test } from 'vitest';
import { facts, longDate, megabytes, readReleases } from '../src/page/releases.ts';
import { systemOf } from '../src/page/system.ts';

const good = { version: '1.1', build: 2, date: '2026-12-23', url: 'https://github.com/tohin003/BoomBoom/releases/download/mac-v1.1/BoomBoom.dmg', sha256: 'a'.repeat(64), size: 8123456, page: 'https://getboomboom.vercel.app/#mac', notes: ['One'] };

test('a good file is read, and a platform that is not in it stays away', () => {
  const all = readReleases({ mac: good });
  expect(facts(all.mac!)).toBe('Version 1.1, 8.1 MB, 23 December 2026');
  expect(all.windows).toBeUndefined();
});

test('the iPhone app needs neither size nor sum', () => {
  const { sha256: _, size: __, ...ios } = good;
  expect(readReleases({ ios, mac: ios })).toEqual({ ios: { version: '1.1', build: 2, date: '2026-12-23', url: good.url, notes: ['One'] } });
});

test.each([
  ['version', 7], ['version', '<b>1</b>'], ['build', '2'], ['build', 0], ['build', 1.5], ['date', 'yesterday'], ['date', '2026-13-40'], ['sha256', 'abc'], ['size', -1], ['size', 'big'],
  ['url', 'http://github.com/x'], ['url', 'https://github.com.evil.example/x'], ['url', 'https://evil.example/github.com'], ['url', 'javascript:alert(1)'], ['url', 'https://a@github.com/x'], ['url', null],
])('a bad %s (%s) counts as not released', (key, value) => {
  expect(readReleases({ mac: { ...good, [key]: value }, android: good })).toEqual({ android: expect.objectContaining({ version: '1.1' }) });
});

test.each([[null], ['no'], [[]], [42], [{ mac: null, windows: 'soon', android: [] }]])('%j is no release at all', value => { expect(readReleases(value)).toEqual({}); });

test('notes that are no list or no text are left out', () => {
  expect(readReleases({ mac: { ...good, notes: 'x' } }).mac!.notes).toEqual([]);
  expect(readReleases({ mac: { ...good, notes: ['a', 3, null] } }).mac!.notes).toEqual(['a']);
});

test('the release file on the site is good, every entry of it', () => {
  const file = JSON.parse(readFileSync(new URL('../public/releases.json', import.meta.url), 'utf8'));
  expect(Object.keys(readReleases(file)).sort()).toEqual(Object.keys(file).sort());
});

test('dates and sizes read like English', () => {
  expect(longDate('2026-11-04')).toBe('4 November 2026');
  expect(megabytes(8123456)).toBe('8.1 MB');
  expect(megabytes(31900000)).toBe('32 MB');
});

test.each([
  ['Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15', 0, 'mac'],
  ['Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15', 5, null],
  ['Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/150.0.0.0 Safari/537.36', 10, 'windows'],
  ['Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 Chrome/150.0.0.0 Mobile Safari/537.36', 5, 'android'],
  ['Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1', 5, 'ios'],
  ['Mozilla/5.0 (X11; Linux x86_64; rv:150.0) Gecko/20100101 Firefox/150.0', 0, null],
  ['Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 Chrome/150.0.0.0 Safari/537.36', 0, null],
  ['', 0, null],
])('%s with %i touch points is %s', (agent, touch, system) => { expect(systemOf(agent, touch)).toBe(system); });
