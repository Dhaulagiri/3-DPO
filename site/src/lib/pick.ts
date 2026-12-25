/** Which face is under a point of the view: the nearest triangle along the line
    of sight through it. A part here has a few thousand at most, so they are
    simply all tried. */
import {
  axes,
  cross,
  direction,
  dot,
  minus,
  type Camera,
  type Lens,
  type Point,
  type Vec3,
} from './camera.ts';
import type { Face, Solid } from './solid.ts';

export function pick(
  { positions, faces }: Solid,
  camera: Camera,
  lens: Lens,
  at: Point,
): Face | undefined {
  const { eye } = axes(camera);
  const towards = direction(camera, lens, at);
  const point = (i: number): Vec3 => [
    positions[3 * i],
    positions[3 * i + 1],
    positions[3 * i + 2],
  ];
  let nearest = Infinity;
  let found: Face | undefined;
  for (const face of faces) {
    for (let i = face.start; i < face.start + face.count; i += 3) {
      const a = point(i);
      const ab = minus(point(i + 1), a);
      const ac = minus(point(i + 2), a);
      const p = cross(towards, ac);
      const scale = dot(ab, p);
      // Only from the front, as the back of a face is inside the part.
      if (scale < 1e-9) continue;
      const from = minus(eye, a);
      const u = dot(from, p) / scale;
      if (u < 0 || u > 1) continue;
      const q = cross(from, ab);
      const v = dot(towards, q) / scale;
      if (v < 0 || u + v > 1) continue;
      const distance = dot(ac, q) / scale;
      if (distance > 0 && distance < nearest) [nearest, found] = [distance, face];
    }
  }
  return found;
}
