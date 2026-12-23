import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { defineConfig, type Plugin } from 'vite';
import { page } from './src/page/page.ts';
import type { Found, Size } from './src/page/parts.ts';
import { readReleases } from './src/page/releases.ts';

const here = (path: string) => new URL(path, import.meta.url);

/** A .webp's own width and height, from its first bytes; null for a file that is not one, or not finished. */
function sizeOf(file: URL): Size | null {
  const b = readFileSync(file); if (b.length < 30) return null;
  const kind = b.toString('latin1', 12, 16);
  if (kind === 'VP8X') return { width: 1 + b.readUIntLE(24, 3), height: 1 + b.readUIntLE(27, 3) };
  if (kind === 'VP8L') { const bits = b.readUInt32LE(21); return { width: 1 + (bits & 0x3fff), height: 1 + (bits >> 14 & 0x3fff) }; }
  if (kind === 'VP8 ') return { width: b.readUInt16LE(26) & 0x3fff, height: b.readUInt16LE(28) & 0x3fff };
  return null;
}
/** The finished pictures of a folder. The page goes out without the others, and the build says so. */
function pictures(folder: string): Map<string, Size> {
  const all = new Map<string, Size>();
  for (const file of existsSync(here(folder)) ? readdirSync(here(folder)).filter(name => name.endsWith('.webp')) : []) {
    const size = sizeOf(here(`${folder}/${file}`));
    if (size) all.set(file.slice(0, -5), size); else console.warn(`\n${folder}/${file} is no finished WebP picture: left out.\n`);
  }
  return all;
}

/** The pictures the page shows: the smaller copies (tools/small.py) where there are some, else the picture itself. The films' first pictures count too. */
function shots(): Found['shots'] {
  const small = pictures('public/small'), all: Found['shots'] = new Map(['shots', 'video'].flatMap(folder => [...pictures(`public/${folder}`)].map(([name, size]) => {
    const copies = [...small].filter(([copy]) => copy.replace(/-\d+$/, '') === name).map(([copy, own]) => ({ address: `/small/${copy}.webp`, ...own })).sort((a, b) => a.width - b.width);
    if (!copies.length) console.warn(`\nNo smaller copies of ${name}: run python3 tools/small.py\n`);
    return [name, copies.length ? copies : [{ address: `/${folder}/${name}.webp`, ...size }]];
  })));
  return all;
}

const REPLICA = 'replica/index.html';
/** For work on the page while there is no replica: BOOM_STANDIN=1 puts a small page in its place. Never for the real site. */
const isStandin = process.env.BOOM_STANDIN === '1' && !existsSync(here(`public/${REPLICA}`));

/** The page is written out when it is built, with the newest release's numbers in it: it is complete without JavaScript. */
const written: Plugin = {
  name: 'page',
  transformIndexHtml: html => {
    const films = new Map([...pictures('public/video')].filter(([name]) => existsSync(here(`public/video/${name}.mp4`))));
    const found: Found = { shots: shots(), films, hasReplica: isStandin || existsSync(here(`public/${REPLICA}`)) };
    if (!found.hasReplica) console.warn(`\npublic/${REPLICA} is missing: the page goes out WITHOUT the section "Try it".\n`);
    return html.replace('<!--page-->', () => page(readReleases(JSON.parse(readFileSync(here('public/releases.json'), 'utf8'))), found));
  },
  generateBundle() { if (isStandin) for (const file of ['index.html', 'standin.js']) this.emitFile({ type: 'asset', fileName: `replica/${file}`, source: readFileSync(here(`test/standin/${file}`)) }); },
};

export default defineConfig({
  plugins: [written],
  build: { target: ['chrome111', 'safari16.4', 'firefox115'], assetsInlineLimit: 0, modulePreload: { polyfill: false } },
  worker: { format: 'es' },
});
