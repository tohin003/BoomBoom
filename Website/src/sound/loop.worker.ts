import { renderLoop } from './loop.ts';

self.onmessage = ({ data }: MessageEvent<number>) => {
  const song = renderLoop(data);
  (self as unknown as { postMessage(message: unknown, transfer: Transferable[]): void }).postMessage(song, [song.left.buffer, song.right.buffer]);
};
