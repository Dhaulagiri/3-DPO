/** Fetches a build of a toy, once, when somebody asks for it. */
import horns8 from '../assets/horned-dinosaur/horns-8.bin?url';
import horns12 from '../assets/horned-dinosaur/horns-12.bin?url';
import horns16 from '../assets/horned-dinosaur/horns-16.bin?url';
import stripes2 from '../assets/bumblebee/stripes-2.bin?url';
import stripes3 from '../assets/bumblebee/stripes-3.bin?url';
import stripes4 from '../assets/bumblebee/stripes-4.bin?url';
import type { Solid } from '../lib/solid.ts';
import { readToy, type ToyName } from '../lib/toy.ts';

/** By the value of the measurement the page offers. */
const files: Record<ToyName, Record<number, string>> = {
  dinosaur: { 8: horns8, 12: horns12, 16: horns16 },
  bee: { 2: stripes2, 3: stripes3, 4: stripes4 },
};
const loaded = new Map<string, Promise<Solid>>();

async function fetchToy(file: string): Promise<Solid> {
  const { ok, status, body } = await fetch(file);
  if (!ok || !body) throw new Error(`The toy's file: ${status}`);
  const unzipped = body.pipeThrough(new DecompressionStream('gzip'));
  return readToy(await new Response(unzipped).arrayBuffer());
}

export function loadToy(toy: ToyName, chosen: number): Promise<Solid> {
  const file = files[toy][chosen];
  if (!loaded.has(file)) {
    const built = fetchToy(file);
    // One that failed can be asked for again.
    built.catch(() => loaded.delete(file));
    loaded.set(file, built);
  }
  return loaded.get(file)!;
}
