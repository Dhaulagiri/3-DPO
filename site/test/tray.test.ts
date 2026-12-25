import assert from 'node:assert/strict';
import { test } from 'node:test';
import { cross, dot, minus, type Vec3 } from '../src/lib/camera.ts';
import {
  faceArea,
  faceChanges,
  faceName,
  spokenFace,
  type Face,
  type Solid,
} from '../src/lib/solid.ts';
import {
  buildTray,
  compartmentsOf,
  cornerThickness,
  describeTray,
  isStartingTray,
  measurementNames,
  measurements,
  rangeOf,
  startingTray,
  withMeasurement,
  type Tray,
} from '../src/lib/tray.ts';

const near = (actual: number, expected: number, within = 0.01) =>
  assert.ok(
    Math.abs(actual - expected) <= within,
    `${actual} is not within ${within} of ${expected}`,
  );
const point = (from: Float32Array, i: number) =>
  [...from.subarray(3 * i, 3 * i + 3)] as Vec3;
const find = (solid: Solid, id: string) =>
  solid.faces.find((face) => face.id === id)!;

/** What the triangles say: their area, and the volume they close in. */
function measured({ positions }: Solid, { start, count }: Partial<Face> = {}) {
  let area = 0;
  let volume = 0;
  const from = start ?? 0;
  const to = from + (count ?? positions.length / 3);
  for (let i = from; i < to; i += 3) {
    const [a, b, c] = [0, 1, 2].map((k) => point(positions, i + k));
    const normal = cross(minus(b, a), minus(c, a));
    area += Math.hypot(...normal) / 2;
    volume += dot(a, normal) / 6;
  }
  return { area, volume };
}

/** Every slider at one end or the other, in both units. */
function* extremes(): Generator<Tray> {
  for (const units of ['in', 'mm'] as const) {
    for (let ends = 0; ends < 2 ** measurementNames.length; ends++) {
      yield measurementNames.reduce((tray, name, i) => {
        const { min, max } = rangeOf(name, tray, units);
        return withMeasurement(tray, name, ends & (1 << i) ? max : min, units);
      }, startingTray);
    }
  }
}

test('the starting tray is the one the CAD engine built', () => {
  // Volume and areas as build123d gives them for a part.py with these values.
  const tray = buildTray(startingTray);
  near(measured(tray).volume, 33687.2, 30);
  const areas = {
    front: 2374.19,
    left: 1406.45,
    up: 881.82,
    down: 6437.42,
    'front-left': 162.15,
    '1-up': 1851.87,
    '2-front': 728.08,
    '3-right': 1388.9,
  };
  for (const [id, area] of Object.entries(areas))
    near(find(tray, id).area, area);
  assert.equal(tray.faces.length, 25);
});

test('the part is as large as its measurements say', () => {
  for (const tray of extremes()) {
    const { positions, box } = buildTray(tray);
    const size = [tray.length, tray.width, tray.height];
    for (let axis = 0; axis < 3; axis++) {
      const along = positions.filter((_, i) => i % 3 === axis);
      near(Math.max(...along) - Math.min(...along), size[axis], 1e-3);
      near(box.high[axis] - box.low[axis], size[axis], 1e-9);
    }
  }
});

test('every face has its own triangles, facing out, with the area it is said to have', () => {
  const solid = buildTray(startingTray);
  let next = 0;
  for (const face of solid.faces.toSorted((a, b) => a.start - b.start)) {
    assert.equal(face.start, next);
    next += face.count;
    near(measured(solid, face).area, face.area, face.area * 0.002);
    for (let i = face.start; i < next; i += 3) {
      const [a, b, c] = [0, 1, 2].map((k) => point(solid.positions, i + k));
      const normal = cross(minus(b, a), minus(c, a));
      assert.ok(dot(normal, point(solid.normals, i)) >= -1e-3, face.id);
    }
  }
  assert.equal(next, solid.positions.length / 3);
});

