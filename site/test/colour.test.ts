import assert from 'node:assert/strict';
import { test } from 'node:test';
import { colourCopy, limits, toy, toyInColour } from '../src/data/site.ts';

const oneFilament = /one filament|one color/;

test('in one color the page keeps the one-filament limit and names no colors', () => {
  const { prompt, print, printSource, limit } = colourCopy(false);
  assert.match(limit, oneFilament);
  assert.match(printSource, oneFilament);
  assert.doesNotMatch(prompt, /green|cream|black/i);
  assert.equal(print.grams, 17.9);
});

test('in color the page never says it prints in one filament', () => {
  const { prompt, print, printSource, limit } = colourCopy(true);
  assert.doesNotMatch([prompt, printSource, limit].join('\n'), oneFilament);
  assert.match(limit, /up to four colors/);
  assert.match(prompt, /green/i);
  assert.ok('filaments' in print);
  // What the filaments use adds up to the total shown above them.
  const sum = print.filaments.reduce((total, { grams }) => total + grams, 0);
  assert.ok(Math.abs(sum - print.grams) < 0.05, `${sum}, not ${print.grams}`);
  for (const { colour, grams } of print.filaments)
    assert.ok(printSource.includes(`${grams}\u00a0g of ${colour}`), colour);
  assert.match(printSource, new RegExp(`${print.changes} times, and ${print.wasted}\u00a0g`));
});

test('the page shows the state the switch says, all of it', () => {
  const { prompt, print, printSource, limit } = colourCopy(toyInColour);
  assert.deepEqual([toy.prompt, toy.print, toy.printSource], [prompt, print, printSource]);
  assert.ok(limits.items.includes(limit));
  assert.ok(!limits.items.includes(colourCopy(!toyInColour).limit));
});
