/**
 * A sliced print, layer by layer: every line of filament the printer lays down,
 * from a real slice. The files are written by `scripts/export_slices.py`, which
 * also describes them.
 */
import type { Box } from './solid.ts';
import { lengthText, spokenLength, type Units } from './units.ts';

export type Layers = {
  /**
   * The lines in the order they are printed, `BYTES_PER_LINE` each, as the
   * graphics card takes them: from x, y to x, y (16-bit, signed), the top of
   * its layer and the layer's number (16-bit), then its height, its width, its
   * kind and its filament (a byte each). Places are in fiftieths of a
   * millimetre from the middle of the object, heights and widths in hundredths.
   */
  lines: ArrayBuffer;
  /** How many lines there are once each layer is done. */
  ends: number[];
  /** The top of each layer, in millimetres. */
  tops: number[];
  /** The filaments changed to in a layer, by the layer's number. */
  changes: Record<number, number[]>;
  /** `#RRGGBB` by filament; empty for a print in one. */
  colours: Record<number, string>;
  /** The lowest and highest x and y of everything, the prime tower included. */
  reach: [low: [number, number], high: [number, number]];
};

export const BYTES_PER_LINE = 16;
export const PLACES_PER_MM = 50;
export const HEIGHTS_PER_MM = 100;

type Header = Omit<Layers, 'lines' | 'ends'> & { counts: number[] };

/** Reads an unzipped file. */
export function readLayers(data: ArrayBuffer): Layers {
  const jsonLength = new DataView(data).getUint32(0, true);
  const { counts, tops, ...header }: Header = JSON.parse(
    new TextDecoder().decode(new Uint8Array(data, 4, jsonLength)),
  );
  const bytes = new Uint8Array(data, 4 + jsonLength);
  let total = 0;
  const ends = counts.map((count) => (total += count));
  if (bytes.length !== total * 12) throw new Error('The layers are not all there.');

  const lines = new ArrayBuffer(total * BYTES_PER_LINE);
  const places = new Int16Array(lines);
  const heights = new Uint16Array(lines);
  const rest = new Uint8Array(lines);
  /** One of the 16-bit columns, its low bytes before its high ones. */
  const move = (column: number, line: number) => {
    const at = column * 2 * total + line;
    return bytes[at] + (bytes[at + total] << 8);
  };
  let [x, y, layer] = [0, 0, 0];
  for (let line = 0; line < total; line++) {
    while (line >= ends[layer]) layer++;
    const at = line * 8;
    // Wraps round at 16 bits, as the steps were written.
    places[at] = x += move(0, line);
    places[at + 1] = y += move(1, line);
    places[at + 2] = x += move(2, line);
    places[at + 3] = y += move(3, line);
    heights[at + 4] = tops[layer];
    heights[at + 5] = layer;
    for (let k = 0; k < 4; k++)
      rest[line * BYTES_PER_LINE + 12 + k] = bytes[(8 + k) * total + line];
  }
  return { ...header, lines, ends, tops: tops.map((top) => top / HEIGHTS_PER_MM) };
}

/** The part with everything printed beside it, where the view has the part. */
export function boxOfPrint({ reach: [from, to] }: Layers, { low, high }: Box): Box {
  const [x, y] = [0, 1].map((i) => (low[i] + high[i]) / 2);
  return {
    low: [Math.min(low[0], from[0] + x), Math.min(low[1], from[1] + y), low[2]],
    high: [Math.max(high[0], to[0] + x), Math.max(high[1], to[1] + y), high[2]],
  };
}

// In words, as in the app.

/** "Layer 45 of 300", counting `layer` from 0. */
export const layerTitle = ({ tops }: Layers, layer: number) =>
  `Layer ${layer + 1} of ${tops.length}`;
/** How high the print is once the layer is done. */
export const layerHeight = ({ tops }: Layers, layer: number, units: Units) =>
  `${lengthText(tops[layer], units)} high`;
/** "Changes to black", or nothing. */
export function layerChanges({ changes, colours }: Layers, layer: number, nameOf: (colour: string) => string) {
  const names = (changes[layer] ?? []).map((filament) => nameOf(colours[filament]));
  return names.length > 0 ? `Changes to ${names.join(', then ')}` : '';
}
export function spokenLayer(print: Layers, layer: number, units: Units, nameOf: (colour: string) => string) {
  const changes = layerChanges(print, layer, nameOf);
  const height = `${spokenLength(print.tops[layer], units)} high`;
  return `${layerTitle(print, layer)}, ${height}${changes && `. ${changes}`}`;
}
