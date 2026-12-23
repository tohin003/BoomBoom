import { Apart } from './look/apart.ts';
import { Equaliser } from './look/equaliser.ts';
import { films } from './look/films.ts';
import { Light, prepareLight } from './look/light.ts';
import { Listener } from './look/listener.ts';
import { COVERS, Notch } from './look/notch.ts';
import { Stage, type System } from './look/stage.ts';
import { tour } from './look/tour.ts';
import { ANCHORS, barOffer, firstLook, heroOffer, offer } from './page/parts.ts';
import { type Platform, readReleases, type Releases } from './page/releases.ts';
import { systemOf } from './page/system.ts';
import { checkBits, verdict } from './sound/check.ts';
import { demo } from './sound/demo.ts';
import { Player, type State } from './sound/player.ts';
import { APART, PRESETS, type SoundSettings, untouched } from './sound/settings.ts';

const find = <T extends Element = HTMLElement>(selector: string) => document.querySelector<T>(selector)!;
const all = <T extends Element = HTMLElement>(selector: string) => [...document.querySelectorAll<T>(selector)];
const calm = matchMedia('(prefers-reduced-motion: reduce)');
const root = document.documentElement;
const player = new Player(), listener = new Listener(), forFrame = demo(player);
(window as unknown as { boomDemo: typeof forFrame.demo }).boomDemo = forFrame.demo;
root.dataset.js = '';

/** Which of these are on the screen: nothing else is drawn. */
const seen = new Set<Element>();
const watch = new IntersectionObserver(entries => { for (const { target, isIntersecting } of entries) if (isIntersecting) seen.add(target); else seen.delete(target); }, { rootMargin: '80px' });

// ---- The song's state, shown in one place ----------------------------------------------------------------------------

const status = find('[data-status]'), plays = all<HTMLButtonElement>('[data-play]');
const SAYS: Record<State, string> = {
  silent: status.textContent!, warming: 'Making the song. One moment.', playing: 'Playing through BoomBoom’s own engine. Go on, touch something.',
  paused: 'Paused.', failed: 'Your browser would not play it. The newest Chrome, Safari or Firefox should.',
};
let shownState: State = 'silent';
player.onChange(() => {
  const { state } = player; if (state === shownState) return;
  shownState = state; root.dataset.state = state; status.textContent = SAYS[state];
  for (const button of plays) { button.setAttribute('aria-label', state === 'playing' ? 'Pause the loop' : 'Play the loop'); button.toggleAttribute('aria-busy', state === 'warming'); }
  if (state === 'playing') wake();
});
for (const button of plays) { button.addEventListener('click', () => player.toggle()); button.addEventListener('pointerenter', () => player.prepare(), { once: true }); }
// Nothing is fetched for it, so it can be done while the visitor reads the first line.
if (!(navigator as { connection?: { saveData?: boolean } }).connection?.saveData) addEventListener('load', () => setTimeout(() => player.compose(), 1200));
// The light's own preparation takes a moment too: after the first sight of the page, not before.
addEventListener('load', () => setTimeout(() => 'requestIdleCallback' in window ? requestIdleCallback(prepareLight, { timeout: 2000 }) : prepareLight(), 300));
document.addEventListener('visibilitychange', () => { if (!document.hidden) wake(); });

// ---- The toys ----------------------------------------------------------------------------------------------------------

const equaliser = new Equaliser(find('[data-eq]'), gains => change({ gains }));
const presets = all<HTMLButtonElement>('[data-preset]');

/** A toy does something at once, also when the sound was switched off as a whole in the app further down. */
const change = (changes: Partial<SoundSettings>) => player.set({ isEnabled: true, ...changes });
let shownSound: SoundSettings | null = null;
function showSound() {
  const { sound } = player; if (sound === shownSound) return;
  shownSound = sound;
  equaliser.show(sound);
  presets.forEach((button, i) => button.setAttribute('aria-pressed', `${PRESETS[i]![1].every((gain, band) => gain === sound.gains[band])}`));
  width.value = `${sound.width}`; width.style.setProperty('--at', `${sound.width / 2}`); widthWord.style.setProperty('--wide', `${sound.width}`);
  find('[data-width-value]').textContent = sound.width === 1 ? 'as recorded' : sound.width === 0 ? 'mono' : `${Math.round(sound.width * 100)} %`;
}
player.onChange(showSound);
const volume = find<HTMLInputElement>('[data-volume]'), volumeText = find('[data-volume-value]');
function showVolume() { const now = player.loudness; volume.value = `${now}`; volume.style.setProperty('--at', `${now}`); volumeText.textContent = `${Math.round(now * 100)} %`; }
player.onChange(showVolume);
volume.addEventListener('input', () => player.setVolume(volume.valueAsNumber));
presets.forEach((button, i) => button.addEventListener('click', () => change({ gains: [...PRESETS[i]![1]] })));

