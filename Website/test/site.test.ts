import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterAll, beforeAll, expect, test } from 'vitest';
import { build } from 'vite';

// The site as it goes out, built into a folder of its own.
const folder = mkdtempSync(join(tmpdir(), 'boomboom-site-'));
let files: { name: string; text: string }[] = [];
beforeAll(async () => {
  await build({ root: new URL('..', import.meta.url).pathname, logLevel: 'error', build: { outDir: folder, emptyOutDir: true } });
  files = readdirSync(folder, { recursive: true, encoding: 'utf8' }).filter(name => /\.(html|js|css|json|svg)$/.test(name)).map(name => ({ name, text: readFileSync(join(folder, name), 'utf8') }));
}, 60000);
afterAll(() => rmSync(folder, { recursive: true, force: true }));

test.each(['youtube', 'yt music', 'ad-free', 'ad free', 'no ads'])('nothing that goes out says "%s"', words => {
  expect(files.length).toBeGreaterThan(4);
  expect(files.filter(({ name, text }) => `${name}\n${text}`.toLowerCase().replace(/&nbsp;|\s+/g, ' ').includes(words)).map(file => file.name)).toEqual([]);
});

test('the page is complete without JavaScript, and the headers let it run: no script, style or foreign address in it', () => {
  const html = files.find(file => file.name === 'index.html')!.text;
  for (const part of ['id="mac"', 'id="windows"', 'id="android"', 'id="iphone"', 'https://getboomboom.vercel.app/iphone.sh', 'Open Anyway', 'Run anyway', 'Trust yourself']) expect(html).toContain(part);
  expect(html).not.toMatch(/<script(?![^>]*\bsrc=)|\sstyle=|<style|\son\w+=/);
  const loaded = [...html.matchAll(/<(?:script|img|link)\b[^>]*(?:src|href)="([^"]+)"[^>]*>/g)].filter(([tag]) => !tag!.includes('canonical')).map(([, address]) => address!);
  expect(loaded.length).toBeGreaterThan(4);
  expect(loaded.filter(address => !address.startsWith('/'))).toEqual([]);
});

test('a page may put only this site in a frame, only the app may be put in one, and never do two rules set the same header', () => {
  const { headers } = JSON.parse(readFileSync(new URL('../vercel.json', import.meta.url), 'utf8')) as { headers: { source: string; headers: { key: string; value: string }[] }[] };
  const policies = (path: string) => headers.filter(({ source }) => new RegExp(`^${source}$`).test(path)).flatMap(rule => rule.headers).filter(({ key }) => key === 'content-security-policy').map(({ value }) => value);
  for (const [path, ancestors] of [['/', "'none'"], ['/assets/index.js', "'none'"], ['/replica/index.html', "'self'"], ['/replica/assets/app.js', "'self'"]] as const) {
    expect(policies(path)).toHaveLength(1);
    expect(policies(path)[0]).toContain(`frame-ancestors ${ancestors}`);
    expect(policies(path)[0]).not.toMatch(/script-src[^;]*unsafe-inline/);
  }
  expect(policies('/')[0]).toContain("frame-src 'self'");
});
