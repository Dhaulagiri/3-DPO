import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { gunzipSync } from 'node:zlib';
import { filamentNames, prints, qualityNames, type PartName, type Quality } from '../src/data/site.ts';
import {
  BYTES_PER_LINE,
  PLACES_PER_MM,
  boxOfPrint,
  layerChanges,
  layerTitle,
  readLayers,
  spokenLayer,
} from '../src/lib/layers.ts';
import { toys } from '../src/lib/toy.ts';
import { measurementNames, sizeOf, startingTray } from '../src/lib/tray.ts';

const packed = (part: PartName, quality: Quality) =>
  readFileSync(new URL(`../src/assets/layers/${part}-${quality}.bin`, import.meta.url));
const read = (part: PartName, quality: Quality) =>
  readLayers(new Uint8Array(gunzipSync(packed(part, quality))).buffer);
const nameOf = (colour: string) => filamentNames[colour];

test('the tray that is sliced is the one the page starts with', () => {
  const source = readFileSync(new URL('../scripts/tray/part.py', import.meta.url), 'utf8');
  const inDesign = Object.fromEntries(
    [...source.matchAll(/^([A-Z_]+) = ([\d.]+)$/gm)].map(([, name, value]) => [
      name === 'CORNER_RADIUS' ? 'radius' : name.toLowerCase(),
      Number(value),
    ]),
  );
  assert.deepEqual(Object.keys(inDesign).sort(), [...measurementNames].sort());
  for (const name of measurementNames)
    assert.ok(Math.abs(inDesign[name] - startingTray[name]) < 1e-6, name);
});

for (const part of ['tray', 'dinosaur', 'bee'] as const)
  test(`the layers of the ${part} are those of its slices, where the view has it`, () => {
    const size = part === 'tray' ? sizeOf(startingTray) : toys[part].size;
    for (const quality of qualityNames) {
      const { lines, ends, tops } = read(part, quality);
      assert.ok(packed(part, quality).length < 400_000, 'small enough to fetch when asked for');
      assert.equal(tops.length, prints[part][quality].layers);
      assert.equal(lines.byteLength, ends.at(-1)! * BYTES_PER_LINE);
      assert.ok(tops.every((top, i) => top > (tops[i - 1] ?? 0)), 'each layer is above the last');
      assert.ok(Math.abs(tops.at(-1)! - size[2]) < 0.3, `${tops.at(-1)} high, not ${size[2]}`);

      // The outer walls go round the part, and are as wide and as deep as it is.
      const [places, about] = [new Int16Array(lines), new Uint8Array(lines)];
      const [low, high] = [[Infinity, Infinity], [-Infinity, -Infinity]];
      for (let line = 0; line < ends.at(-1)!; line++) {
        if (about[line * BYTES_PER_LINE + 14] !== 0) continue;
        const half = about[line * BYTES_PER_LINE + 13] / 200;
        for (let i = 0; i < 4; i++) {
          const at = places[line * 8 + i] / PLACES_PER_MM;
          low[i % 2] = Math.min(low[i % 2], at - half);
          high[i % 2] = Math.max(high[i % 2], at + half);
        }
      }
      for (const axis of [0, 1]) {
        assert.ok(Math.abs(high[axis] - low[axis] - size[axis]) < 0.4, `${high[axis] - low[axis]}, not ${size[axis]}`);
        assert.ok(Math.abs(high[axis] + low[axis]) < 0.1, 'its middle is the middle');
      }
    }
  });

test('a layer says its number, its height and the filament it changes to', () => {
  const bee = read('bee', 'standard');
  const [change] = Object.keys(bee.changes).map(Number);
  assert.equal(layerTitle(bee, 44), 'Layer 45 of 300');
  assert.match(layerChanges(bee, change, nameOf), /^Changes to (yellow|black|cream)$/);
  assert.equal(layerChanges(bee, change + 1, nameOf), '');
  assert.equal(spokenLayer(bee, 0, 'mm', nameOf), 'Layer 1 of 300, 0.2 millimeters high');
  assert.ok(Object.values(bee.colours).every((colour) => nameOf(colour)));
});

test('the prime tower is in the picture', () => {
  const box = { low: [-23.35, -21.1, 0], high: [23.35, 21.1, 60] } as const;
  const whole = boxOfPrint(read('bee', 'standard'), { low: [...box.low], high: [...box.high] });
  assert.ok(whole.high[0] > 50 || whole.high[1] > 50);
  assert.equal(whole.high[2], 60);
});
