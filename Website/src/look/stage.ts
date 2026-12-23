/** The systems the app in the frame can look like. */
export const SYSTEMS = ['mac', 'windows', 'iphone', 'android'] as const;
export type System = (typeof SYSTEMS)[number];
export const address = (as: System, isFull = false) => `/replica/index.html?as=${as}${isFull ? '&full=1' : ''}`;
/** The frame may say one thing: that it wants to close. */
export const asksToClose = (event: Pick<MessageEvent, 'origin' | 'source' | 'data'>, origin: string, frame: Window | null | undefined) =>
  event.origin === origin && !!frame && event.source === frame && (event.data as { boom?: unknown } | null)?.boom === 'close';
const NAMES: Record<System, string> = { mac: 'Mac', windows: 'Windows', iphone: 'iPhone', android: 'Android' };
/** The narrowest window the computer's app is shown in; on a smaller screen it is scaled down. */
const NARROWEST = 1000;

/** Where the frame is: nowhere yet, on the drawn screen, or over the whole page. */
type Where = 'away' | 'stage' | 'full';

export class Stage {
  private where: Where = 'away'; private frame: HTMLIFrameElement | null = null;
  private box: HTMLElement; private app: HTMLElement; private dialog: HTMLDialogElement; private buttons: HTMLButtonElement[];

  /** `letGo`: the frame is gone, forget what it asked for. */
  constructor(section: HTMLElement, private as: System, private letGo: () => void) {
    const find = <T extends HTMLElement>(selector: string) => section.querySelector<T>(selector)!;
    this.box = find('[data-stage]'); this.app = find('[data-stage-app]'); this.dialog = find('[data-full-dialog]'); this.buttons = [...section.querySelectorAll<HTMLButtonElement>('[data-as]')];
    for (const button of this.buttons) button.addEventListener('click', () => { this.as = button.dataset.as as System; this.enter(this.where); });
    find('[data-full]').addEventListener('click', () => { history.pushState({ isFull: true }, ''); this.enter('full'); });
    find('[data-full-close]').addEventListener('click', () => this.close());
    // Escape, the button, the frame's own wish and the browser's way back all end in the same place: one step back.
    this.dialog.addEventListener('cancel', event => { event.preventDefault(); this.close(); });
    addEventListener('popstate', () => { if (this.where === 'full') this.enter('stage'); });
    addEventListener('message', event => { if (this.where === 'full' && asksToClose(event, location.origin, this.frame?.contentWindow)) this.close(); });
    if (history.state?.isFull) history.replaceState(null, '');
    new ResizeObserver(() => this.fit()).observe(this.app);
    new IntersectionObserver(([entry], watch) => { if (!entry!.isIntersecting) return; watch.disconnect(); if (this.where === 'away') this.enter('stage'); }, { rootMargin: '500px' }).observe(this.box);
    this.show();
  }

  private close() { if (this.where === 'full') history.back(); }

  private enter(where: Where) {
    this.where = where; this.show();
    this.frame?.remove(); this.frame = null; this.letGo(); this.app.classList.remove('is-ready'); this.dialog.classList.remove('is-ready');
    if (where === 'full' && !this.dialog.open) this.dialog.showModal();
    if (where !== 'full' && this.dialog.open) this.dialog.close();
    if (where === 'away') return;
    // A new frame each time: a new address in an old one would be a step in the browser's history.
    const frame = this.frame = document.createElement('iframe');
    frame.title = `BoomBoom for ${NAMES[this.as]}, to try`; frame.src = address(this.as, where === 'full');
    frame.addEventListener('load', () => {
      this.app.classList.add('is-ready');
      // From here the app shows its own way out. Until then Escape and "Close" are this page's, so it keeps the keyboard.
      if (where === 'full') { this.dialog.classList.add('is-ready'); frame.focus(); }
      // Keys pressed inside a frame stay there.
      frame.contentWindow?.addEventListener('keydown', event => { if (event.key === 'Escape' && !event.defaultPrevented && where === 'full') this.close(); });
    });
    (where === 'full' ? this.dialog.querySelector('[data-full-app]')! : this.app).append(frame);
    this.fit();
  }

  private show() {
    this.box.dataset.stage = this.as;
    for (const button of this.buttons) button.setAttribute('aria-pressed', `${button.dataset.as === this.as}`);
  }

  /** A computer's window keeps at least its narrowest width and is made smaller as a whole. */
  private fit() {
    const width = this.app.clientWidth, isPhone = this.as === 'iphone' || this.as === 'android', scale = isPhone || !width ? 1 : Math.min(width / NARROWEST, 1);
    this.app.style.setProperty('--scale', `${scale}`);
  }
}
