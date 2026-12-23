// The release file is read twice: when the page is built, and again in the visitor's browser. Whatever does not fit the
// contract counts as "not released": a dead or foreign link must never reach a button.

export const PLATFORMS = ['mac', 'windows', 'android', 'ios'] as const;
export type Platform = typeof PLATFORMS[number];
export interface Release { version: string; build: number; date: string; url: string; sha256?: string; size?: number; notes: string[] }
export type Releases = Partial<Record<Platform, Release>>;

const HOSTS = ['github.com', 'getboomboom.vercel.app'];

function isOurs(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  try { const url = new URL(value); return url.protocol === 'https:' && HOSTS.includes(url.host) && !url.username && !url.password; } catch { return false; }
}

function readOne(value: unknown, platform: Platform): Release | undefined {
  if (!value || typeof value !== 'object') return undefined;
  const { version, build, date, url, sha256, size, notes } = value as Record<string, unknown>;
  if (typeof version !== 'string' || !/^\d{1,4}(\.\d{1,4}){0,3}$/.test(version)) return undefined;
  if (!Number.isSafeInteger(build) || (build as number) < 1 || !isOurs(url)) return undefined;
  if (typeof date !== 'string' || !/^\d{4}-\d\d-\d\d$/.test(date) || Number.isNaN(Date.parse(date))) return undefined;
  const release: Release = { version, build: build as number, date, url, notes: Array.isArray(notes) ? notes.filter(note => typeof note === 'string').slice(0, 12) : [] };
  // The iPhone app is built from its source on the listener's own Mac: there is no file to weigh or to check.
  if (platform === 'ios') return release;
  if (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/i.test(sha256) || !Number.isSafeInteger(size) || (size as number) < 1) return undefined;
  return { ...release, sha256: sha256.toLowerCase(), size: size as number };
}

export function readReleases(value: unknown): Releases {
  const all: Releases = {};
  if (value && typeof value === 'object') for (const platform of PLATFORMS) {
    const release = readOne((value as Record<string, unknown>)[platform], platform);
    if (release) all[platform] = release;
  }
  return all;
}

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
export const longDate = (date: string) => { const [year, month, day] = date.split('-').map(Number); return `${day} ${MONTHS[month! - 1]} ${year}`; };
export const megabytes = (bytes: number) => { const mb = bytes / 1e6; return `${mb < 10 ? mb.toFixed(1) : Math.round(mb)} MB`; };
/** "Version 1.1, 8.1 MB, 23 December 2026" */
export const facts = (release: Release) => [`Version ${release.version}`, ...(release.size ? [megabytes(release.size)] : []), longDate(release.date)].join(', ');
