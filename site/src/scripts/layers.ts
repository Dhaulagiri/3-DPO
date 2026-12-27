/** Fetches the layers of a print, once, when somebody asks to see them. */
import { readLayers, type Layers } from '../lib/layers.ts';
import type { PartName, Quality } from '../data/site.ts';
import { once } from './fetched.ts';

const files = import.meta.glob<string>('../assets/layers/*.bin', {
  query: '?url',
  import: 'default',
  eager: true,
});
const load = once(readLayers);

export const loadLayers = (part: PartName, quality: Quality): Promise<Layers> =>
  load(files[`../assets/layers/${part}-${quality}.bin`]);
