import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  areaText,
  filamentText,
  lengthText,
  spokenLength,
  spokenSize,
  timeText,
} from '../src/lib/units.ts';

test('lengths have two decimals, and three under an inch', () => {
  assert.equal(lengthText(100, 'in'), '3.94 in');
  assert.equal(lengthText(101.6, 'in'), '4 in');
  assert.equal(lengthText(1.6, 'in'), '0.063 in');
  assert.equal(lengthText(25.4, 'in'), '1 in');
  assert.equal(lengthText(101.6, 'mm'), '101.6 mm');
  assert.equal(lengthText(2.032, 'mm'), '2.03 mm');
});

test('areas, sizes, filament and times read as they do in the app', () => {
  assert.equal(areaText(2760, 'in'), '4.28 sq in');
  assert.equal(areaText(20, 'in'), '0.031 sq in');
  assert.equal(areaText(250, 'mm'), '250 mm²');
  assert.equal(spokenSize([101.6, 63.5, 25.4], 'in'), '4 by 2.5 by 1 inches');
  assert.equal(spokenLength(2, 'mm'), '2 millimeters');
  assert.equal(filamentText(12.83, 'in'), '42.1 ft');
  assert.equal(filamentText(12.83, 'mm'), '12.83 m');
  assert.equal(timeText(3140), '52 min');
  assert.equal(timeText(7500), '2 h 5 min');
});
