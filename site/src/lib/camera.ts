/**
 * The app's camera: a turntable around the part, Z up as on the printer. A port
 * of `OrbitCamera` in the app, so that a drag here turns the part as far as the
 * same drag does there. The flat drawing is seen through it too.
 */
import type { Box } from './solid.ts';

export type Vec3 = [x: number, y: number, z: number];
export type Point = { x: number; y: number };

export const views = {
  top: [-Math.PI / 2, Math.PI / 2],
  front: [-Math.PI / 2, 0],
  right: [0, 0],
  corner: [-Math.PI / 4, Math.atan(1 / Math.SQRT2)],
} as const;
export type ViewName = keyof typeof views;
/** Where the app first shows a part whose design marks its front, at -Y: 20
    degrees to the right of it and 20 above the bed. */
const beforeFront: Angles = { azimuth: (-70 * Math.PI) / 180, elevation: (20 * Math.PI) / 180 };

export type Angles = {
  /** Radians around +Z, from +X. */
  azimuth: number;
  /** Radians above the bed. */
  elevation: number;
};
export type Camera = Angles & { target: Vec3; distance: number };

/** The view's size, and how much of each side something else covers. */
export type Lens = {
  width: number;
  height: number;
  top: number;
  right: number;
  bottom: number;
  left: number;
};

const HALF_TANGENT = Math.tan((15 * Math.PI) / 180);

export const dot = (a: Vec3, b: Vec3) =>
  a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
export const cross = (a: Vec3, b: Vec3): Vec3 => [
  a[1] * b[2] - a[2] * b[1],
  a[2] * b[0] - a[0] * b[2],
  a[0] * b[1] - a[1] * b[0],
];
export const minus = (a: Vec3, b: Vec3): Vec3 => [
  a[0] - b[0],
  a[1] - b[1],
  a[2] - b[2],
];
const along = (a: Vec3, b: Vec3, by: number): Vec3 => [
  a[0] + b[0] * by,
  a[1] + b[1] * by,
  a[2] + b[2] * by,
];

const middle = ({ low, high }: Box) =>
  low.map((v, i) => (v + high[i]) / 2) as Vec3;
export const radius = ({ low, high }: Box) =>
  Math.hypot(...minus(high, low)) / 2;
export const corners = ({ low, high }: Box): Vec3[] =>
  Array.from({ length: 8 }, (_, i) => [
    i & 1 ? high[0] : low[0],
    i & 2 ? high[1] : low[1],
    i & 4 ? high[2] : low[2],
  ]);

/** The camera's axes, worked out from its angles so that straight down is not
    a special case. */
export function axes({ target, distance, azimuth, elevation }: Camera) {
  const right: Vec3 = [-Math.sin(azimuth), Math.cos(azimuth), 0];
  const back: Vec3 = [
    Math.cos(elevation) * Math.cos(azimuth),
    Math.cos(elevation) * Math.sin(azimuth),
    Math.sin(elevation),
  ];
  return {
    right,
    back,
    up: cross(back, right),
    eye: along(target, back, distance),
  };
}

const halfExtent = ({ width, height }: Lens) =>
  [(HALF_TANGENT * width) / height, HALF_TANGENT] as const;
/** The middle of what nothing covers, in clip space. */
const centre = (lens: Lens) =>
  [
    (lens.left - lens.right) / lens.width,
    (lens.bottom - lens.top) / lens.height,
  ] as const;

/** How far away the whole of `box` just fits what nothing covers. */
function fittingDistance(camera: Camera, box: Box, lens: Lens): number {
  const { right, up, back } = axes(camera);
  const [halfX, halfY] = halfExtent(lens);
  const x = (halfX * Math.max(lens.width - lens.left - lens.right, 10)) / lens.width;
  const y = (halfY * Math.max(lens.height - lens.top - lens.bottom, 10)) / lens.height;
  const from = middle(box);
  const needed = corners(box).map((corner) => {
    const p = minus(corner, from);
    return (
      dot(p, back) +
      Math.max(Math.abs(dot(p, right)) / x, Math.abs(dot(p, up)) / y)
    );
  });
  return Math.max(...needed);
}

