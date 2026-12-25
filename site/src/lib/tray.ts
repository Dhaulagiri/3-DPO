/**
 * The parts tray. Its measurements are the only description of it: the flat
 * drawing, the 3D part, the names of its faces and what a screen reader hears
 * all come from here. All lengths are millimetres.
 */
import type { Vec3 } from './camera.ts';
import type { Face, Solid } from './solid.ts';
import { fromMm, spokenLength, spokenSize, toMm, type Units } from './units.ts';

export type Tray = {
  length: number;
  width: number;
  height: number;
  wall: number;
  divider: number;
  floor: number;
  radius: number;
  compartments: number;
};
export type Measurement = keyof Tray;

/** What was asked for: 4 × 2.5 × 1 in, with three compartments. */
export const startingTray: Tray = {
  length: toMm(4, 'in'),
  width: toMm(2.5, 'in'),
  height: toMm(1, 'in'),
  wall: toMm(0.08, 'in'),
  divider: toMm(0.08, 'in'),
  floor: toMm(0.08, 'in'),
  radius: toMm(0.16, 'in'),
  compartments: 3,
};

type Range = { min: number; max: number; step: number };
type Limits = { label: string } & Record<Units, Range>;

const thickness = (min: number) => ({
  in: { min, max: 0.16, step: 0.01 },
  // The metric ends lie just inside the inch ones.
  mm: { min: Math.ceil(min * 254) / 10, max: 4, step: 0.1 },
});

/**
 * How far each measurement goes. The ends are chosen so that any combination is
 * a tray that prints: walls thick enough for the nozzle, a quarter of an inch
 * or so in the narrowest compartment, and a floor well below the rim. The
 * corner radius has one more limit, which depends on the wall.
 */
export const measurements: Record<Measurement, Limits> = {
  length: {
    label: 'Length',
    in: { min: 2.5, max: 6, step: 0.05 },
    mm: { min: 64, max: 152, step: 1 },
  },
  width: {
    label: 'Width',
    in: { min: 1.5, max: 4, step: 0.05 },
    mm: { min: 39, max: 101, step: 1 },
  },
  height: {
    label: 'Height',
    in: { min: 0.5, max: 2, step: 0.05 },
    mm: { min: 13, max: 50, step: 1 },
  },
  wall: { label: 'Wall', ...thickness(0.05) },
  divider: { label: 'Divider', ...thickness(0.05) },
  floor: { label: 'Floor', ...thickness(0.04) },
  radius: {
    label: 'Corner radius',
    in: { min: 0.04, max: 0.45, step: 0.01 },
    mm: { min: 1.1, max: 11.4, step: 0.1 },
  },
  compartments: {
    label: 'Compartments',
    in: { min: 1, max: 6, step: 1 },
    mm: { min: 1, max: 6, step: 1 },
  },
};
export const measurementNames = Object.keys(measurements) as Measurement[];

/** What must be left of a corner where the square compartment comes nearest to
    the rounded outside: two lines of plastic from a 0.4 mm nozzle, and a bit. */
const LEAST_CORNER = 1;

/** What is left of that corner. */
export const cornerThickness = ({ radius, wall }: Tray) =>
  radius - Math.SQRT2 * (radius - wall);

/** A measurement's range in the units of its slider, for the tray as it is. */
export function rangeOf(name: Measurement, tray: Tray, units: Units): Range {
  const range = measurements[name][units];
  if (name !== 'radius') return range;
  const most = fromMm(
    (Math.SQRT2 * tray.wall - LEAST_CORNER) / (Math.SQRT2 - 1),
    units,
  );
  const steps = Math.floor(Math.min(most, range.max) / range.step + 1e-6);
  return { ...range, max: Number((steps * range.step).toFixed(4)) };
}

/** The tray with one measurement changed, given in the units of its slider, and
    the corners made tighter if the walls no longer allow for them. */
export function withMeasurement(
  tray: Tray,
  name: Measurement,
  value: number,
  units: Units,
): Tray {
  const { min, max } = rangeOf(name, tray, units);
  const kept = Math.min(Math.max(value, min), max);
  const changed = {
    ...tray,
    [name]: name === 'compartments' ? Math.round(kept) : toMm(kept, units),
  };
  const roundest = toMm(rangeOf('radius', changed, units).max, units);
  if (changed.radius > roundest) changed.radius = roundest;
  return changed;
}

export const isStartingTray = (tray: Tray) =>
  measurementNames.every(
    (name) => Math.abs(tray[name] - startingTray[name]) < 1e-6,
  );

export const sizeOf = ({ length, width, height }: Tray) =>
  [length, width, height] as const;

