/**
 * The part's measurements drawn beside it, as a shop drawing has them: a line
 * for each side with its size in the middle, as the app does it. Returns SVG,
 * for the flat drawing and for the layer over the 3D view.
 */
import { axes, type Camera, type Point, type Vec3 } from './camera.ts';
import type { Box } from './solid.ts';
import { lengthText, type Units } from './units.ts';

const OFFSET = 20;
const TICK = 5;
const GAP = 5;
const TEXT_HEIGHT = 14;
/** Near enough for the semibold figures the labels are set in. */
const DIGIT_WIDTH = 7.8;
/** A side turned further away than this is too short on screen to read. */
const LEAST_SEEN = 0.35;

type Mark = { from: Point; to: Point; text: string; width: number };

/** The mark for the side along one axis, if it can be seen. Of the four edges
    that long, it lies beside the one furthest out: below the part for its
    length and width, to the right of it for its height. */
function markOf(
  axis: 0 | 1 | 2,
  { low, high }: Box,
  camera: Camera,
  project: (point: Vec3) => Point | undefined,
  units: Units,
): Mark | undefined {
  if (Math.sqrt(1 - axes(camera).back[axis] ** 2) < LEAST_SEEN) return;
  const [side, other] = [0, 1, 2].filter((i) => i !== axis);
  const text = lengthText(high[axis] - low[axis], units);
  const width = text.length * DIGIT_WIDTH;
  let best: Mark | undefined;
  let furthest = -Infinity;
  for (const a of [low[side], high[side]]) {
    for (const b of [low[other], high[other]]) {
      const end = (at: number) => {
        const point: Vec3 = [0, 0, 0];
        [point[axis], point[side], point[other]] = [at, a, b];
        return project(point);
      };
      const [from, to] = [end(low[axis]), end(high[axis])];
      if (!from || !to) continue;
      const length = Math.hypot(to.x - from.x, to.y - from.y);
      if (length < 16) continue;
      let x = -(to.y - from.y) / length;
      let y = (to.x - from.x) / length;
      if ((axis === 2 ? x : 0.2 * x + y) < 0) [x, y] = [-x, -y];
      const out = x * (from.x + to.x) + y * (from.y + to.y);
      if (out <= furthest) continue;
      furthest = out;
      // Far enough for the words to clear the part where the line is steep.
      const offset = Math.max(OFFSET, (Math.abs(x) * width) / 2 + 8);
      const beside = (p: Point) => ({ x: p.x + x * offset, y: p.y + y * offset });
      best = { from: beside(from), to: beside(to), text, width };
    }
  }
  return best;
}

const n = (value: number) => value.toFixed(1);

export function drawMarks(
  box: Box,
  camera: Camera,
  project: (point: Vec3) => Point | undefined,
  units: Units,
): string {
  let path = '';
  let labels = '';
  for (const axis of [0, 1, 2] as const) {
    const mark = markOf(axis, box, camera, project, units);
    if (!mark) continue;
    const { from, to, text, width } = mark;
    const length = Math.hypot(to.x - from.x, to.y - from.y);
    const x = (to.x - from.x) / length;
    const y = (to.y - from.y) / length;
    // How much of the line the words cover, going through their middle.
    const half = Math.min(
      (width / 2 + GAP) / Math.max(Math.abs(x), 1e-3),
      (TEXT_HEIGHT / 2 + 3) / Math.max(Math.abs(y), 1e-3),
    );
    const fits = length > 2 * half + 12;
    const run = fits ? length / 2 - half : length / 2;
    for (const [end, sign] of [
      [from, 1],
      [to, -1],
    ] as const) {
      path +=
        `M${n(end.x - y * TICK)} ${n(end.y + x * TICK)}L${n(end.x + y * TICK)} ${n(end.y - x * TICK)}` +
        `M${n(end.x)} ${n(end.y)}L${n(end.x + x * run * sign)} ${n(end.y + y * run * sign)}`;
    }
    // Too short a line to be broken has its words beside it.
    const beside = fits ? 0 : width / 2 + 10;
    labels += `<text x="${n((from.x + to.x) / 2 + beside)}" y="${n((from.y + to.y) / 2 + 5)}">${text}</text>`;
  }
  return `<path class="mark" d="${path}"/>${labels}`;
}
