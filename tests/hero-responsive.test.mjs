import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('landing hero scales type and bookshelf against viewport width and height', () => {
  const css = read('src/index.css');
  assert.match(css, /\.hero-section\s*\{[^}]*min-height:\s*min\(860px,\s*100svh\)/s);
  assert.match(css, /\.hero-section\s*\{[^}]*padding:\s*clamp\(84px,\s*11svh,\s*112px\)/s);
  assert.match(css, /\.hero-copy h1\s*\{[^}]*font-size:\s*clamp\(2\.35rem,\s*3\.45vw,\s*3\.8rem\)/s);
  assert.match(css, /\.hero-artwork\s*\{[^}]*--hero-stage-width:[^;]*calc\(\(100svh - 260px\) \* 1\.17\)/s);
  assert.match(css, /@media \(min-width: 821px\) and \(max-height: 780px\)/);
  assert.match(css, /@media \(max-width: 820px\)/);
  assert.match(css, /@media \(max-width: 700px\)/);
  assert.match(css, /@media \(max-width: 700px\) and \(max-height: 740px\)/);
});

test('all supported language copy wraps naturally and the marketplace counters remain rendered', () => {
  const translations = read('src/data/translations.ts');
  const typewriter = read('src/components/TypewriterText.tsx');
  const hero = read('src/components/HeroSection.tsx');
  const css = read('src/index.css');

  assert.match(translations, /code: 'fr'/);
  assert.match(translations, /headline: 'Lisez, vendez, achetez des livres, puis recommencez\.'/);
  assert.match(typewriter, /currentLang\.headline/);
  assert.match(typewriter, /currentLang\.supporting/);
  assert.match(css, /overflow-wrap:\s*anywhere/);
  assert.match(hero, /className="hero-statistics"/);
  assert.match(hero, /className="hero-stat"/);
  assert.match(css, /\.hero-statistics\s*\{[^}]*display:\s*flex/s);
  assert.doesNotMatch(css, /\.hero-statistics\s*\{[^}]*display:\s*none/s);
});