export function describeTray(tray: Tray, units: Units): string {
  const { compartments: n, wall, divider, floor, radius } = tray;
  const thick = (mm: number) => spokenLength(mm, units);
  return (
    `A parts tray, ${spokenSize(sizeOf(tray), units)}, with ${n} ${n === 1 ? 'compartment' : 'compartments'}. ` +
    `Its walls are ${thick(wall)} thick, ${n > 1 ? `its dividers ${thick(divider)}, ` : ''}its floor ${thick(floor)}, ` +
    `and its corners have a radius of ${thick(radius)}.`
  );
}

/** Where each compartment starts and ends along the tray's length. */
export function compartmentsOf(tray: Tray): [low: number, high: number][] {
  const { length, wall, divider, compartments: n } = tray;
  const inside = (length - 2 * wall - (n - 1) * divider) / n;
  return Array.from({ length: n }, (_, i) => {
    const low = -length / 2 + wall + i * (inside + divider);
    return [low, low + inside];
  });
}

const ARC_STEPS = 12;
type Flat = [x: number, y: number];

/** The four rounded corners seen from above, anticlockwise from the front left,
    each as the points along its arc. */
export function cornerArcs({ length, width, radius }: Tray): Flat[][] {
  const x = length / 2 - radius;
  const y = width / 2 - radius;
  const middles: Flat[] = [
    [-x, -y],
    [x, -y],
    [x, y],
    [-x, y],
  ];
  return middles.map(([cx, cy], corner) =>
    Array.from({ length: ARC_STEPS + 1 }, (_, i) => {
      const angle = Math.PI * (1 + corner / 2 + i / ARC_STEPS / 2);
      return [cx + radius * Math.cos(angle), cy + radius * Math.sin(angle)];
    }),
  );
}

/** Which measurements move a wall that stands across the length, found as the
    app finds them: by nudging each and seeing whether the wall moves. */
function movesWall(tray: Tray, compartment: number, end: 0 | 1): Measurement[] {
  const at = compartmentsOf(tray)[compartment][end];
  return (['length', 'wall', 'divider'] as const).filter((name) => {
    const nudged = { ...tray, [name]: tray[name] + 0.1 };
    return Math.abs(compartmentsOf(nudged)[compartment][end] - at) > 1e-6;
  });
}

type FaceWords = Omit<Face, 'start' | 'count'>;

/** What there is to say about each face, without its triangles. */
function trayFaces(tray: Tray): FaceWords[] {
  const { length, width, height, wall, floor, radius } = tray;
  const compartments = compartmentsOf(tray);
  const inner = width - 2 * wall;
  const inside = compartments[0][1] - compartments[0][0];
  const outline = length * width - (4 - Math.PI) * radius ** 2;
  const side = (
    facing: string,
    area: number,
    changedBy: Measurement[],
  ): FaceWords => ({
    id: facing.replace('the ', ''),
    kind: 'plane',
    facing,
    area,
    changedBy,
  });

  return [
    side('the front', (length - 2 * radius) * height, ['width']),
    side('the right', (width - 2 * radius) * height, ['length']),
    side('the back', (length - 2 * radius) * height, ['width']),
    side('the left', (width - 2 * radius) * height, ['length']),
    ...['front-left', 'front-right', 'back-right', 'back-left'].map(
      (id): FaceWords => ({
        id,
        kind: 'cylinder',
        diameter: 2 * radius,
        area: (Math.PI / 2) * radius * height,
        changedBy: ['length', 'width', 'height', 'radius'],
      }),
    ),
    side('up', outline - compartments.length * inside * inner, ['height']),
    side('down', outline, []),
    ...compartments.flatMap((_, i) => {
      const place = `in compartment ${i + 1}`;
      const depth = height - floor;
      const wallFace = (facing: string, area: number, by: Measurement[]) => ({
        ...side(facing, area, by),
        id: `${i + 1}-${facing.replace('the ', '')}`,
        place,
      });
      return [
        wallFace('up', inside * inner, ['floor']),
        wallFace('the front', inside * depth, ['width', 'wall']),
        wallFace('the back', inside * depth, ['width', 'wall']),
        wallFace('the right', inner * depth, movesWall(tray, i, 0)),
        wallFace('the left', inner * depth, movesWall(tray, i, 1)),
      ];
    }),
  ];
}

