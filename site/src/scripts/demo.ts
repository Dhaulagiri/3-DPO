/**
 * Makes the hero's parts adjustable. This file is small and comes with the
 * page: it keeps which part is shown, its measurements, the units and the
 * selected face, and writes everything that says something about them. The 3D
 * view is fetched later, and without it the sliders change the tray's flat
 * drawing instead. A toy is fetched when somebody picks it.
 */
import { drawTray } from '../lib/drawing.ts';
import {
  faceArea,
  faceChanges,
  faceName,
  spokenFace,
  type Solid,
} from '../lib/solid.ts';
import {
  choiceText,
  sizeOfBox,
  spokenChoice,
  toyLabel,
  toys,
  type ToyName,
} from '../lib/toy.ts';
import {
  buildTray,
  describeTray,
  isStartingTray,
  measurementNames,
  measurements,
  rangeOf,
  startingTray,
  withMeasurement,
  type Measurement,
} from '../lib/tray.ts';
import {
  filamentText,
  fromMm,
  gridSpacing,
  lengthNumber,
  lengthText,
  spokenLength,
  timeText,
  type Units,
} from '../lib/units.ts';
import type { ViewName } from '../lib/camera.ts';
import { demo, shown, toyCopy } from '../data/site.ts';
import type { View } from './view.ts';

const root = document.querySelector<HTMLElement>('[data-demo]')!;
const find = <T extends Element = HTMLElement>(selector: string) =>
  root.querySelector<T>(selector)!;

const canvas = find<HTMLCanvasElement>('[data-canvas]');
const caption = find('[data-caption]');

export type Part = 'tray' | ToyName;
const shownToys = shown.parts.map(([name]) => name).filter((name) => name !== 'tray');

let part: Part = 'tray';
let tray = startingTray;
/** Which build of each toy is in the view, or was last. */
const chosen = { dinosaur: toys.dinosaur.choice.start, bee: toys.bee.choice.start };
let units: Units = 'in';
let solid: Solid = buildTray(tray);
let selected: string | undefined;
let view: View | undefined;

const labelOf = (name: string) =>
  part === 'tray' ? measurements[name as Measurement].label : toyLabel(part, name);
const describe = () =>
  part === 'tray'
    ? describeTray(tray, units)
    : toys[part].describe(sizeOfBox(solid.box), chosen[part], units);
const selectedFace = () => solid.faces.find(({ id }) => id === selected);

/** Tells a screen reader, politely, once things have stopped moving. */
let saying = 0;
function say(text: string) {
  clearTimeout(saying);
  saying = window.setTimeout(() => {
    find('[data-status]').textContent = text;
  }, 700);
}

function writeSelection() {
  const face = selectedFace();
  find('[data-hint]').hidden = Boolean(face);
  find('[data-selected]').hidden = !face;
  if (face) {
    find('[data-face-name]').textContent = faceName(face, units);
    find('[data-face-detail]').textContent =
      `${faceArea(face, units)}. ${faceChanges(face, labelOf)}`;
  }
  for (const row of root.querySelectorAll<HTMLElement>('[data-measurement]')) {
    row.toggleAttribute(
      'data-marked',
      Boolean(face?.changedBy.includes(row.dataset.measurement!)),
    );
  }
}

function select(id: string | undefined) {
  if (id === selected) return;
  selected = id;
  view?.select(id);
  writeSelection();
  const face = selectedFace();
  say(
    face
      ? `Selected: ${spokenFace(solid, face, units)}. ${faceChanges(face, labelOf)}`
      : 'Selection cleared.',
  );
}

/** Two parts can have a measurement of the same name. */
const valueOf = (of: Part, name: string) =>
  find(`[data-only="${of}"] [data-measurement="${name}"] [data-value]`);

