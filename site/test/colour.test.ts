import assert from 'node:assert/strict';
import { test } from 'node:test';
import { colourCopy, limits, printsInColour, shown, toyCopy } from '../src/data/site.ts';

const oneFilament = /one filament|one color/;

test('while the app prints one filament, nothing on the page is in several', () => {
  const { parts, asks, limit } = colourCopy(false);
  assert.match(limit, oneFilament);
  assert.deepEqual(parts.map(([name]) => name), ['tray', 'dinosaur']);
  assert.doesNotMatch(JSON.stringify([parts, asks]), /bee|stripe|yellow|black/i);
});

test('the bee and the one-filament limit are never shown together', () => {
  for (const inColour of [false, true]) {
    const { parts, asks, limit } = colourCopy(inColour);
    const hasBee = parts.some(([name]) => name === 'bee');
    assert.equal(hasBee, inColour);
    assert.equal(asks.some(({ id, part }) => id === 'bee' || part === 'bee'), hasBee);
    assert.equal(oneFilament.test(limit), !hasBee);
    assert.equal(/up to four colors/.test(limit), hasBee);
    // Nobody is offered a request about a part that cannot be shown.
    assert.ok(asks.every(({ part }) => parts.some(([name]) => name === part)));
  }
});

test('the dinosaur is in one color', () => {
  const { prompt, print, printSource } = toyCopy.dinosaur;
  assert.match(printSource, /one color/);
  assert.doesNotMatch(prompt, /green|cream|black/i);
  assert.equal(print.grams, 17.9);
});

test('the bee’s figures add up, and say what the color changes cost', () => {
  const { print, printSource } = toyCopy.bee;
  const sum = print.filaments.reduce((total, { grams }) => total + grams, 0);
  // Each is rounded to a tenth, so the sum can be a tenth out.
  assert.ok(Math.abs(sum - print.grams) < 0.15, `${sum}, not ${print.grams}`);
  for (const { colour, grams } of print.filaments)
    assert.ok(printSource.includes(`${grams.toFixed(1)}\u00a0g of ${colour}`), colour);
  assert.ok(printSource.includes(`${print.changes} times`));
  assert.ok(printSource.includes(`${print.wasted}\u00a0g`));
});

test('the page shows the state the switch says, all of it', () => {
  assert.deepEqual(shown, colourCopy(printsInColour));
  assert.ok(limits.items.includes(shown.limit));
  assert.ok(!limits.items.includes(colourCopy(!printsInColour).limit));
});
