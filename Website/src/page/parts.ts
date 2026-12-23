import { facts, type Platform, type Release, type Releases } from './releases.ts';

export const escape = (text: string) => text.replace(/[&<>"']/g, sign => `&#${sign.charCodeAt(0)};`);
export const SOURCE = 'https://github.com/tohin003/BoomBoom';
export const NAMES: Record<Platform, string> = { mac: 'Mac', windows: 'Windows', android: 'Android', ios: 'iPhone' };
export const ANCHORS: Record<Platform, string> = { mac: 'mac', windows: 'windows', android: 'android', ios: 'iphone' };

const PLAY = '<path class="is-play" d="M41.5 37.2c0-2.6 2.8-4.200 5-2.900l22.200 12.800c2.200 1.300 2.200 4.500 0 5.800l-22.200 12.800c-2.200 1.300-5-.3-5-2.900Z"/>';
const PAUSE = '<path class="is-pause" d="M42 36v28M58 36v28"/>';
/** The icon's own mark: a disc, two arcs, and play or pause between them. */
export const mark = () => `<svg viewBox="0 0 100 100" aria-hidden="true" focusable="false"><circle class="disc" cx="50" cy="50" r="50"/><path class="arc arc-left" d="M29.500 26.500a34 34 0 0 0 0 47"/><path class="arc arc-right" d="M70.500 26.500a34 34 0 0 1 0 47"/>${PLAY}${PAUSE}</svg>`;

export interface Size { width: number; height: number }
export interface Copy extends Size { address: string }
/** What was in public/ when the page was built: each picture's copies from small to large, the films (video/, with a picture of the same name), and the app for the frame. */
export interface Found { shots: ReadonlyMap<string, Copy[]>; films: ReadonlyMap<string, Size>; hasReplica: boolean }
const srcset = (copies: Copy[]) => copies.map(({ address, width }) => `${address} ${width}w`).join(', ');
/** A picture with its real size, so that nothing moves when it arrives. Nothing when it is not there. `sizes`: how wide it is on the page. */
const image = (copies: Copy[], alt: string, sizes: string, isFirst = false) => {
  const last = copies.at(-1)!;
  return `<img src="${copies[Math.min(1, copies.length - 1)]!.address}"${copies.length > 1 ? ` srcset="${srcset(copies)}" sizes="${sizes}"` : ''} alt="${escape(alt)}" width="${last.width}" height="${last.height}" ${isFirst ? 'fetchpriority="high"' : 'loading="lazy"'} decoding="async">`;
};
export const shot = ({ shots }: Found, name: string, alt: string, sizes: string, isFirst = false) => { const copies = shots.get(name); return copies ? image(copies, alt, sizes, isFirst) : ''; };
/** Silent, plays only on the screen, and has a pause button. Without JavaScript its first picture stays. */
export const film = ({ films, shots }: Found, name: string, what: string, sizes: string) => {
  const size = films.get(name);
  return size ? `<div class="film" data-film>${image(shots.get(name) ?? [{ address: `/video/${name}.webp`, ...size }], what, sizes)}<video src="/video/${name}.mp4" width="${size.width}" height="${size.height}" muted playsinline loop preload="none" aria-label="${escape(what)}"></video><button type="button" class="film-button" data-film-button hidden aria-label="Play the film: ${escape(what)}"><svg viewBox="0 0 24 24" aria-hidden="true"><path class="is-play" d="M8 5v14l11-7z"/><path class="is-pause" d="M8 5v14M16 5v14"/></svg></button></div>` : '';
};

/** What a platform's button and facts say; the browser fills the same places again from a newer release file. */
export function offer(platform: Platform, release: Release | undefined): string {
  const name = NAMES[platform];
  if (!release) return `<p class="soon">Coming soon</p><p class="offer-facts">The ${name} version is not out yet. This page will have it the moment it is.</p>`;
  return `<a class="button" href="${escape(release.url)}" data-download>Download for ${name}</a>
<p class="offer-facts">${escape(facts(release))}</p>
<details class="sum"><summary>Check the file (SHA-256)</summary><code>${release.sha256}</code></details>`;
}

/** The bar's button, always on the screen: the visitor's own file, or the way to it. */
export function barOffer(system: Platform | null, releases: Releases): string {
  const release = system && system !== 'ios' ? releases[system] : undefined;
  if (system && release) return `<a class="button" href="${escape(release.url)}" data-download="${ANCHORS[system]}" aria-label="Download for ${NAMES[system]}">Download</a>`;
  return `<a class="button" href="#${system ? ANCHORS[system] : 'get'}">Download</a>`;
}

/** Over the app's Windows face, until there is one to have. */
export const firstLook = (releases: Releases) => releases.windows ? '' : 'A first look. The Windows app is not out yet.';

/** The hero's buttons: the visitor's own system, or all four. */
export function heroOffer(system: Platform | null, releases: Releases): string {
  const link = (platform: Platform) => `<a href="#${ANCHORS[platform]}">${NAMES[platform]}</a>`;
  const release = system && releases[system];
  // Windows is named among the others once it can be had.
  const others = (['mac', 'windows', 'android', 'ios'] as const).filter(platform => platform !== system && (platform !== 'windows' || releases.windows)).map(link);
  const also = `<p class="also">Also for ${others.slice(0, -1).join(', ')} and ${others.at(-1)}</p>`;
  if (system === 'ios') return `<a class="button" href="#iphone">Put it on this iPhone</a>${also}`;
  if (system && release) return `<a class="button" href="${escape(release.url)}" data-download="${ANCHORS[system]}">Download for ${NAMES[system]}</a>${also}`;
  if (system) return `<a class="button" href="#${ANCHORS[system]}">${NAMES[system]}: coming soon</a>${also}`;
  return `<p class="all-four">${(['mac', 'windows', 'android', 'ios'] as const).map(platform => `<a class="button" href="#${ANCHORS[platform]}">${NAMES[platform]}</a>`).join('')}</p>`;
}
