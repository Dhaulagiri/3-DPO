import assert from 'node:assert/strict';
import { test } from 'node:test';
import { release, releaseCopy, released, type Text } from '../src/data/site.ts';

const words = (text: Text) =>
  text.map((piece) => (typeof piece === 'string' ? piece : piece.text)).join('');
const says = (isReleased: boolean) => {
  const { status, notes, guides } = releaseCopy(isReleased);
  return {
    all: [status, ...notes, ...guides.flatMap(({ steps }) => steps)].map(words).join('\n'),
    headings: guides.map(({ heading }) => heading),
  };
};
const noDownload = /nothing to download|no download/;

test('before a release the page says there is no download, and has no install steps', () => {
  const { all, headings } = says(false);
  assert.match(all, noDownload);
  assert.deepEqual(headings, []);
});

test('after a release the page has the install steps, and never says there is no download', () => {
  const { all, headings } = says(true);
  assert.doesNotMatch(all, noDownload);
  assert.doesNotMatch(all, /in development/);
  assert.deepEqual(headings, ['Install', 'Make your first design']);
});

test('the page shows the state the switch says', () => {
  assert.deepEqual(release, releaseCopy(released));
});