function writeSliders() {
  for (const name of measurementNames) {
    const input = find<HTMLInputElement>(`[name="${name}"]`);
    const { min, max, step } = rangeOf(name, tray, units);
    Object.assign(input, { min: String(min), max: String(max), step: String(step) });
    const isCount = name === 'compartments';
    const value = tray[name];
    input.value = String(isCount ? value : fromMm(value, units).toFixed(4));
    input.setAttribute(
      'aria-valuetext',
      isCount ? String(value) : spokenLength(value, units),
    );
    valueOf('tray', name).textContent = isCount
      ? String(value)
      : lengthNumber(value, units);
  }
  for (const toy of shownToys) {
    const { measurements: all, choice } = toys[toy];
    // A toy's slider moves between the builds there are.
    const slider = find<HTMLInputElement>(`[name="${choice.name}"]`);
    slider.value = String(choice.values.indexOf(chosen[toy]));
    slider.setAttribute('aria-valuetext', spokenChoice(toy, chosen[toy], units));
    for (const { name, value } of all)
      valueOf(toy, name).textContent =
        name === choice.name ? choiceText(toy, chosen[toy], units) : lengthNumber(value, units);
  }
}

function writeFigures() {
  const { print, printSource, printStale, reset } = part === 'tray' ? demo : toyCopy[part];
  find('[data-figure="time"]').textContent = timeText(print.seconds);
  find('[data-figure="weight"]').textContent = `${print.grams.toFixed(1)} g`;
  find('[data-figure="filament"]').textContent = filamentText(print.metres, units);
  find('[data-print-source]').textContent = printSource;

  const isReal = part === 'tray' ? isStartingTray(tray) : chosen[part] === toys[part].choice.start;
  find('[data-print-real]').hidden = !isReal;
  find('[data-print-stale]').hidden = isReal;
  find('[data-stale-note]').textContent = printStale;
  find('[data-reset]').textContent = reset;
}

/** Everything that follows from the part, its measurements and the units. */
function write(fits = false) {
  find('[data-description]').textContent = describe();
  const { low, high } = solid.box;
  const sides = [...high.map((end, i) => end - low[i]), gridSpacing[units]];
  ['width', 'depth', 'height', 'grid'].forEach((name, i) => {
    find(`[data-size="${name}"]`).textContent = lengthText(sides[i], units);
  });
  writeSliders();
  writeFigures();
  writeSelection();
  if (view) view.show(solid, units, fits, part === 'tray' ? undefined : toys[part].from);
  else drawFlat();
}

function drawFlat() {
  find('[data-drawing-part]').innerHTML = drawTray(tray, units);
  find('[data-drawing]').setAttribute('aria-label', describeTray(tray, units));
}

/** Shows a solid that has just been built or fetched. */
function show(next: Solid, fits = false) {
  solid = next;
  if (selected && (fits || !selectedFace())) {
    // Another part's face, or its compartment is gone.
    selected = undefined;
    view?.select(undefined);
  }
  write(fits);
}

export function changeTray(next: typeof tray) {
  const before = tray;
  tray = next;
  if (part !== 'tray') turnTo('tray');
  else show(buildTray(tray));
  const tighter =
    tray.radius < before.radius && tray.wall < before.wall
      ? ' The corners are tighter too, as thinner walls need.'
      : '';
  say(describe() + tighter);
}
export const currentTray = () => tray;
export const currentUnits = () => units;

/** Puts one of the parts in the view, from its usual corner. */
function turnTo(next: Part) {
  part = next;
  root.dataset.part = part;
  find<HTMLInputElement>(`[name="part"][value="${part}"]`).checked = true;
  find('[data-prompt]').textContent = (part === 'tray' ? demo : toyCopy[part]).prompt;
  for (const own of root.querySelectorAll<HTMLElement>('[data-only]'))
    own.hidden = own.dataset.only !== part;
  if (part === 'tray') show(buildTray(tray), true);
}

export function showTray() {
  asked = undefined;
  writeCaption();
  turnTo('tray');
  say(describe());
}

/** The build that was asked for last, as an earlier one may arrive after it. */
let asked: string | undefined;

