/**
 * A part as the 3D view takes it: triangles grouped by face, as the app's own
 * mesh files have them, so that a click on a triangle is a click on a face.
 * Millimetres, Z up, front at -Y, standing on z = 0.
 */
import type { Vec3 } from './camera.ts';
import {
  areaText,
  lengthText,
  spokenArea,
  spokenLength,
  type Units,
} from './units.ts';

export type Face = {
  id: string;
  kind: 'plane' | 'cylinder' | 'cone' | 'sphere' | 'curved';
  /** For a flat face along an axis: "the front", "up". */
  facing?: string;
  /** Which of several like it: "in compartment 2", "on the left side". */
  place?: string;
  /** Millimetres. */
  diameter?: number;
  /** Square millimetres. */
  area: number;
  /** The names of the measurements that move this face. */
  changedBy: string[];
  /** The filament its body is meant for, 0 to 1; only for a part of several. */
  color?: Vec3;
  /** Its run of triangle corners. */
  start: number;
  count: number;
};

export type Box = { low: Vec3; high: Vec3 };

export type Solid = {
  box: Box;
  /** Set if its design marks a front, which it is then first seen from. */
  front?: '-Y';
  /** Three numbers for each corner of each triangle. */
  positions: Float32Array;
  normals: Float32Array;
  /** Pairs of points, the ends of each piece of an edge. */
  edges: Float32Array;
  faces: Face[];
  /**
   * The compartments, which get less light the deeper you look. `ends` holds
   * the low and high x of the one each corner lies in, or two zeros.
   */
  hollows?: { ends: Float32Array; y: [number, number]; z: [number, number] };
};

const kinds = {
  plane: 'Flat face',
  cylinder: 'Cylindrical face',
  cone: 'Conical face',
  sphere: 'Spherical face',
  curved: 'Curved face',
} as const;

const words = (face: Face) =>
  [kinds[face.kind], face.facing && `facing ${face.facing}`, face.place]
    .filter(Boolean)
    .join(' ');

/** "Flat face facing the front", "Cylindrical face, ⌀0.32 in". */
export const faceName = (face: Face, units: Units) =>
  words(face) +
  (face.diameter ? `, ⌀${lengthText(face.diameter, units)}` : '');

export const faceArea = (face: Face, units: Units) =>
  areaText(face.area, units);

/** "Width changes this face.", "Length and Wall change this face." */
export function faceChanges(face: Face, label: (name: string) => string) {
  const names = face.changedBy.map(label);
  if (names.length === 0) return 'No measurement moves this face.';
  const last = names.pop();
  return names.length === 0
    ? `${last} changes this face.`
    : `${names.join(', ')} and ${last} change this face.`;
}

/** The same for a screen reader, with a number, as many faces are alike. */
export function spokenFace(solid: Solid, face: Face, units: Units): string {
  const diameter = face.diameter
    ? `, diameter ${spokenLength(face.diameter, units)}`
    : '';
  const number = `face ${solid.faces.indexOf(face) + 1} of ${solid.faces.length}`;
  return `${words(face)}${diameter}, ${number}, ${spokenArea(face.area, units)}`;
}
