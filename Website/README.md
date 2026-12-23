# The website: getboomboom.vercel.app

One static page. `pnpm install`, then:

- `pnpm dev` to work on it, `pnpm build` to write `dist/`, `pnpm check` for types and tests.
- `BOOM_STANDIN=1 pnpm dev` puts a small page in place of the app in the frame while `public/replica/` is empty.

## Publish a new version of an app

1. Put the file on a GitHub release.
2. Edit `public/releases.json`: version, build (one higher), date, address, size, SHA-256 (`shasum -a 256 <file>`) and notes.
   Only addresses on github.com and getboomboom.vercel.app count. A platform that is not in the file is shown as "Coming soon".
3. Deploy. The page, all the apps and the iPhone's installer read this one file.

## What comes from elsewhere

- `src/sound/sound.wasm`: BoomBoom's own sound processor, built by the browser version (`public/engine/sound.wasm` there,
  made by its `native/build.sh`). When the processor changes, copy it again and run `pnpm check`.
- `src/look/flow.ts` and `light.ts`: the Mac app's light (`Packages/BoomMac/Sources/FeatureNotch`), moved to TypeScript and WebGL by hand.
- `public/replica/`: the app in "Take a closer look", a build of its own. It finds this page's sound in `parent.boomDemo`
  (`src/sound/demo.ts`) and says `{ boom: 'close' }` when it wants to leave the full screen.
- `public/shots/*.webp`, and `public/video/*.mp4` with a `.webp` of the same name: pictures and silent films. The page leaves
  out what is not there. The names it looks for are in `src/page/page.ts`. **After a new or changed one run
  `python3 tools/small.py`** (needs Pillow): it makes the smaller copies in `public/small/` that visitors get.
- The font, Atkinson Hyperlegible Next, is cut down to the letters used and under the SIL Open Font Licence (`src/fonts/OFL.txt`).

## The look

A launch page: one headline, one sentence and one thing to look at per screen. The four type sizes, the one frame, the one
width and the two stages (light, `is-dark`) are the variables at the top of `src/look/site.css`; use them, add none.
The app is pinned and changes its state while one scrolls (`src/look/tour.ts`). Without JavaScript, or with less movement
wanted, the states lie one under the other.

The numbers in "Tech specs" (`src/page/page.ts`) come from the engine's source and the project's README. Change both together.

`vercel.json` holds the headers: scripts and styles only from this site, none written into the page.
`test/site.test.ts` fails when words that must not be on this site are in anything that goes out.