export function look(camera: Camera, view: ViewName): Camera {
  const [azimuth, elevation] = views[view];
  return { ...camera, azimuth, elevation };
}

export const frame = (camera: Camera, box: Box, lens: Lens): Camera => ({
  ...camera,
  target: middle(box),
  distance: fittingDistance(camera, box, lens),
});

/** After a change to the part: stays as close as it was, so that a longer part
    looks longer, and backs off only if the part would no longer fit. */
export function follow(camera: Camera, box: Box, lens: Lens): Camera {
  const moved = { ...camera, target: middle(box) };
  return {
    ...moved,
    distance: Math.max(camera.distance, fittingDistance(moved, box, lens)),
  };
}

export const cornerView = (box: Box, lens: Lens) =>
  frame(look({ target: [0, 0, 0], distance: 1, azimuth: 0, elevation: 0 }, 'corner'), box, lens);

/** Where a part is first seen from: its corner, or its front if it has one. */
export const openingView = (solid: { box: Box; front?: '-Y' }, lens: Lens) =>
  solid.front
    ? frame({ ...cornerView(solid.box, lens), ...beforeFront }, solid.box, lens)
    : cornerView(solid.box, lens);

/** `dx` and `dy` in CSS pixels, y down. */
export const orbit = (camera: Camera, dx: number, dy: number): Camera => ({
  ...camera,
  azimuth: (camera.azimuth - dx * 0.01) % (2 * Math.PI),
  elevation: Math.min(
    Math.max(camera.elevation + dy * 0.01, -Math.PI / 2),
    Math.PI / 2,
  ),
});

/** Multiplies the distance, stopping before the part fills or leaves the view. */
export const zoom = (camera: Camera, factor: number, box: Box): Camera => ({
  ...camera,
  distance: Math.min(
    Math.max(camera.distance * factor, radius(box) * 1.5),
    radius(box) * 20,
  ),
});

/** Where a point of the part lands in the view, in CSS pixels, or `undefined`
    if it is behind the eye. */
export function projector(camera: Camera, lens: Lens) {
  const { right, up, back, eye } = axes(camera);
  const [halfX, halfY] = halfExtent(lens);
  const [centreX, centreY] = centre(lens);
  return (point: Vec3): Point | undefined => {
    const p = minus(point, eye);
    const depth = -dot(p, back);
    if (depth <= 0) return undefined;
    return {
      x: ((dot(p, right) / depth / halfX + centreX + 1) / 2) * lens.width,
      y: ((1 - centreY - dot(p, up) / depth / halfY) / 2) * lens.height,
    };
  };
}

/** The direction from the eye through a point of the view, in CSS pixels. */
export function direction(camera: Camera, lens: Lens, at: Point): Vec3 {
  const { right, up, back } = axes(camera);
  const [halfX, halfY] = halfExtent(lens);
  const [centreX, centreY] = centre(lens);
  const x = ((2 * at.x) / lens.width - 1 - centreX) * halfX;
  const y = (1 - (2 * at.y) / lens.height - centreY) * halfY;
  return along(along([-back[0], -back[1], -back[2]], right, x), up, y);
}

/** View and projection for WebGL, by columns. `scene` is what must not be cut
    off, however far the camera has zoomed. */
export function matrices(camera: Camera, lens: Lens, scene: Box) {
  const { right: r, up: u, back: b, eye } = axes(camera);
  const [halfX, halfY] = halfExtent(lens);
  const [centreX, centreY] = centre(lens);
  const away = Math.hypot(...minus(middle(scene), eye));
  const reach = radius(scene) * 1.01;
  const near = Math.max(camera.distance * 0.01, away - reach);
  const far = Math.max(near * 2, away + reach);
  // prettier-ignore
  return {
    near,
    view: [
      r[0], u[0], b[0], 0,
      r[1], u[1], b[1], 0,
      r[2], u[2], b[2], 0,
      -dot(r, eye), -dot(u, eye), -dot(b, eye), 1,
    ],
    projection: [
      1 / halfX, 0, 0, 0,
      0, 1 / halfY, 0, 0,
      -centreX, -centreY, (far + near) / (near - far), -1,
      0, 0, (2 * far * near) / (near - far), 0,
    ],
  };
}
