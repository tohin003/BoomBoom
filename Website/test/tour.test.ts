import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { expect, test } from 'vitest';
import { films } from '../src/look/films.ts';
import { stateAt } from '../src/look/tour.ts';
import { page } from '../src/page/page.ts';
import { barOffer, type Found, heroOffer } from '../src/page/parts.ts';
import type { Releases } from '../src/page/releases.ts';

const shots: Found['shots'] = new Map(['mac-home', 'mac-nowplaying', 'mac-equaliser', 'iphone-home', 'iphone-player', 'iphone-equaliser'].map(name => [name, [{ address: `/small/${name}-480.webp`, width: 480, height: 300 }, { address: `/small/${name}-1920.webp`, width: 1920, height: 1200 }]]));
const nothing: Found = { shots: new Map(), films: new Map(), hasReplica: false }, one: Releases = { android: { version: '1.0', build: 1, date: '2026-11-14', url: 'https://github.com/tohin003/BoomBoom/x.apk', sha256: 'a'.repeat(64), size: 5e6, notes: [] } };

test('each state of the app gets the same stretch of the way, and before and after it the first and the last stay', () => {
  const height = 4300, screen = 900, at = (past: number) => stateAt(-past, height, screen, 4);
  expect([at(-900), at(0), at(849), at(850), at(1700), at(2550), at(3399), at(3400), at(9000)]).toEqual([0, 0, 0, 1, 2, 3, 3, 3, 3]);
  expect(stateAt(0, 500, 900, 4)).toBe(0);
});

test('a missing picture, film or app leaves no hole: no empty frame, no video without its file', () => {
  const bare = page({}, nothing);
  expect(bare).not.toMatch(/<video|<div class="(window|handset|film)[^"]*"><\/div>|id="try"|undefined/);
  const still = page({}, { ...nothing, shots }); expect(still).not.toContain('<video'); expect(still).toContain('class="window"');
  const moving = page({}, { shots, films: new Map([['mac-tour', { width: 1920, height: 1200 }]]), hasReplica: true });
  expect([...moving.matchAll(/<video src="([^"]+)"/g)].map(([, address]) => address)).toEqual(['/video/mac-tour.mp4']); expect(moving).toContain('id="try"');
});

test('the visitor’s own download stands in the bar and under the headline, before any picture', () => {
  expect(heroOffer('android', one)).toMatch(/href="https:\/\/github\.com[^"]*x\.apk"[^>]*>Download for Android/); expect(barOffer('android', one)).toContain('x.apk');
  expect(barOffer('mac', one)).toContain('href="#mac"'); expect(barOffer('ios', one)).toContain('href="#iphone"'); expect(barOffer(null, one)).toContain('href="#get"');
  const html = page(one, { ...nothing, shots }); expect(html.indexOf('data-hero-offer')).toBeLessThan(html.indexOf('<img'));
});

test('Windows is coming soon until it is released, and nothing says that it tells of new versions', () => {
  const windows = { ...one.android!, url: 'https://github.com/tohin003/BoomBoom/x.exe' };
  expect(page(one, nothing)).toContain('Windows 10 and 11. Coming soon'); expect(page({ windows }, nothing)).not.toContain('11. Coming soon');
  expect(page({}, nothing)).toContain('The Mac, iPhone and Android apps tell you');
});

test('a phone is offered small pictures, and every picture of the page has a small copy', () => {
  const html = page({}, { ...nothing, shots });
  for (const [tag] of html.matchAll(/<img[^>]*>/g)) expect(tag).toMatch(/srcset="[^"]*-480\.webp 480w.*sizes="[^"]+"/);
  const at = (path: string) => new URL(`../public/${path}`, import.meta.url), small = existsSync(at('small')) ? readdirSync(at('small')) : [];
  for (const name of readdirSync(at('shots')).filter(file => file.endsWith('.webp'))) expect(small.some(copy => copy.replace(/-\d+\.webp$/, '.webp') === name), name).toBe(true);
});

/** Just enough of a film on the page. */
function filmBox(isShown: () => boolean) {
  const calls: string[] = [], events: Record<string, () => void> = {}, attributes = new Map([['aria-label', 'a walk']]); let see = (_: { isIntersecting: boolean }[]) => {};
  const video = { getAttribute: () => 'a walk', addEventListener: () => {}, play: async () => { calls.push('play'); }, pause: () => { calls.push('pause'); } };
  const button = { hidden: true, toggleAttribute: () => {}, setAttribute: (name: string, value: string) => attributes.set(name, value), addEventListener: (name: string, act: () => void) => { events[name] = act; } };
  const box = { querySelector: (selector: string) => selector === 'video' ? video : button, closest: () => isShown() ? null : {}, classList: { add: () => {} } };
  (globalThis as unknown as { IntersectionObserver: unknown }).IntersectionObserver = class { constructor(act: typeof see) { see = act; } observe() {} };
  return { calls, press: () => events.click!(), appear: () => see([{ isIntersecting: true }]), leave: () => see([{ isIntersecting: false }]), root: { querySelectorAll: () => [box] } as unknown as ParentNode };
}

test('a film plays only while it is seen and its state shows', () => {
  let isShown = false; const film = filmBox(() => isShown), follow = films(false, film.root);
  film.appear(); expect(film.calls.at(-1)).toBe('pause'); isShown = true; follow(); expect(film.calls.at(-1)).toBe('play'); film.leave(); expect(film.calls.at(-1)).toBe('pause');
});

test('with less movement or fewer bytes wanted no film starts by itself, but its button starts it', () => {
  const film = filmBox(() => true); films(true, film.root); film.appear(); expect(film.calls).toEqual(['pause']); film.press(); expect(film.calls.at(-1)).toBe('play');
});

test('without movement or JavaScript nothing is pinned or hidden: every rule for that asks for both', () => {
  const css = readFileSync(new URL('../src/look/site.css', import.meta.url), 'utf8'), from = css.indexOf('@media (prefers-reduced-motion: no-preference) {'), to = css.indexOf('@media (prefers-reduced-motion: reduce)');
  const outside = css.slice(0, from) + css.slice(to); expect(from).toBeGreaterThan(0); expect(outside).not.toMatch(/\.(state|pin|tour)[^{}]*\{[^}]*(sticky|opacity: 0|100svh)/);
  for (const line of css.slice(from, to).split('\n').filter(line => /opacity: 0|sticky/.test(line))) expect(line).toMatch(/\[data-js\]|\.is-seen/); // .is-seen is only ever set by main.ts
});

test('a dot of the equaliser moves with its band: nothing between the column that carries --y and the dot sets it again', () => {
  const css = readFileSync(new URL('../src/look/site.css', import.meta.url), 'utf8');
  expect(css).toMatch(/\.handle \{[^}]*var\(--y\)/); expect(css).not.toMatch(/\.handle[^{]*\{[^}]*--y:/);
});
