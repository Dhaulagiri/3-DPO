import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { gunzipSync } from 'node:zlib';
import { axes, cornerView, openingView } from '../src/lib/camera.ts';
import { faceName } from '../src/lib/solid.ts';
import { readToy, sizeOfBox, toyLabel, toys, type ToyName } from '../src/lib/toy.ts';

const designs = {
  dinosaur: { name: 'horned-dinosaur', file: 'horns' },
  bee: { name: 'bumblebee', file: 'stripes' },
};
const packed = (toy: ToyName, chosen: number) => {
  const { name, file } = designs[toy];
  return readFileSync(new URL(`../src/assets/${name}/${file}-${chosen}.bin`, import.meta.url));
};
const read = (toy: ToyName, chosen: number) =>
  readToy(new Uint8Array(gunzipSync(packed(toy, chosen))).buffer);
const designSource = (toy: ToyName) =>
  readFileSync(new URL(`../../designs/${designs[toy].name}/part.py`, import.meta.url), 'utf8');
const near = (a: number, b: number, slack: number, what: string) =>
  assert.ok(Math.abs(a - b) <= slack, `${what}: ${a}, not ${b}`);

/** The design's own measurements, read out of the Python. */
const inDesign = (toy: ToyName) => {
  return Object.fromEntries(
    [...designSource(toy).matchAll(/^([A-Z_]+) = ([\d.]+)  # /gm)].map(([, name, value]) => [name, Number(value)]),
  );
};

for (const toy of ['dinosaur', 'bee'] as const) {
  const { measurements, choice, size } = toys[toy];

  test(`the page’s measurements of the ${toy} are the design’s`, () => {
    assert.deepEqual(Object.fromEntries(measurements.map(({ name, value }) => [name, value])), inDesign(toy));
    assert.equal(inDesign(toy)[choice.name], choice.start);
    sizeOfBox(read(toy, choice.start).box).forEach((side, i) => near(side, size[i], 0.011, 'its size'));
  });

  for (const chosen of choice.values) test(`the ${toy} with ${choice.name} ${chosen} is a real build`, () => {
    const { header, box, positions, normals, faces } = read(toy, chosen);
    assert.ok(packed(toy, chosen).length < 75_000, 'small enough to fetch on a phone');
    const reach = (axis: number, of: typeof Math.min) =>
      positions.reduce((most, value, i) => (i % 3 === axis ? of(most, value) : most), 0);
    for (let axis = 0; axis < 3; axis++) {
      // Flat triangles stay a little inside a round surface.
      near(reach(axis, Math.min), box.low[axis], 0.1, 'the mesh’s low side');
      near(reach(axis, Math.max), box.high[axis], 0.1, 'the mesh’s high side');
    }
    near(box.low[2], 0, 0.005, 'the bed');
    assert.deepEqual(
      header.parameters,
      measurements.map(({ name, value }) => ({
        name,
        label: toyLabel(toy, name),
        value: name === choice.name ? chosen : value,
      })),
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

test('each toy opens from the front its design marks', () => {
  const lens = { width: 640, height: 600, top: 64, right: 72, bottom: 136, left: 48 };
  for (const toy of ['dinosaur', 'bee'] as const) {
    const front = designSource(toy).match(/^FRONT = "(.*?)"/m)?.[1];
    for (const chosen of toys[toy].choice.values) {
      const solid = read(toy, chosen);
      assert.equal(solid.front, front);
      const { back } = axes(openingView(solid, lens));
      assert.ok(-back[1] > 0.85, `the ${toy} is seen from ${back}`);
      assert.ok(back[0] > 0.3 && back[2] > 0.3, 'from a little above and to one side');
    }
  }
  const { box } = read('bee', 3);
  assert.deepEqual(openingView({ box }, lens), cornerView(box, lens));
});

test('longer horns are longer', () => {
  const tips = toys.dinosaur.choice.values.map((horns) => {
    const { faces, positions } = read('dinosaur', horns);
    const horn = faces.filter(({ place }) => place === 'on the left horn');
    return Math.max(...horn.flatMap(({ start, count }) =>
      Array.from({ length: count }, (_, i) => positions[(start + i) * 3 + 2])));
  });
  assert.ok(tips[0] < tips[1] && tips[1] < tips[2], tips.join());
});

test('the dinosaur is in one filament, and its faces say where they are', () => {
  const { faces, header } = read('dinosaur', 12);
  assert.deepEqual(header.bodies, []);
  assert.ok(faces.every(({ color }) => color === undefined));
  const horn = faces.find(({ place, kind }) => place === 'on the left horn' && kind === 'cone')!;
  assert.equal(faceName(horn, 'in'), 'Conical face on the left horn');
  assert.ok(horn.changedBy.includes('HORN_LENGTH'));
});

test('the bee’s faces carry the colors of its bodies', () => {
  for (const stripes of toys.bee.choice.values) {
    const { faces, header } = read('bee', stripes);
    assert.deepEqual(
      header.bodies.map(({ label }) => label),
      ['head', 'yellow stripes', 'black stripes', 'collar and wings', 'face', 'feeler tips'],
    );
    const colorsOf = (place: string) =>
      new Set(faces.filter((face) => face.place === place).map(({ color }) => color!.join()));
    assert.deepEqual(colorsOf('on the left wing'), new Set([header.bodies[3].color.join()]));
    assert.deepEqual(colorsOf('on the left eye'), colorsOf('on a black stripe'));
    assert.deepEqual(colorsOf('on the head'), colorsOf('on a yellow stripe'));
    assert.equal(new Set(faces.map(({ color }) => color!.join())).size, 3);
  }
});
