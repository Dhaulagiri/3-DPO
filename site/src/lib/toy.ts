/**
 * The toys, from `designs/horned-dinosaur` and `designs/bumblebee`. The tray is
 * simple enough to work out on the page; these are not, so the page carries
 * real builds of them, written by `scripts/export_toys.py`, which also
 * describes the files. A size that was not built is not offered.
 */
import type { Box, Face, Solid } from './solid.ts';
import type { Angles, Vec3 } from './camera.ts';
import { lengthNumber, spokenLength, spokenSize, type Units } from './units.ts';

type Measurement = { name: string; label: string; value: number; isCount?: boolean };
export type Toy = {
  /** Its design's parameters, known before a build of it is fetched. */
  measurements: Measurement[];
  /** The one parameter with builds to choose from. The page starts with `start`,
      which is the design as it stands. */
  choice: { name: string; values: readonly number[]; start: number };
  /** Millimetres, of the design as it stands. */
  size: Vec3;
  /** Where it is first seen from, if its face is hidden from the usual corner. */
  from?: Angles;
  describe(size: Vec3, chosen: number, units: Units): string;
};

export type ToyName = 'dinosaur' | 'bee';

export const toys: Record<ToyName, Toy> = {
  dinosaur: {
    measurements: [
      { name: 'BODY_WIDTH', label: 'Body width', value: 40 },
      { name: 'HEAD_WIDTH', label: 'Head width', value: 32 },
      { name: 'FRILL_WIDTH', label: 'Frill width', value: 42 },
      { name: 'FRILL_THICKNESS', label: 'Frill thickness', value: 6 },
      { name: 'HORN_LENGTH', label: 'Horn length', value: 12 },
      { name: 'HORN_WIDTH', label: 'Horn width', value: 8 },
      { name: 'TAIL_LENGTH', label: 'Tail length', value: 12 },
      { name: 'PAW_WIDTH', label: 'Paw width', value: 13 },
      { name: 'EYE_WIDTH', label: 'Eye width', value: 10 },
    ],
    choice: { name: 'HORN_LENGTH', values: [8, 12, 16], start: 12 },
    size: [43, 68, 43.61],
    describe: (size, horns, units) =>
      `A chubby dinosaur lying on its belly, ${spokenSize(size, units)}, with a smile, a scalloped frill, ` +
      `a short tail and three blunt horns, the long two ${spokenLength(horns, units)}.`,
  },
  bee: {
    measurements: [
      { name: 'HEIGHT', label: 'Height', value: 60 },
      { name: 'BODY_WIDTH', label: 'Body width', value: 39 },
      { name: 'STRIPES', label: 'Stripes', value: 3, isCount: true },
      { name: 'WING_HEIGHT', label: 'Wing height', value: 13.6 },
      { name: 'EYE_WIDTH', label: 'Eye width', value: 3.6 },
    ],
    choice: { name: 'STRIPES', values: [2, 3, 4], start: 3 },
    size: [46.7, 42.21, 60],
    from: { azimuth: -1.25, elevation: 0.25 },
    describe: (size, stripes, units) =>
      `A chubby bumblebee sitting upright, ${spokenSize(size, units)}, with ${stripes} black and yellow stripes, ` +
      `a cream collar and wings, a yellow head with black eyes and a smile, and two short feelers.`,
  },
};

export const toyLabel = (toy: ToyName, name: string) =>
  toys[toy].measurements.find((each) => each.name === name)!.label;

/** The chosen measurement, as its row and a screen reader say it. */
export const choiceText = (toy: ToyName, chosen: number, units: Units) =>
  isCounted(toy) ? String(chosen) : lengthNumber(chosen, units);
export const spokenChoice = (toy: ToyName, chosen: number, units: Units) =>
  isCounted(toy) ? String(chosen) : spokenLength(chosen, units);
const isCounted = (toy: ToyName) =>
  toys[toy].measurements.some(({ name, isCount }) => isCount && name === toys[toy].choice.name);

export const sizeOfBox = ({ low, high }: Box) => high.map((end, i) => end - low[i]) as Vec3;

type Header = {
  low: Vec3;
  high: Vec3;
  volume: number;
  corners: number;
  triangles: number;
  /** Empty for a part in one filament. */
  bodies: { label: string; color: Vec3 }[];
  parameters: { name: string; label: string; value: number }[];
  faces: (Omit<Face, 'id' | 'start' | 'count' | 'color'> & { body?: number; triangles: number })[];
  edges: number[];
};

const STEPS_PER_MM = 100;

/** Reads an unzipped file. The layout is described in `scripts/export_toys.py`. */
export function readToy(data: ArrayBuffer): Solid & { header: Header } {
  const jsonLength = new DataView(data).getUint32(0, true);
  const header: Header = JSON.parse(
    new TextDecoder().decode(new Uint8Array(data, 4, jsonLength)),
  );
  const bytes = new Uint8Array(data, 4 + jsonLength);
  let at = 0;
  /** Rows of three from three columns of steps, `width` bytes to a number. */
  function rows(count: number, width: 1 | 2, isSigned = true) {
    const total = count * 3;
    const values = isSigned ? new Int16Array(total) : new Uint16Array(total);
    for (let column = 0; column < 3; column++) {
      let value = 0;
      for (let row = 0; row < count; row++) {
        const i = at + column * count + row;
        value += bytes[i] + (width === 2 ? bytes[i + total] << 8 : 0);
        // The normals wrap round at a byte, everything else at two.
        if (width === 1) value = (value << 24) >> 24;
        values[row * 3 + column] = value;
      }
    }
    at += total * width;
    return values;
  }
  const points = rows(header.corners, 2);
  const triangles = rows(header.triangles, 2, false);
  const edgePoints = rows(header.edges.reduce((sum, count) => sum + count, 0), 2);
  const directions = rows(header.corners, 1);

  const positions = new Float32Array(triangles.length * 3);
  const normals = new Float32Array(triangles.length * 3);
  triangles.forEach((corner, i) => {
    for (let axis = 0; axis < 3; axis++) {
      positions[i * 3 + axis] = points[corner * 3 + axis] / STEPS_PER_MM;
      normals[i * 3 + axis] = directions[corner * 3 + axis] / 127;
    }
  });

  const edges: number[] = [];
  let first = 0;
  for (const count of header.edges) {
    for (let i = first; i < first + count - 1; i++)
      for (let k = 0; k < 6; k++) edges.push(edgePoints[i * 3 + k] / STEPS_PER_MM);
    first += count;
  }

  let start = 0;
  const faces = header.faces.map(({ body, triangles: count, ...words }, i): Face => {
    const face = {
      ...words,
      id: String(i),
      color: body === undefined ? undefined : header.bodies[body].color,
      start,
      count: count * 3,
    };
    start += face.count;
    return face;
  });
  return {
    header,
    box: { low: header.low, high: header.high },
    positions,
    normals,
    edges: new Float32Array(edges),
    faces,
  };
}
