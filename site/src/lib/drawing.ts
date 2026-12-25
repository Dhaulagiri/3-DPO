/**
 * The tray as a flat SVG drawing, from the same measurements and through the
 * same camera as the 3D view. The page has it from the start, so there is a
 * tray to look at without JavaScript, without WebGL, and until the 3D view has
 * drawn its first picture in the same place.
 */
import {
  axes,
  cornerView,
  dot,
  minus,
  projector,
  type Lens,
  type Vec3,
} from './camera.ts';
import { grid } from './ground.ts';
import { drawMarks } from './marks.ts';
import { compartmentsOf, cornerArcs, type Tray } from './tray.ts';
import { gridSpacing, type Units } from './units.ts';

export const drawingLens: Lens = {
  width: 720,
  height: 600,
  top: 64,
  right: 72,
  bottom: 136,
  left: 48,
};

export function drawTray(tray: Tray, units: Units): string {
  const { length, width, height: h, wall, floor } = tray;
  const box = {
    low: [-length / 2, -width / 2, 0] as Vec3,
    high: [length / 2, width / 2, h] as Vec3,
  };
  const camera = cornerView(box, drawingLens);
  const project = projector(camera, drawingLens);
  const { eye } = axes(camera);

  const at = (point: Vec3) => {
    const { x, y } = project(point)!;
    return `${x.toFixed(1)} ${y.toFixed(1)}`;
  };
  const outline = (points: Vec3[]) => `M${points.map(at).join('L')}Z`;
  const shape = (name: string, ...outlines: Vec3[][]) =>
    `<path class="${name}" d="${outlines.map(outline).join('')}"/>`;
  const upright = (points: [number, number][], from: number, to: number) => [
    ...points.map(([x, y]): Vec3 => [x, y, from]),
    ...points.toReversed().map(([x, y]): Vec3 => [x, y, to]),
  ];

  const ground = grid(box, gridSpacing[units])
    .map(([a, b]) => `M${at(a)}L${at(b)}`)
    .join('');

  const arcs = cornerArcs(tray);
  // Of each rounded corner, the piece that faces the eye.
  const seen = arcs.map((arc, i) => {
    const middle: Vec3 = [
      (i === 0 || i === 3 ? -1 : 1) * (length / 2 - tray.radius),
      (i < 2 ? -1 : 1) * (width / 2 - tray.radius),
      0,
    ];
    return arc.filter((point) => {
      const p: Vec3 = [...point, 0];
      return dot(minus(p, middle), minus(eye, p)) > 0;
    });
  });
  const parts = [
    ...seen
      .filter((arc) => arc.length > 1)
      .map((arc) => shape('round', upright(arc, 0, h))),
    shape('front', upright([arcs[0].at(-1)!, arcs[1][0]], 0, h)),
    shape('side', upright([arcs[1].at(-1)!, arcs[2][0]], 0, h)),
  ];

  const [low, high] = [-width / 2 + wall, width / 2 - wall];
  const openings = compartmentsOf(tray).map(([x0, x1]) => [
    [x0, low],
    [x1, low],
    [x1, high],
    [x0, high],
  ]);
  const flat = (points: number[][], z: number) =>
    points.map(([x, y]): Vec3 => [x, y, z]);
  // Looking down into a compartment you can only see its floor and the two far
  // walls, so each is drawn whole and clipped to the opening.
  openings.forEach((opening, i) => {
    const [a, , c, d] = opening as [number, number][];
    parts.push(
      `<clipPath id="opening-${i}"><path d="${outline(flat(opening, h))}"/></clipPath>`,
      `<g clip-path="url(#opening-${i})">`,
      shape('floor', flat(opening, floor)),
      shape('inner-front', upright([d, c], floor, h)),
      shape('inner-side', upright([a, d], floor, h)),
      '</g>',
    );
  });
  parts.push(
    shape(
      'rim',
      flat(arcs.flat(), h),
      ...openings.map((opening) => flat(opening, h)),
    ),
  );

  return (
    `<path class="ground" d="${ground}"/>` +
    parts.join('') +
    drawMarks(box, camera, project, units)
  );
}
