/** Fetches a build of a toy, once, when somebody asks for it. */
import horns8 from '../assets/horned-dinosaur/horns-8.bin?url';
import horns12 from '../assets/horned-dinosaur/horns-12.bin?url';
import horns16 from '../assets/horned-dinosaur/horns-16.bin?url';
import stripes2 from '../assets/bumblebee/stripes-2.bin?url';
import stripes3 from '../assets/bumblebee/stripes-3.bin?url';
import stripes4 from '../assets/bumblebee/stripes-4.bin?url';
import type { Solid } from '../lib/solid.ts';
import { readToy, type ToyName } from '../lib/toy.ts';
import { once } from './fetched.ts';

/** By the value of the measurement the page offers. */
const files: Record<ToyName, Record<number, string>> = {
  dinosaur: { 8: horns8, 12: horns12, 16: horns16 },
  bee: { 2: stripes2, 3: stripes3, 4: stripes4 },
};
const load = once<Solid>(readToy);

export const loadToy = (toy: ToyName, chosen: number): Promise<Solid> => load(files[toy][chosen]);
