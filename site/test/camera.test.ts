import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  axes,
  cornerView,
  corners,
  direction,
  follow,
  frame,
  look,
  minus,
  orbit,
  projector,
  views,
  type Vec3,
  type ViewName,
} from '../src/lib/camera.ts';
import { pick } from '../src/lib/pick.ts';
import { buildTray, startingTray } from '../src/lib/tray.ts';

const lens = { width: 400, height: 460, top: 50, right: 30, bottom: 100, left: 20 };
const box = {
  low: [-50, -30, 0] as Vec3,
  high: [50, 30, 25] as Vec3,
};

test('every standard view shows the whole part, clear of what floats over it', () => {
  for (const name of Object.keys(views) as ViewName[]) {
    const camera = frame(look(cornerView(box, lens), name), box, lens);
    const project = projector(camera, lens);
    for (const corner of corners(box)) {
      const { x, y } = project(corner)!;
      assert.ok(x > lens.left - 0.1 && x < lens.width - lens.right + 0.1, name);
      assert.ok(y > lens.top - 0.1 && y < lens.height - lens.bottom + 0.1, name);
    }
  }
});

test('a point is found again along the line of sight through where it is drawn', () => {
  const camera = orbit(cornerView(box, lens), 37, -12);
  const at = projector(camera, lens)([50, -30, 25])!;
  const towards = direction(camera, lens, at);
  const straight = minus([50, -30, 25], axes(camera).eye);
  const scale = Math.hypot(...straight) / Math.hypot(...towards);
  straight.forEach((v, i) => assert.ok(Math.abs(v - towards[i] * scale) < 1e-6));
});

test('turning stops straight above and straight below', () => {
  const camera = cornerView(box, lens);
  assert.equal(orbit(camera, 0, 1e4).elevation, Math.PI / 2);
  assert.equal(orbit(camera, 0, -1e4).elevation, -Math.PI / 2);
});

test('a part that grows is only backed away from when it no longer fits', () => {
  const camera = cornerView(box, lens);
  const smaller = { ...box, high: [40, 30, 25] as Vec3 };
  const larger = { ...box, high: [90, 30, 25] as Vec3 };
  assert.equal(follow(camera, smaller, lens).distance, camera.distance);
  assert.ok(follow(camera, larger, lens).distance > camera.distance);
});

test('a click finds the face that is drawn there, and nothing beside the part', () => {
  const solid = buildTray(startingTray);
  const camera = cornerView(solid.box, lens);
  const project = projector(camera, lens);
  const under = (point: Vec3) => pick(solid, camera, lens, project(point)!)?.id;
  assert.equal(under([0, -31.75, 10]), 'front');
  assert.equal(under([50.8, 0, 10]), 'right');
  assert.equal(under([0, -30.7, 25.4]), 'up');
  assert.equal(under([49.6, -30.5, 12]), 'front-right');
  // Down inside a compartment: the wall on its far side, not the one in front.
  assert.equal(under([-25, 29.7, 20]), '1-front');
  assert.equal(pick(solid, camera, lens, { x: 2, y: 2 }), undefined);
});
