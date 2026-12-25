/** Fetches a build of the horned dinosaur, once, when somebody asks for it. */
import horns8 from '../assets/horned-dinosaur/horns-8.bin?url';
import horns12 from '../assets/horned-dinosaur/horns-12.bin?url';
import horns16 from '../assets/horned-dinosaur/horns-16.bin?url';
import type { Solid } from '../lib/solid.ts';
import { readToy, type HornLength } from '../lib/toy.ts';

const files: Record<HornLength, string> = { 8: horns8, 12: horns12, 16: horns16 };
const loaded = new Map<HornLength, Promise<Solid>>();

async function fetchToy(horns: HornLength): Promise<Solid> {
  const { ok, status, body } = await fetch(files[horns]);
  if (!ok || !body) throw new Error(`The dinosaur's file: ${status}`);
  const unzipped = body.pipeThrough(new DecompressionStream('gzip'));
  return readToy(await new Response(unzipped).arrayBuffer());
}

export function loadToy(horns: HornLength): Promise<Solid> {
  if (!loaded.has(horns)) {
    const toy = fetchToy(horns);
    // One that failed can be asked for again.
    toy.catch(() => loaded.delete(horns));
    loaded.set(horns, toy);
  }
  return loaded.get(horns)!;
}
