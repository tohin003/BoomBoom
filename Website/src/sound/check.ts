import type { Player } from './player.ts';
import { isUntouched } from './settings.ts';

const count = new Intl.NumberFormat('en-GB');
/** What was found, and that something is on when it is: the comparison itself runs with everything off. */
export function verdict(found: { compared: number; changed: number } | null, { sound, separation }: Pick<Player, 'sound' | 'separation'>): string {
  if (!found) return 'It could not finish here. Try once more.';
  const on = [separation[0] ? 'Speaker separation' : '', isUntouched(sound) ? '' : 'Your sound setting'].filter(Boolean).join(' and '), many = on.includes(' and ');
  const result = `${count.format(found.compared)} samples compared in your browser. ${found.changed ? count.format(found.changed) : 'None'} changed.`;
  return on ? `${on.replace(' and Your', ' and your')} ${many ? 'are' : 'is'} on, and ${many ? 'they change' : 'that changes'} the song, on purpose. With everything off for a moment: ${result}` : result;
}

/** Two seconds of the song. */
const ENOUGH = 96000;
const later = () => new Promise<void>(done => setTimeout(done, 100));

/** Lets the song run with everything off until enough of it has been compared, bit for bit, with what went in. Nobody asked for
 *  sound, so a song that was not playing runs without any; afterwards all is as it was. Null: it never got there. */
export async function checkBits(player: Pick<Player, 'state' | 'loudness' | 'play' | 'pause' | 'setVolume' | 'compare' | 'now'>, wait = later): Promise<{ compared: number; changed: number } | null> {
  const wasPlaying = player.state === 'playing', volume = player.loudness;
  player.compare(true); if (!wasPlaying) { player.setVolume(0); player.play(); }
  // What was measured before the switch is still on its way.
  await wait(); await wait(); await wait();
  let found = null;
  for (let i = 0; i < 120 && !found && (player.state === 'playing' || player.state === 'warming'); i++) {
    const moment = player.now(); if (player.state === 'playing' && moment && moment.compared >= ENOUGH) found = { compared: moment.compared, changed: moment.changed }; else await wait();
  }
  player.compare(false);
  // The fade first, then the volume, unless the listener has set one since.
  if (!wasPlaying) { player.pause(); await wait(); if (player.loudness === 0) player.setVolume(volume); }
  return found;
}
