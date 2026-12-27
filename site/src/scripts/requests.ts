/**
 * Plays back a ready-made request: what was asked, the steps the app shows for
 * it, the change to the part, and the answer. It is a recording. Nothing is
 * sent, and what the answer says is worked out from the part on the page.
 */
import { requests } from '../data/site.ts';
import slices from '../data/slices.json' with { type: 'json' };
import { toys, type ToyName } from '../lib/toy.ts';
import { withMeasurement } from '../lib/tray.ts';
import { fromMm, lengthText } from '../lib/units.ts';
import {
  changeTray,
  currentChoice,
  currentQuality,
  currentTray,
  currentUnits,
  setQuality,
  showToy,
} from './demo.ts';

const { steps, answers } = requests;
const section = document.querySelector<HTMLElement>('[data-requests]')!;
const exchange = section.querySelector<HTMLElement>('[data-exchange]')!;

/** What a request does, or only an answer if there is nothing left to do. */
type Play = { steps?: string[]; change?: () => void | Promise<boolean>; answer: () => string };

const size = (mm: number) => lengthText(mm, currentUnits());

/** The next build of a toy one way or the other, or how to say there is none. */
function choose(
  toy: ToyName,
  by: 1 | -1,
  said: (now: number, before: number) => string,
  noMore: string,
): Play {
  const { values } = toys[toy].choice;
  const before = currentChoice(toy);
  const next = values[values.indexOf(before) + by];
  if (!next) return { answer: () => noMore };
  return {
    steps: steps.edit,
    change: () => showToy(toy, next),
    answer: () => said(next, before),
  };
}
const horns = (by: 1 | -1) =>
  choose(
    'dinosaur',
    by,
    (now, before) => answers.horns(size(now), size(before)),
    by > 0 ? answers.longest : answers.shortest,
  );
const stripes = (by: 1 | -1) =>
  choose('bee', by, answers.stripes, by > 0 ? answers.mostStripes : answers.fewestStripes);

const plays: Record<string, () => Play> = {
  dividers() {
    const before = currentTray();
    if (before.compartments === 1) return { answer: () => answers.noDividers };
    const after = withMeasurement(before, 'divider', fromMm(before.divider, 'in') + 0.04, 'in');
    if (after.divider <= before.divider) return { answer: () => answers.thickest };
    return {
      steps: steps.edit,
      change: () => changeTray(after),
      answer: () => answers.dividers(size(after.divider), size(before.divider)),
    };
  },
  compartment() {
    const before = currentTray();
    if (before.compartments >= 4)
      return { answer: () => answers.already(before.compartments) };
    return {
      steps: steps.edit,
      change: () => changeTray(withMeasurement(before, 'compartments', 4, 'in')),
      answer: () => answers.four,
    };
  },
  dinosaur: () => ({
    steps: steps.make,
    change: () => showToy('dinosaur', toys.dinosaur.choice.start),
    answer: () => answers.dinosaur(size(toys.dinosaur.size[1])),
  }),
  bee: () => ({
    steps: steps.make,
    change: () => showToy('bee', toys.bee.choice.start),
    answer: () => answers.bee(size(toys.bee.size[2])),
  }),
  bigger: () => horns(1),
  smaller: () => horns(-1),
  strong() {
    const { [currentQuality()]: before, strong } = slices.qualities;
    if (before === strong) return { answer: () => answers.alreadyStrong };
    return {
      steps: steps.strong,
      change: () => setQuality('strong'),
      answer: () => answers.strong([strong.walls, before.walls], [strong.infill, before.infill]),
    };
  },
  'more-stripes': () => stripes(1),
  'fewer-stripes': () => stripes(-1),
};

function add(kind: string, text: string) {
  const line = document.createElement('p');
  line.className = kind;
  line.textContent = text;
  exchange.append(line);
}

/** Goes up when another request, or the visitor's own change, takes over. */
let turn = 0;
const pause = (ms: number) =>
  matchMedia('(prefers-reduced-motion: reduce)').matches
    ? undefined
    : new Promise((done) => setTimeout(done, ms));

async function play(button: HTMLButtonElement) {
  const mine = ++turn;
  const { steps: shown = [], change, answer } = plays[button.dataset.request!]();
  exchange.replaceChildren();
  add('asked', button.textContent!.trim());
  for (const [i, step] of shown.entries()) {
    await pause(650);
    if (mine !== turn) return;
    if (i === shown.length - 1) {
      const isDone = await change?.();
      if (mine !== turn) return;
      if (isDone === false) return add('answer', answers.failed);
      // The buttons for the other part have gone, and one had the focus.
      if (button.hidden && (!document.activeElement || document.activeElement === document.body))
        section.querySelector<HTMLElement>('button:not([hidden])')?.focus({ preventScroll: true });
    }
    add('step', step);
  }
  await pause(450);
  if (mine === turn) add('answer', answer());
}

section.addEventListener('click', (event) => {
  const button = (event.target as Element).closest('button');
  if (button) play(button);
});
section.closest('[data-demo]')!.addEventListener('input', (event) => {
  // Looking at the layers changes nothing about the design.
  if (['shows', 'layer'].includes((event.target as HTMLInputElement).name)) return;
  turn++;
  exchange.replaceChildren();
});
