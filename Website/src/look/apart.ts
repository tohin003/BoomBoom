import type { Heard } from './flow.ts';

const WORDS = {
  off: 'The drawing, seen from above: a laptop with two speakers and a head in front of it. Each speaker reaches both ears, so the music sits in a narrow spot in the middle.',
  on: 'The drawing, seen from above: each speaker now reaches only the ear on its own side, so left and right open up. The middle has stayed where it was.',
};

/** A laptop, a head and the four ways from the speakers to the ears. The switch opens it (site.css), the song moves it. */
export class Apart {
  readonly box: HTMLElement; private words: HTMLElement; private flow = 0;
  constructor(section: HTMLElement, onSwitch: (isOn: boolean) => void) {
    this.box = section.querySelector<HTMLElement>('[data-apart-drawing]')!; this.words = section.querySelector<HTMLElement>('[data-apart-words]')!;
    const button = section.querySelector<HTMLButtonElement>('[data-separation]')!;
    button.addEventListener('click', () => {
      const isOn = button.getAttribute('aria-checked') !== 'true';
      button.setAttribute('aria-checked', `${isOn}`); section.classList.toggle('is-apart', isOn); this.words.textContent = isOn ? WORDS.on : WORDS.off; onSwitch(isOn);
    });
    this.words.textContent = WORDS.off;
  }

  draw({ level, tilt, voice, presence }: Heard, isCalm: boolean, elapsed: number): void {
    const { style } = this.box, set = (name: string, value: number) => style.setProperty(name, (isCalm ? 0 : value).toFixed(3));
    this.flow = (this.flow + elapsed * 34 * presence) % 15;
    set('--flow', -this.flow); set('--left', level * (1 - Math.max(tilt, 0))); set('--right', level * (1 + Math.min(tilt, 0))); set('--middle', Math.max(voice, level * 0.6) * presence);
  }
}
