import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';

// What Vercel sends with every file (vercel.json), and whether the pages as built can live with it.
// The pages are read from dist, so this runs after `pnpm build`.

const sent = new Map<string, string>(
  JSON.parse(readFileSync(new URL('../vercel.json', import.meta.url), 'utf8')).headers[0].headers.map(
    ({ key, value }: { key: string; value: string }) => [key, value],
  ),
);
const policy = new Map(
  (sent.get('Content-Security-Policy') ?? '').split(';').map((directive) => {
    const [name, ...sources] = directive.trim().split(/\s+/);
    return [name, sources] as const;
  }),
);

test('every file is sent with the headers that keep the page to itself', () => {
  assert.deepEqual(policy.get('default-src'), ["'self'"]);
  assert.deepEqual(policy.get('script-src'), ["'self'"], 'no inline script and none from elsewhere');
  assert.deepEqual(policy.get('object-src'), ["'none'"]);
  assert.deepEqual(policy.get('base-uri'), ["'self'"]);
  assert.deepEqual(policy.get('frame-ancestors'), ["'none'"]);
  assert.equal(sent.get('X-Content-Type-Options'), 'nosniff');
  assert.equal(sent.get('X-Frame-Options'), 'DENY');
  assert.equal(sent.get('Referrer-Policy'), 'strict-origin-when-cross-origin');
});

test('the pages as built need nothing the headers refuse', () => {
  const dist = new URL('../dist/', import.meta.url);
  assert.ok(existsSync(dist), 'there is no dist: run `pnpm build` first');
  const pages = readdirSync(dist).filter((name) => name.endsWith('.html'));
  assert.ok(pages.includes('index.html'));
  for (const name of pages) {
    const page = readFileSync(new URL(name, dist), 'utf8');
    const found = (pattern: RegExp) => [...page.matchAll(pattern)].map((match) => match[0].slice(0, 80));
    assert.deepEqual(found(/<script(?![^>]*\bsrc=)[^>]*>/g), [], `${name} has a script written into the page`);
    assert.deepEqual(found(/<[^>]+\son[a-z]+="/g), [], `${name} has a handler written into the page`);
    assert.deepEqual(found(/<[^>]+\sstyle="/g), [], `${name} has a style attribute`);
    assert.deepEqual(
      found(/<(?:script|img|source|iframe|video|audio|embed|object)[^>]+(?:src|srcset|data)="(?:https?:)?\/\/[^"]*/g),
      [],
      `${name} loads something from another site`,
    );
    assert.deepEqual(
      found(/<link[^>]+rel="(?:stylesheet|preload|modulepreload|icon)"[^>]+href="(?:https?:)?\/\/[^"]*/g),
      [],
      `${name} loads something from another site`,
    );
  }
});