/** The tray as triangles and edges. */
export function buildTray(tray: Tray): Solid {
  const { length, width, height: h, wall, floor } = tray;
  const compartments = compartmentsOf(tray);
  const arcs = cornerArcs(tray);
  const [low, high] = [-width / 2 + wall, width / 2 - wall];

  const positions: number[] = [];
  const normals: number[] = [];
  const ends: number[] = [];
  const edges: number[] = [];
  const triangles = new Map<string, { start: number; count: number }>();

  /** Fans of corners, each fan a convex piece of one face. */
  function face(
    id: string,
    fans: Vec3[][],
    normal: Vec3 | ((p: Vec3) => Vec3),
    within: [number, number] = [0, 0],
  ) {
    const start = positions.length / 3;
    for (const fan of fans) {
      for (let i = 1; i < fan.length - 1; i++) {
        for (const p of [fan[0], fan[i], fan[i + 1]]) {
          positions.push(...p);
          normals.push(...(typeof normal === 'function' ? normal(p) : normal));
          ends.push(...within);
        }
      }
    }
    triangles.set(id, { start, count: positions.length / 3 - start });
  }
  const line = (...points: Vec3[]) => {
    for (let i = 1; i < points.length; i++)
      edges.push(...points[i - 1], ...points[i]);
  };
  const at = (z: number) => ([x, y]: Flat): Vec3 => [x, y, z];
  const upright = (a: Flat, b: Flat, bottom: number, top: number): Vec3[] => [
    at(bottom)(a),
    at(bottom)(b),
    at(top)(b),
    at(top)(a),
  ];

  // The outside: four sides, and the rounded corners between them.
  const last = ARC_STEPS;
  const sides: [string, Vec3][] = [
    ['front', [0, -1, 0]],
    ['right', [1, 0, 0]],
    ['back', [0, 1, 0]],
    ['left', [-1, 0, 0]],
  ];
  sides.forEach(([id, normal], i) => {
    const [a, b] = [arcs[i][last], arcs[(i + 1) % 4][0]];
    face(id, [upright(a, b, 0, h)], normal);
    for (const z of [0, h]) line(at(z)(a), at(z)(b));
  });
  ['front-left', 'front-right', 'back-right', 'back-left'].forEach((id, i) => {
    const arc = arcs[i];
    const middle: Flat = [
      Math.sign(arc[0][0]) * (length / 2 - tray.radius),
      Math.sign(arc[0][1]) * (width / 2 - tray.radius),
    ];
    face(
      id,
      arc.slice(1).map((point, k) => upright(arc[k], point, 0, h)),
      ([x, y]) => [
        (x - middle[0]) / tray.radius,
        (y - middle[1]) / tray.radius,
        0,
      ],
    );
    for (const z of [0, h]) line(...arc.map(at(z)));
    for (const p of [arc[0], arc[last]]) line(at(0)(p), at(h)(p));
  });

  // The rim: a strip along each side, a fan in each corner, and the dividers.
  const [first, final] = [compartments[0][0], compartments.at(-1)![1]];
  const across = compartments.flat();
  const inside: Flat[] = [
    [first, low],
    [final, low],
    [final, high],
    [first, high],
  ];
  const rim: Flat[][] = [
    ...arcs.map((arc, i) => [inside[i], ...arc]),
    [
      arcs[0][last],
      arcs[1][0],
      ...across.toReversed().map((x): Flat => [x, low]),
    ],
    [arcs[1][last], arcs[2][0], inside[2], inside[1]],
    [arcs[2][last], arcs[3][0], ...across.map((x): Flat => [x, high])],
    [arcs[3][last], arcs[0][0], inside[0], inside[3]],
    ...compartments.slice(1).map(([x], i): Flat[] => {
      const before = compartments[i][1];
      return [
        [before, low],
        [x, low],
        [x, high],
        [before, high],
      ];
    }),
  ];
  face('up', rim.map((piece) => piece.map(at(h))), [0, 0, 1]);
  face('down', [arcs.flat().map(at(0)).toReversed()], [0, 0, -1]);

  compartments.forEach(([x0, x1], i) => {
    const within: [number, number] = [x0, x1];
    const [a, b, c, d]: Flat[] = [
      [x0, low],
      [x1, low],
      [x1, high],
      [x0, high],
    ];
    const id = (facing: string) => `${i + 1}-${facing}`;
    face(id('up'), [[a, b, c, d].map(at(floor))], [0, 0, 1], within);
    face(id('front'), [upright(d, c, floor, h)], [0, -1, 0], within);
    face(id('back'), [upright(b, a, floor, h)], [0, 1, 0], within);
    face(id('right'), [upright(a, d, floor, h)], [1, 0, 0], within);
    face(id('left'), [upright(c, b, floor, h)], [-1, 0, 0], within);
    for (const z of [floor, h]) line(...[a, b, c, d, a].map(at(z)));
    for (const p of [a, b, c, d]) line(at(floor)(p), at(h)(p));
  });

  return {
    box: {
      low: [-length / 2, -width / 2, 0],
      high: [length / 2, width / 2, h],
    },
    positions: new Float32Array(positions),
    normals: new Float32Array(normals),
    edges: new Float32Array(edges),
    faces: trayFaces(tray).map((words) => ({
      ...words,
      ...triangles.get(words.id)!,
    })),
    hollows: { ends: new Float32Array(ends), y: [low, high], z: [floor, h] },
  };
}
