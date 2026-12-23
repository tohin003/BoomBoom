import { processor } from '../sound/player.ts';
import type { Processor } from '../sound/processor.ts';
import { BANDS, MOST, type SoundSettings, untouched } from '../sound/settings.ts';
import { approach } from './flow.ts';

const REACH = 15, PLACES = 256;
/** The curve's frequencies: half a band to the left of the first dot to half a band to the right of the last. */
const at = (x: number) => 2 ** (Math.log2(BANDS[0]) + (x * BANDS.length - 0.5) * (Math.log2(BANDS[9] / BANDS[0]) / 9));
const HERTZ = Array.from({ length: PLACES }, (_, i) => Math.min(at(i / (PLACES - 1)), 20000));

/** Ten dots on the curve the processor really makes, with the measured spectrum behind them. */
export class Equaliser {
  private canvas: HTMLCanvasElement; private pen: CanvasRenderingContext2D; private handles: HTMLElement[];
  private sound = untouched(); private curve: ArrayLike<number> = new Float64Array(PLACES); private shown = new Float64Array(PLACES); private processor: Processor | null = null;
  private bars = new Float32Array(48).fill(-90); private width = 0; private height = 0; private isGhost = false;
  private dragging: { pointer: number; band: number } | null = null;

  constructor(readonly box: HTMLElement, private onGains: (gains: number[]) => void) {
    this.canvas = box.querySelector('canvas')!; this.pen = this.canvas.getContext('2d')!; this.handles = [...box.querySelectorAll<HTMLElement>('.handle')];
    const area = box.querySelector<HTMLElement>('.handles')!;
    new ResizeObserver(() => { this.width = 0; this.settle(); }).observe(area);
    // The processor for the curve is fetched when somebody comes near.
    new IntersectionObserver(([entry], watch) => { if (entry!.isIntersecting) { watch.disconnect(); void this.ready(); } }, { rootMargin: '400px' }).observe(box);
    area.addEventListener('pointerdown', event => {
      const handle = (event.target as Element).closest<HTMLElement>('.handle'); if (!handle || event.button) return;
      event.preventDefault(); handle.focus({ preventScroll: true }); area.setPointerCapture(event.pointerId); this.dragging = { pointer: event.pointerId, band: Number(handle.dataset.band) }; void this.ready();
    });
    area.addEventListener('pointermove', event => {
      if (this.dragging?.pointer !== event.pointerId) return;
      const place = area.getBoundingClientRect(), band = Math.min(Math.max(Math.floor((event.clientX - place.left) / place.width * BANDS.length), 0), 9);
      const gain = Math.round(Math.min(Math.max((0.5 - (event.clientY - place.top) / place.height) * 2 * REACH, -MOST), MOST) * 2) / 2;
      const gains = [...this.sound.gains], from = this.dragging.band;
      // A quick swipe jumps over dots: they get what lies between.
      const before = gains[from]!, way = Math.abs(band - from);
      for (let k = way ? 1 : 0; k <= way; k++) gains[from + Math.sign(band - from) * k] = Math.round((before + (gain - before) * (way ? k / way : 1)) * 2) / 2;
      this.dragging.band = band; this.onGains(gains);
    });
    const end = (event: PointerEvent) => { if (this.dragging?.pointer === event.pointerId) this.dragging = null; };
    area.addEventListener('pointerup', end); area.addEventListener('pointercancel', end);
    this.handles.forEach((handle, band) => {
      handle.addEventListener('keydown', event => {
        const now = this.sound.gains[band]!, next = { ArrowUp: now + 0.5, ArrowRight: now + 0.5, ArrowDown: now - 0.5, ArrowLeft: now - 0.5, PageUp: now + 3, PageDown: now - 3, Home: -MOST, End: MOST, Delete: 0 }[event.key];
        if (next === undefined) return;
        event.preventDefault(); void this.ready();
        this.onGains(this.sound.gains.map((gain, i) => i === band ? Math.min(Math.max(next, -MOST), MOST) : gain));
      });
      handle.addEventListener('dblclick', () => this.onGains(this.sound.gains.map((gain, i) => i === band ? 0 : gain)));
    });
  }

  private async ready() { if (this.processor) return; try { this.processor ??= await processor(); this.settle(); } catch { /* The dots still work; the curve stays flat until the next try. */ } }

  show(sound: SoundSettings, isGhost = false): void {
    this.sound = isGhost ? this.sound : sound; this.isGhost = isGhost;
    if (!isGhost) this.handles.forEach((handle, i) => {
      const gain = sound.gains[i]!;
      handle.parentElement!.style.setProperty('--y', `${-gain / (2 * REACH)}`); handle.setAttribute('aria-valuenow', `${gain}`); handle.setAttribute('aria-valuetext', `${gain} decibels`);
    });
    if (this.processor) this.curve = this.processor.response(sound, HERTZ);
    this.settle();
  }

  /** Drawn once without a running song; the frames take over when there are some. */
  private settle() { if (this.processor && !this.curve.length) this.curve = new Float64Array(PLACES); if (this.processor) this.curve = this.processor.response(this.isGhost ? untouched() : this.sound, HERTZ); this.shown.set(this.curve); this.draw(); }

  hear(spectrum: Float32Array | null, elapsed: number): void { for (let i = 0; i < 48; i++) this.bars[i] = approach(this.bars[i]!, spectrum?.[i] ?? -90, 0.015, 0.14, elapsed); }

  draw(): void {
    const { pen, canvas } = this;
    if (!this.width) { const scale = Math.min(devicePixelRatio, 2); this.width = canvas.clientWidth; this.height = canvas.clientHeight; canvas.width = this.width * scale; canvas.height = this.height * scale; pen.scale(scale, scale); }
    const { width, height } = this, middle = height / 2, y = (db: number) => middle - db / REACH * middle;
    pen.clearRect(0, 0, width, height);
    pen.fillStyle = '#ebe7dd';
    const lowest = Math.log2(HERTZ[0]!), span = Math.log2(at(1)) - lowest;
    for (let i = 0; i < 48; i++) {
      const from = (Math.log2(20 * 1000 ** (i / 48)) - lowest) / span * width, wide = Math.log2(1000) / 48 / span * width, tall = Math.min(Math.max((this.bars[i]! + 72) / 66, 0), 1) * height;
      pen.fillRect(from + 1, height - tall, wide - 2, tall);
    }
    pen.strokeStyle = '#efece4'; pen.lineWidth = 1; pen.beginPath();
    for (const db of [-12, -6, 6, 12]) { pen.moveTo(0, Math.round(y(db)) + 0.5); pen.lineTo(width, Math.round(y(db)) + 0.5); }
    pen.stroke();
    pen.strokeStyle = '#cfcabd'; pen.beginPath(); pen.moveTo(0, Math.round(middle) + 0.5); pen.lineTo(width, Math.round(middle) + 0.5); pen.stroke();
    pen.beginPath();
    for (let i = 0; i < PLACES; i++) pen.lineTo(i / (PLACES - 1) * width, y(this.shown[i]!));
    pen.strokeStyle = this.isGhost ? '#8a8578' : '#111111'; pen.lineWidth = 3; pen.lineJoin = 'round'; pen.stroke();
    pen.lineTo(width, middle); pen.lineTo(0, middle); pen.closePath(); pen.fillStyle = 'rgba(255,214,10,.32)'; pen.fill();
  }
}
