/**
 * Sizes as a person reads them, the way the app writes them: inches unless they
 * ask for millimetres, two decimals, three under an inch. Everything else on
 * the site keeps its lengths in millimetres.
 */
export type Units = 'in' | 'mm';

export const MM_PER_INCH = 25.4;

/** The side of one square of the grid under the part, in millimetres. */
export const gridSpacing = { in: MM_PER_INCH, mm: 10 } as const;

/** What is said aloud for a unit. */
const spokenUnit = { in: 'inches', mm: 'millimeters' } as const;

const rounded = (value: number, decimals: number) =>
  value.toLocaleString('en-US', { maximumFractionDigits: decimals });

export const fromMm = (mm: number, units: Units) =>
  units === 'in' ? mm / MM_PER_INCH : mm;
export const toMm = (value: number, units: Units) =>
  units === 'in' ? value * MM_PER_INCH : value;

export function lengthNumber(mm: number, units: Units): string {
  const value = fromMm(mm, units);
  return rounded(value, units === 'in' && Math.abs(value) < 0.9995 ? 3 : 2);
}

export const lengthText = (mm: number, units: Units) =>
  `${lengthNumber(mm, units)} ${units}`;
export const spokenLength = (mm: number, units: Units) =>
  `${lengthNumber(mm, units)} ${spokenUnit[units]}`;
export const spokenSize = (mm: readonly number[], units: Units) =>
  `${mm.map((side) => lengthNumber(side, units)).join(' by ')} ${spokenUnit[units]}`;

function areaNumber(mm2: number, units: Units): string {
  const value = units === 'in' ? mm2 / MM_PER_INCH ** 2 : mm2;
  // Two decimals of a very small area would say little.
  return value < 0.1
    ? value.toLocaleString('en-US', { maximumSignificantDigits: 2 })
    : rounded(value, 2);
}

export const areaText = (mm2: number, units: Units) =>
  `${areaNumber(mm2, units)} ${units === 'in' ? 'sq in' : 'mm²'}`;
export const spokenArea = (mm2: number, units: Units) =>
  `${areaNumber(mm2, units)} square ${spokenUnit[units]}`;

export const filamentText = (metres: number, units: Units) =>
  units === 'in'
    ? `${(metres / 0.3048).toFixed(1)} ft`
    : `${metres.toFixed(2)} m`;

export function timeText(seconds: number): string {
  const minutes = Math.round(seconds / 60);
  return minutes < 60
    ? `${minutes} min`
    : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}
