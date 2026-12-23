/** Which of `count` states shows when a box of `height`, its top at `top`, has moved past a screen: each gets the same stretch of the way. */
export const stateAt = (top: number, height: number, screen: number, count: number): number =>
  Math.min(Math.max(Math.floor(-top / Math.max(height - screen, 1) * count), 0), count - 1);

/** The app stays where it is while the page scrolls, and changes its state. Without JavaScript or movement the states lie one under the other (site.css). */
export function tour(section: HTMLElement, onChange: () => void): void {
  const states = [...section.querySelectorAll<HTMLElement>('[data-state-of-app]')]; let shown = 0;
  const follow = () => {
    const { top, height } = section.getBoundingClientRect(), next = stateAt(top, height, innerHeight, states.length); if (next === shown) return;
    shown = next; states.forEach((state, i) => state.classList.toggle('is-on', i === next)); onChange();
  };
  addEventListener('scroll', follow, { passive: true }); addEventListener('resize', follow); follow();
  // Somebody who comes to a state's button by keyboard gets to see that state.
  states.forEach((state, i) => state.addEventListener('focusin', () => { const { top, height } = section.getBoundingClientRect(); if (i !== shown) scrollTo({ top: scrollY + top + (height - innerHeight) * (i + 0.5) / states.length }); }));
}
