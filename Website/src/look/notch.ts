import type { Player } from '../sound/player.ts';
import { LENGTH } from '../sound/player.ts';
import type { Heard } from './flow.ts';
import { Light, type Palette } from './light.ts';

const shares = [0.4, 0.25, 0.2, 0.15];
/** One for each cover in the row, neighbouring colours only, as covers mostly are. */
export const COVERS: Palette[] = [
  { colors: ['#FFC61A', '#FFB210', '#FF9C14', '#FF7F1F'], shares }, { colors: ['#F0694F', '#DB4F55', '#C03A5C', '#8E3A78'], shares },
  { colors: ['#38A9DC', '#5A86DC', '#8A6BD0', '#BC5DB0'], shares }, { colors: ['#5FE0A0', '#36C8A4', '#24A7AE', '#2B7FB0'], shares },
];
const clock = (seconds: number) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;

/** The top edge of a MacBook: the light, and the small player that comes out of the notch and plays the loop. */
export class Notch {
  readonly lid: HTMLElement; private light: Light | null = null; private canvas: HTMLCanvasElement; private notch: HTMLButtonElement; private island: HTMLElement; private inside: HTMLElement;
  private place: HTMLInputElement; private now: HTMLElement; private bars: HTMLElement[]; private chosen = 0; private hasNotch = true; private isOpen = false; private shown = -1;

  constructor(section: HTMLElement, player: Player, onCover: (palette: Palette) => void) {
    const find = <T extends HTMLElement>(selector: string) => section.querySelector<T>(selector)!;
    this.lid = find('[data-lid]'); this.canvas = find('[data-mac-light]'); this.notch = find('[data-notch]'); this.island = find('[data-island]'); this.inside = find('[data-island-inside]');
    this.place = find('[data-island-place]'); this.now = find('[data-island-now]'); this.bars = [...section.querySelectorAll<HTMLElement>('.live i')];
    const covers = [...section.querySelectorAll<HTMLButtonElement>('[data-cover]')];
    covers.forEach((button, i) => button.addEventListener('click', () => {
      this.chosen = i; covers.forEach((other, j) => other.setAttribute('aria-pressed', `${i === j}`));
      this.lid.dataset.lid = `${i}`; this.light?.setPalette(COVERS[i]!); onCover(COVERS[i]!);
    }));
    this.lid.dataset.lid = '0';
    this.notch.addEventListener('click', () => this.open(!this.isOpen));
    this.island.addEventListener('keydown', event => { if (event.key === 'Escape' && this.isOpen) { this.open(false); this.notch.focus(); } });
    // As on the Mac: a click beside it puts it away.
    this.lid.addEventListener('pointerdown', event => { if (this.isOpen && !this.island.contains(event.target as Node)) this.open(false); });
    const without = find<HTMLButtonElement>('[data-no-notch]');
    without.addEventListener('click', () => {
      this.hasNotch = !this.hasNotch; without.setAttribute('aria-checked', `${!this.hasNotch}`); this.lid.classList.toggle('has-none', !this.hasNotch);
      this.open(false); if (this.light) this.light.place = this.where();
    });
    this.place.addEventListener('input', () => player.seek(this.place.valueAsNumber / LENGTH));
    find('[data-island-start]').addEventListener('click', () => player.seek(0));
    const volume = find<HTMLInputElement>('[data-island-volume]');
    volume.addEventListener('input', () => player.setVolume(volume.valueAsNumber));
    const show = () => { volume.value = `${player.loudness}`; volume.style.setProperty('--at', volume.value); this.follow(player.place * LENGTH); };
    player.onChange(show); show();
  }

  private open(isOpen: boolean) {
    this.isOpen = isOpen; this.lid.classList.toggle('is-open', isOpen); this.inside.inert = !isOpen;
    this.notch.setAttribute('aria-expanded', `${isOpen}`); this.notch.setAttribute('aria-label', isOpen ? 'The notch: put the small player away' : 'The notch: open the small player');
  }

  /** On the canvas's own scale: the whole lid is drawn larger or smaller with the page. */
  private where() { return { notch: this.hasNotch ? { width: this.notch.offsetWidth, height: 32 } : null }; }

  private follow(seconds: number) {
    this.place.style.setProperty('--at', `${seconds / LENGTH}`);
    if (Math.abs(seconds - this.shown) < 0.1) return;
    this.shown = seconds; this.place.value = `${seconds}`; this.place.setAttribute('aria-valuetext', `${Math.round(seconds)} seconds`); this.now.textContent = clock(seconds);
  }

  draw(heard: Heard, bands: number[], place: number, isCalm: boolean, elapsed: number, time: number): void {
    (this.light ??= new Light(this.canvas, COVERS[this.chosen]!, this.where())).draw(heard, isCalm, elapsed, time);
    if (!this.isOpen) return;
    this.follow(place * LENGTH);
    this.lid.style.setProperty('--beat', isCalm ? '0' : (heard.kick * heard.presence).toFixed(3));
    this.bars.forEach((bar, i) => { bar.style.transform = `scaleY(${(0.14 + 0.86 * (isCalm ? 0.3 * heard.presence : bands[i]!)).toFixed(3)})`; });
  }
}