const width = find<HTMLInputElement>('[data-width]'), widthWord = find('[data-width-word]');
width.addEventListener('input', () => change({ width: width.valueAsNumber }));

/** Held, by hand or by key: the song as it came. */
const compare = find<HTMLButtonElement>('[data-compare]');
const hold = (on: boolean) => { if (on === (compare.getAttribute('aria-pressed') === 'true')) return; player.compare(on); compare.setAttribute('aria-pressed', `${on}`); compare.textContent = on ? 'Everything is off' : 'Hold to compare'; equaliser.show(on ? untouched() : player.sound, on); };
compare.addEventListener('pointerdown', event => { compare.setPointerCapture(event.pointerId); hold(true); });
for (const end of ['pointerup', 'pointercancel', 'lostpointercapture', 'blur'] as const) compare.addEventListener(end, () => hold(false));
compare.addEventListener('keydown', event => { if (event.key === ' ' || event.key === 'Enter') { event.preventDefault(); hold(true); } });
compare.addEventListener('keyup', () => hold(false));
compare.addEventListener('contextmenu', event => event.preventDefault());

/** A phone's speakers sit closer together, seen from where it is held. */
const device = Math.min(screen.width, screen.height) < 600 ? APART.phone : APART.laptop;
const apart = new Apart(find('#apart'), isOn => player.separate(isOn ? device : APART.off));

const check = find<HTMLButtonElement>('[data-check]'), checked = find('[data-checked]');
check.addEventListener('click', async () => {
  check.disabled = true; checked.textContent = 'Comparing, without a sound.';
  const found = await checkBits(player); check.disabled = false; check.textContent = 'Check it again';
  checked.textContent = verdict(found, player);
});

// ---- What moves --------------------------------------------------------------------------------------------------------

const notch = new Notch(find('#notch'), player, palette => { stageLight?.setPalette(palette); chosen = palette; });
let chosen = COVERS[0]!, stageLight: Light | null = null;
/** Not there when the page was built without the app for the frame. */
const stageCanvas = document.querySelector<HTMLCanvasElement>('[data-stage-light]');

const buttons = plays.map(button => button.querySelector('svg')!);
let last = 0, isRunning = false, quietFor = 0;
function wake() { if (!isRunning && !document.hidden) { isRunning = true; last = performance.now(); requestAnimationFrame(frame); } }
/** One picture. The loop ends by itself once everything has come to rest. */
function frame(now: number) {
  const elapsed = Math.min((now - last) / 1000, 0.1), time = now / 1000, moment = player.now(), isPlaying = player.state === 'playing';
  last = now;
  listener.step(moment, isPlaying, elapsed);
  const { heard } = listener;
  if (!calm.matches) {
    const push = `${(heard.kick * heard.presence).toFixed(3)}`;
    for (const button of buttons) if (seen.has(button)) button.style.setProperty('--kick', push);
  }
  if (seen.has(notch.lid)) notch.draw(heard, listener.bands, player.place, calm.matches, elapsed, time);
  if (stageCanvas?.clientWidth && seen.has(stageCanvas)) {
    const cut = stageCanvas.nextElementSibling as HTMLElement;
    (stageLight ??= new Light(stageCanvas, chosen, { notch: { width: cut.offsetWidth, height: cut.offsetHeight } })).draw(heard, calm.matches, elapsed, time);
  }
  if (seen.has(apart.box)) apart.draw(heard, calm.matches, elapsed);
  if (seen.has(equaliser.box)) { equaliser.hear(isPlaying ? moment?.spectrum ?? null : null, elapsed); equaliser.draw(); }
  quietFor = isPlaying ? 0 : quietFor + elapsed;
  if (document.hidden || quietFor > 2.5) isRunning = false; else requestAnimationFrame(frame);
}
addEventListener('scroll', () => { quietFor = 0; wake(); }, { passive: true }); addEventListener('resize', () => { quietFor = 0; wake(); });
for (const element of [notch.lid, ...(stageCanvas ? [stageCanvas] : []), equaliser.box, apart.box, ...buttons]) watch.observe(element);

