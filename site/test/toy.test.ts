import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { gunzipSync } from 'node:zlib';
import { faceName } from '../src/lib/solid.ts';
import { hornLengths, HORNS, readToy, startingHorns, toyMeasurements, toySize } from '../src/lib/toy.ts';

const folder = new URL('../src/assets/horned-dinosaur/', import.meta.url);
const read = (horns: number) => {
  const file = gunzipSync(readFileSync(new URL(`horns-${horns}.bin`, folder)));
  return readToy(new Uint8Array(file).buffer);
};
const near = (a: number, b: number, slack: number, what: string) =>
  assert.ok(Math.abs(a - b) <= slack, `${what}: ${a}, not ${b}`);

/** The design's own measurements, read out of the Python. */
const design = readFileSync(new URL('../../designs/horned-dinosaur/part.py', import.meta.url), 'utf8');
const inDesign = Object.fromEntries(
  [...design.matchAll(/^([A-Z_]+) = ([\d.]+)  # /gm)].map(([, name, value]) => [name, Number(value)]),
);

test('the page’s measurements are the design’s', () => {
  assert.deepEqual(Object.fromEntries(toyMeasurements.map(({ name, value }) => [name, value])), inDesign);
  assert.equal(inDesign[HORNS], startingHorns);
});

for (const horns of hornLengths) {
  test(`the build with ${horns} mm horns is the design’s`, () => {
    const { header, box, positions, normals, faces } = read(horns);
    const reach = (axis: number, of: typeof Math.min) =>
      positions.reduce((most, value, i) => (i % 3 === axis ? of(most, value) : most), 0);
    for (let axis = 0; axis < 3; axis++) {
      near(box.high[axis] - box.low[axis], toySize[axis], 0.006, 'the design’s size');
      // Flat triangles stay a little inside a round surface.
      near(reach(axis, Math.min), box.low[axis], 0.1, 'the mesh’s low side');
      near(reach(axis, Math.max), box.high[axis], 0.1, 'the mesh’s high side');
    }
    near(box.low[2], 0, 0.005, 'the bed');
    assert.deepEqual(
      header.parameters,
      toyMeasurements.map((each) => (each.name === HORNS ? { ...each, value: horns } : each)),
    );

    // Each face's triangles cover the area the kernel gives it, and point out.
    let [volume, corners] = [0, 0];
    for (const { start, count, area, id } of faces) {
      let sum = 0;
      assert.equal(start, corners);
      for (let i = start; i < start + count; i += 3) {
        const [a, b, c] = [0, 1, 2].map((k) => positions.subarray((i + k) * 3, (i + k) * 3 + 3));
        const [u, v] = [b, c].map((p) => [p[0] - a[0], p[1] - a[1], p[2] - a[2]]);
        const cross = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]];
        const size = Math.hypot(...cross) / 2;
        sum += size;
        volume += (a[0] * cross[0] + a[1] * cross[1] + a[2] * cross[2]) / 6;
        const n = normals.subarray(i * 3, i * 3 + 3);
        if (size > 0.01) assert.ok(cross[0] * n[0] + cross[1] * n[1] + cross[2] * n[2] > 0, `face ${id} is inside out`);
      }
      corners += count;
      near(sum, area, Math.max(area * 0.02, 0.1), `the area of face ${id}`);
    }
    assert.equal(corners * 3, positions.length);
    // Right only if the mesh is closed.
    near(volume, header.volume, header.volume * 0.01, 'the volume');
  });
}

test('longer horns are longer', () => {
  const tips = hornLengths.map((horns) => {
    const { faces, positions } = read(horns);
    const horn = faces.filter(({ place }) => place === 'on the left horn');
    return Math.max(...horn.flatMap(({ start, count }) =>
      Array.from({ length: count }, (_, i) => positions[(start + i) * 3 + 2])));
  });
  assert.ok(tips[0] < tips[1] && tips[1] < tips[2], tips.join());
});

test('a face says which body it is on, and carries its colour', () => {
  const { faces, header } = read(startingHorns);
  assert.deepEqual(header.bodies.map(({ label }) => label), ['body', 'belly', 'horns', 'spots', 'crest', 'pupils']);
  const horn = faces.find(({ place, kind }) => place === 'on the left horn' && kind === 'cone')!;
  assert.equal(faceName(horn, 'in'), 'Conical face on the left horn');
  assert.deepEqual(horn.color, header.bodies[2].color);
  assert.ok(horn.changedBy.includes(HORNS));
  assert.equal(new Set(faces.map(({ color }) => color!.join())).size, 3);
});