test('no combination of the sliders makes a tray that would not print', () => {
  for (const tray of extremes()) {
    const compartments = compartmentsOf(tray);
    assert.equal(compartments.length, tray.compartments);
    for (const [low, high] of compartments) assert.ok(high - low > 5);
    assert.ok(tray.width - 2 * tray.wall > 25);
    assert.ok(tray.wall >= 1.2 && tray.divider >= 1.2 && tray.floor >= 1);
    assert.ok(tray.floor < tray.height / 2);
    assert.ok(tray.radius >= 1 && tray.radius < tray.width / 2);
    assert.ok(cornerThickness(tray) > 0.999, 'a corner is cut too thin');
    assert.ok(measured(buildTray(tray)).volume > 0);
  }
});

test('a value from outside a slider is brought back inside', () => {
  near(withMeasurement(startingTray, 'length', 99, 'in').length, 6 * 25.4);
  near(withMeasurement(startingTray, 'length', -1, 'mm').length, 64);
  assert.equal(
    withMeasurement(startingTray, 'compartments', 3.6, 'in').compartments,
    4,
  );
});

test('thinner walls make the corners tighter, and only then', () => {
  const thin = withMeasurement(startingTray, 'wall', 0.05, 'in');
  assert.ok(thin.radius < startingTray.radius);
  const thick = withMeasurement(startingTray, 'wall', 0.12, 'in');
  assert.equal(thick.radius, startingTray.radius);
});

test('the sliders can stand where the starting tray is', () => {
  for (const name of measurementNames) {
    const { min, max, step } = rangeOf(name, startingTray, 'in');
    const value =
      name === 'compartments' ? startingTray[name] : startingTray[name] / 25.4;
    assert.ok(value >= min && value <= max, name);
    near((value - min) / step, Math.round((value - min) / step), 1e-6);
  }
  assert.ok(isStartingTray({ ...startingTray }));
  assert.ok(!isStartingTray(withMeasurement(startingTray, 'wall', 0.09, 'in')));
});

test('faces are named, sized and explained the way the app does it', () => {
  const tray = buildTray(startingTray);
  const label = (name: string) => measurements[name as keyof Tray].label;
  const front = find(tray, 'front');
  assert.equal(faceName(front, 'in'), 'Flat face facing the front');
  assert.equal(faceArea(front, 'in'), '3.68 sq in');
  assert.equal(faceArea(front, 'mm'), '2,374.19 mm²');
  assert.equal(faceChanges(front, label), 'Width changes this face.');
  assert.equal(
    spokenFace(tray, front, 'in'),
    'Flat face facing the front, face 1 of 25, 3.68 square inches',
  );

  const corner = find(tray, 'front-left');
  assert.equal(faceName(corner, 'in'), 'Cylindrical face, ⌀0.32 in');
  assert.equal(
    faceChanges(corner, label),
    'Length, Width, Height and Corner radius change this face.',
  );
  assert.equal(
    faceName(find(tray, '2-up'), 'in'),
    'Flat face facing up in compartment 2',
  );
  assert.equal(
    faceChanges(find(tray, 'down'), label),
    'No measurement moves this face.',
  );
});

test('the measurements that move a face are the ones the CAD engine finds', () => {
  // From the toolkit's own `parameter_faces` on the same tray.
  const tray = buildTray(startingTray);
  const expected = {
    up: ['height'],
    left: ['length'],
    '1-up': ['floor'],
    '1-front': ['width', 'wall'],
    '1-right': ['length', 'wall'],
    '1-left': ['length', 'wall', 'divider'],
    '2-right': ['length', 'wall', 'divider'],
    '3-left': ['length', 'wall'],
  };
  for (const [id, names] of Object.entries(expected))
    assert.deepEqual(find(tray, id).changedBy, names, id);
});

test('the description says what the part is now', () => {
  assert.equal(
    describeTray(startingTray, 'in'),
    'A parts tray, 4 by 2.5 by 1 inches, with 3 compartments. Its walls are 0.08 inches thick, its dividers 0.08 inches, its floor 0.08 inches, and its corners have a radius of 0.16 inches.',
  );
  const one = withMeasurement(startingTray, 'compartments', 1, 'mm');
  assert.match(describeTray(one, 'mm'), /101\.6 by 63\.5 by 25\.4 millimeters, with 1 compartment\. Its walls are 2\.03 millimeters thick, its floor/);
});