/** Resolves to whether this build of a toy is now in the view. */
export async function showToy(toy: ToyName, next: number): Promise<boolean> {
  const mine = (asked = `${toy} ${next}`);
  const isNew = part !== toy;
  if (isNew) caption.textContent = toyCopy[toy].loading;
  try {
    const { loadToy } = await import('./toy.ts');
    const built = await loadToy(toy, next);
    if (asked !== mine) return false;
    writeCaption();
    chosen[toy] = next;
    if (isNew) turnTo(toy);
    show(built, isNew);
    say(describe());
    return true;
  } catch {
    if (asked !== mine) return false;
    write(); // Puts the slider back.
    find<HTMLInputElement>(`[name="part"][value="${part}"]`).checked = true;
    caption.textContent = isNew ? toyCopy[toy].failed : toyCopy[toy].choiceFailed;
    say(caption.textContent);
    return false;
  }
}
/** Which build of a toy the page shows, or would. */
export const currentChoice = (toy: ToyName) => chosen[toy];

function writeCaption() {
  const isLive = root.hasAttribute('data-live');
  caption.textContent = (isLive ? caption.dataset.live : caption.dataset.flat)!;
}

root.addEventListener('input', (event) => {
  const { name, value, valueAsNumber } = event.target as HTMLInputElement;
  if (name === 'units') {
    units = value as Units;
    write();
  } else if (name === 'part') {
    if (value === 'tray') showTray();
    else showToy(value as ToyName, chosen[value as ToyName]);
  } else if (part !== 'tray') {
    showToy(part, toys[part].choice.values[valueAsNumber]);
  } else {
    changeTray(withMeasurement(tray, name as Measurement, valueAsNumber, units));
  }
});
find('[data-controls]').addEventListener('submit', (event) =>
  event.preventDefault(),
);
find('[data-reset]').addEventListener('click', () => {
  const first = part === 'tray' ? measurementNames[0] : toys[part].choice.name;
  if (part === 'tray') changeTray(startingTray);
  else showToy(part, toys[part].choice.start);
  // The button goes, and the focus should not go with it.
  find(`[name="${first}"]`).focus({ preventScroll: true });
});

find('[data-clear]').addEventListener('click', () => {
  select(undefined);
  canvas.focus({ preventScroll: true });
});
root.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape' || !selected) return;
  if (find('[data-selected]').contains(document.activeElement)) canvas.focus();
  select(undefined);
});

write();
root.dataset.ready = '';

// The 3D view comes in a file of its own, once the page has been drawn and the
// tray is on screen.
async function loadView() {
  try {
    const { startView, TILT, TURN, ZOOM_STEP } = await import('./view.ts');
    const started = startView({
      canvas,
      marks: find<SVGElement>('[data-marks]'),
      onPick: select,
      onLive(live) {
        root.toggleAttribute('data-live', live);
        writeCaption();
        // Only the tray has a flat drawing.
        if (!live && part !== 'tray') showTray();
        if (!live) drawFlat();
      },
    });
    const turns: Record<string, () => void> = {
      left: () => started.turn(TURN * 2, 0),
      right: () => started.turn(-TURN * 2, 0),
      up: () => started.turn(0, TILT * 2),
      down: () => started.turn(0, -TILT * 2),
      in: () => started.zoom(ZOOM_STEP),
      out: () => started.zoom(1 / ZOOM_STEP),
    };
    root.addEventListener('click', (event) => {
      const button = (event.target as Element).closest('button');
      if (button?.dataset.turn) turns[button.dataset.turn]();
      const name = button?.dataset.look;
      if (name === 'fit') started.fit();
      else if (name) started.look(name as ViewName);
    });
    view = started;
    view.show(solid, units);
  } catch {
    caption.textContent = caption.dataset.flat!;
  }
}
const nearby = new IntersectionObserver((entries) => {
  if (!entries.some(({ isIntersecting }) => isIntersecting)) return;
  nearby.disconnect();
  requestAnimationFrame(() => setTimeout(loadView));
});
nearby.observe(find('[data-stage]'));