// The bar takes the colours of what lies under it.
const barBox = find('.bar'), darks = all('main > .is-dark');
const followBar = () => { const middle = barBox.offsetHeight / 2; barBox.classList.toggle('is-dark', darks.some(box => { const { top, bottom } = box.getBoundingClientRect(); return top <= middle && bottom > middle; })); };
addEventListener('scroll', followBar, { passive: true }); addEventListener('resize', followBar); followBar();
const tiles = new IntersectionObserver(entries => { for (const { target, isIntersecting } of entries) target.classList.toggle('is-seen', isIntersecting); }, { threshold: 0.5 });
for (const tile of all('[data-tile]')) tiles.observe(tile);

// ---- Downloads ---------------------------------------------------------------------------------------------------------

const system = systemOf(navigator.userAgent, navigator.maxTouchPoints);
if (system) root.dataset.system = system;
if (stageCanvas) new Stage(find('#try'), system ? ANCHORS[system] as System : 'mac', forFrame.letGo);
const isStill = calm.matches || !!(navigator as { connection?: { saveData?: boolean } }).connection?.saveData;
tour(find('[data-tour]'), films(isStill));
/** The visitor's own system comes first. */
if (system) { const list = find('[data-platforms]'); list.prepend(list.querySelector(`[data-platform="${system}"]`)!); }
function showReleases(releases: Releases) {
  find('[data-hero-offer]').innerHTML = heroOffer(system, releases); find('[data-bar-offer]').innerHTML = barOffer(system, releases);
  const look = document.querySelector('[data-first-look]'); if (look) look.textContent = firstLook(releases);
  for (const box of all('[data-offer]')) { const platform = box.dataset.offer as Platform; box.innerHTML = offer(platform, releases[platform]); box.closest('.platform')!.classList.toggle('is-soon', !releases[platform]); }
}
void fetch('/releases.json').then(answer => answer.ok ? answer.json() : Promise.reject(new Error(`${answer.status}`))).then(file => showReleases(readReleases(file))).catch(() => { /* What was written into the page when it was built stays. */ });
/** The file comes by itself; the page goes to what to do with it, opened. */
document.addEventListener('click', event => { const anchor = (event.target as Element).closest<HTMLElement>('[data-download]')?.dataset.download; if (anchor && Object.values(ANCHORS).includes(anchor)) setTimeout(() => { location.hash = anchor; }, 400); });
const openPlatform = () => document.getElementById(location.hash.slice(1))?.querySelector<HTMLDetailsElement>('.first-start')?.setAttribute('open', '');
addEventListener('hashchange', openPlatform); openPlatform();

// ---- The iPhone's steps ------------------------------------------------------------------------------------------------

const KEPT = 'boomboom-iphone-steps', ticks = all<HTMLInputElement>('[data-tick]'), ticksText = find('[data-ticks]');
const showTicks = () => { const done = ticks.filter(tick => tick.checked).length; ticksText.hidden = false; ticksText.textContent = done === ticks.length ? 'All five done. Go and listen to something.' : `${done} of ${ticks.length} done. Tick them off; this page remembers.`; };
try { const kept: unknown = JSON.parse(localStorage.getItem(KEPT) ?? '[]'); if (Array.isArray(kept)) for (const tick of ticks) tick.checked = kept.includes(Number(tick.dataset.tick)); } catch { /* Nothing kept, or not allowed to look. */ }
for (const tick of ticks) tick.addEventListener('change', () => { showTicks(); try { localStorage.setItem(KEPT, JSON.stringify(ticks.filter(one => one.checked).map(one => Number(one.dataset.tick)))); } catch { /* They stay ticked until the page is closed. */ } });
showTicks();
const copy = find<HTMLButtonElement>('[data-copy]'), installLine = find('[data-line]');
copy.addEventListener('click', async () => {
  try { await navigator.clipboard.writeText(installLine.textContent!); copy.textContent = 'Copied'; }
  catch { getSelection()?.selectAllChildren(installLine); copy.textContent = 'Selected. Press ⌘C'; }
  setTimeout(() => { copy.textContent = 'Copy the line'; }, 2500);
});

showSound(); showVolume(); wake();
// The headline's one push and the light behind the app wait for the letters.
void document.fonts.ready.then(() => { root.dataset.ready = ''; });
