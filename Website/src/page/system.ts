import type { Platform } from './releases.ts';

/** What the visitor sits in front of; null when it is none of the four or cannot be told. */
export function systemOf(agent: string, touchPoints: number): Platform | null {
  if (/Windows Phone|CrOS|Tizen|Web0S/i.test(agent)) return null;
  if (/iPhone|iPod/.test(agent)) return 'ios';
  if (/Android/i.test(agent)) return 'android';
  if (/iPad/.test(agent)) return null;
  // An iPad says it is a Mac, but no Mac has a touch screen.
  if (/Macintosh/.test(agent)) return touchPoints > 1 ? null : 'mac';
  if (/Windows NT/.test(agent)) return 'windows';
  return null;
}
