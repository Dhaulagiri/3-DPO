/** The ruled ground under the part, so that the grid is a ruler. */
import type { Vec3 } from './camera.ts';
import type { Box } from './solid.ts';

export type Line = [Vec3, Vec3];

/** Squares of `step`, reaching at least two of `around` beyond the part. */
export function grid({ low, high }: Box, step: number, around = step): Line[] {
  const from = [0, 1].map((i) => (Math.floor(low[i] / around) - 2) * around);
  const to = [0, 1].map((i) => (Math.ceil(high[i] / around) + 2) * around);
  const lines: Line[] = [];
  for (let x = from[0]; x <= to[0] + 0.01; x += step)
    lines.push([[x, from[1], 0], [x, to[1], 0]]);
  for (let y = from[1]; y <= to[1] + 0.01; y += step)
    lines.push([[from[0], y, 0], [to[0], y, 0]]);
  return lines;
}

/** Quarters of an inch, halves of a centimetre. */
export const fineStep = (step: number) => step / (step > 20 ? 4 : 2);
