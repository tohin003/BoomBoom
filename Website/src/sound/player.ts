import type { Loop } from './loop.ts';
import { Processor } from './processor.ts';
import { APART, isUntouched, type Separation, untouched, vector, withChanges } from './settings.ts';
import stationUrl from './station.js?url&no-inline';
import wasmUrl from './sound.wasm?url&no-inline';

/** One moment of the sound, measured on what left for the loudspeaker. */
export interface Moment {
  /** On the sound's own clock. */ time: number; /** 0...1 of the loop. */ place: number; /** How many jumps it has made. */ seeks: number;
  /** Peak left and right, RMS left and right (factors), what the limiter holds back (dB), loudness before and after (LUFS), whether those two count. */ levels: Float32Array;
  truePeak: number; /** Mean power under 110 Hz, around 700 Hz and over 7 kHz since the last moment. */ powers: [number, number, number]; /** 48 bands from 20 Hz to 20 kHz, dB. */ spectrum: Float32Array;
  /** Samples checked against what came in since everything went off, and how many differ. */ compared: number; changed: number;
  /** Samples. */ delay: number;
}
export type State = 'silent' | 'warming' | 'playing' | 'paused' | 'failed';
const RATE = 48000;
/** Seconds. */ export const LENGTH = 30;

let code: Promise<ArrayBuffer> | undefined;
export const processorCode = () => code ??= fetch(wasmUrl).then(answer => { if (!answer.ok) throw new Error(`${answer.status}`); return answer.arrayBuffer(); }).catch(error => { code = undefined; throw error; });

let one: Promise<Processor> | undefined;
/** The one on the page itself, for the curve and the headroom. */
export const processor = () => one ??= processorCode().then(bytes => new Processor(bytes)).catch(error => { one = undefined; throw error; });

export class Player {
  state: State = 'silent';
  /** Whoever shows the song or its sound: the page, and the app in the frame. */
  private listeners = new Set<() => void>();
  sound = untouched(); separation: Separation = APART.off;
  private isComparing = false;
  private context: AudioContext | null = null; private node: AudioWorkletNode | null = null; private song: Promise<Loop> | null = null;
  private coming: Moment[] = []; private rest: ReturnType<typeof setTimeout> | undefined;
  private gain: GainNode | null = null; private volume = 1; private sought = { place: 0, count: 0 }; private curve: Processor | null = null;

  private enter(state: State) { if (state !== this.state) { this.state = state; this.changed(); } }
  private changed() { for (const listener of [...this.listeners]) listener(); }
  onChange(listener: () => void): () => void { this.listeners.add(listener); return () => { this.listeners.delete(listener); }; }

  /** Works the song out away from the page, so that the press finds it ready. */
  compose(): void { if (this.state === 'silent') void this.make().catch(() => {}); }
  /** Somebody is about to press. */
  prepare(): void { this.compose(); if (this.state === 'silent') void processorCode().catch(() => {}); }

  private make(): Promise<Loop> {
    return this.song ??= new Promise<Loop>((done, fail) => {
      const worker = new Worker(new URL('./loop.worker.ts', import.meta.url), { type: 'module' });
      worker.onmessage = ({ data }) => { done(data); worker.terminate(); };
      worker.onerror = () => { this.song = null; worker.terminate(); fail(new Error('the song could not be made')); };
      worker.postMessage(RATE);
    });
  }

  /** From a press only: browsers keep a page silent until then. */
  toggle(): void {
    switch (this.state) {
      case 'warming': return;
      case 'playing': this.pause(); return;
      case 'paused': clearTimeout(this.rest); void this.context!.resume(); this.node!.port.postMessage({ t: 'play', on: true }); this.enter('playing'); return;
      case 'silent': case 'failed': void this.start();
    }
  }

  pause(): void {
    if (this.state !== 'playing') return;
    this.node!.port.postMessage({ t: 'play', on: false }); this.enter('paused');
    // After the fade the sound device may rest.
    this.rest = setTimeout(() => void this.context!.suspend(), 1500);
  }

  private async start() {
    this.enter('warming');
    try {
      // On an iPhone the ring switch would silence the page.
      const session = (navigator as { audioSession?: { type: string } }).audioSession; if (session) session.type = 'playback';
      const context = this.context ??= new AudioContext({ sampleRate: RATE, latencyHint: 'playback' });
      const awake = context.resume();
      const [song, bytes] = await Promise.all([this.make(), processorCode(), context.audioWorklet.addModule(stationUrl), awake]);
      this.node = new AudioWorkletNode(context, 'station', { numberOfInputs: 0, outputChannelCount: [2], processorOptions: { code: bytes, left: song.left, right: song.right, place: this.sought.place } });
      this.node.port.onmessage = ({ data }) => { this.coming.push(data); if (this.coming.length > 60) this.coming.shift(); };
      this.gain = new GainNode(context, { gain: this.volume }); this.node.connect(this.gain).connect(context.destination);
      this.song = null;
      this.tell();
      this.node.port.postMessage({ t: 'play', on: true });
      this.enter('playing');
    } catch (error) { console.error(error); this.enter('failed'); }
  }

  play(): void { if (this.state !== 'playing') this.toggle(); }

  set(changes: unknown): void {
    this.sound = withChanges(this.sound, changes); this.tell(); this.changed();
    if (this.sound.isAutoHeadroomEnabled && !this.curve) void processor().then(made => { this.curve = made; this.tell(); }).catch(() => { /* Without it the limiter still holds the peaks. */ });
  }
  separate(separation: Separation): void { this.separation = separation; this.tell(); this.changed(); }
  /** Everything off, whatever is set. */
  compare(on: boolean): void { if (on !== this.isComparing) { this.isComparing = on; this.tell(); } }

  private tell() {
    const heard = this.isComparing ? untouched() : this.sound, separation = this.isComparing ? APART.off : this.separation, headroom = heard.isEnabled && heard.isAutoHeadroomEnabled && this.curve ? this.curve.headroom(heard) : 0;
    this.node?.port.postMessage({ t: 'sound', vector: vector(heard, headroom), separation, isUntouched: isUntouched(heard) && separation[0] === 0 });
  }

  /** 0...1, after everything that is measured. */
  setVolume(volume: number): void {
    if (!Number.isFinite(volume)) return;
    this.volume = Math.min(Math.max(volume, 0), 1); this.gain?.gain.setTargetAtTime(this.volume, this.context!.currentTime, 0.015); this.changed();
  }
  get loudness(): number { return this.volume; }

  /** To a place, 0...1. */
  seek(place: number): void {
    if (!Number.isFinite(place)) return;
    this.sought = { place: Math.min(Math.max(place, 0), 1) % 1, count: this.sought.count + 1 };
    this.node?.port.postMessage({ t: 'seek', ...this.sought }); this.changed();
  }
  /** 0...1: where the listener is, or where they have just asked to be. */
  get place(): number { const moment = this.now(); return moment && moment.seeks >= this.sought.count ? moment.place : this.sought.place; }

  /** What the listener hears at this moment: wireless headphones play it a quarter of a second after the measuring. */
  now(): Moment | null {
    const context = this.context;
    if (!context || !this.coming.length) return null;
    const heard = context.currentTime - (context.outputLatency || 0);
    while (this.coming.length > 1 && this.coming[1]!.time <= heard) this.coming.shift();
    return this.coming[0]!;
  }
}
