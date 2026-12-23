/** The silent films: they play while they are on the screen, stop with the button, and wait for it when somebody wants
 *  less movement or fewer bytes. In the tour only the state that shows plays: call what this returns when it changes. */
export function films(isCalm: boolean, root: ParentNode = document): () => void {
  const all: (() => void)[] = [];
  for (const box of root.querySelectorAll<HTMLElement>('[data-film]')) {
    const video = box.querySelector('video')!, button = box.querySelector<HTMLButtonElement>('[data-film-button]')!, what = video.getAttribute('aria-label')!;
    let isWanted = !isCalm, isSeen = false;
    const follow = () => { if (isWanted && isSeen && !box.closest('.state:not(.is-on)')) void video.play().catch(() => { isWanted = false; show(); }); else video.pause(); show(); };
    const show = () => { button.toggleAttribute('data-on', isWanted); button.setAttribute('aria-label', `${isWanted ? 'Pause' : 'Play'} the film: ${what}`); };
    video.muted = true; button.hidden = false;
    button.addEventListener('click', () => { isWanted = !isWanted; follow(); });
    // Without the film its picture stays, and the button goes.
    video.addEventListener('error', () => { video.hidden = button.hidden = true; });
    video.addEventListener('playing', () => box.classList.add('is-on'));
    new IntersectionObserver(([entry]) => { isSeen = entry!.isIntersecting; follow(); }, { threshold: 0.25 }).observe(box);
    all.push(follow);
  }
  return () => { for (const follow of all) follow(); };
}
