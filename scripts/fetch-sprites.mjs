// Download the 55 Pokémon official illustrations referenced by src/data/cards.ts
// into public/sprites/ (same-origin serving for local/LAN Web runs).
// Artwork belongs to original rights holders; public/sprites/ is gitignored.
// Usage: npm run sprites
import { readFileSync, mkdirSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const txt = readFileSync(`${ROOT}/src/data/cards.ts`, 'utf8');
const ids = [...new Set([...txt.matchAll(/"dexId":\s*(\d+)/g)].map((m) => Number(m[1])))].filter(Boolean);
const dir = `${ROOT}/public/sprites`;
mkdirSync(dir, { recursive: true });

const sources = (id) => [
  `https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/other/official-artwork/${id}.png`,
  `https://cdn.jsdelivr.net/gh/PokeAPI/sprites@master/sprites/pokemon/other/official-artwork/${id}.png`,
];

let ok = 0, fail = 0;
for (const id of ids) {
  const out = `${dir}/${id}.png`;
  if (existsSync(out)) { ok++; continue; }
  let buf = null;
  for (const url of sources(id)) {
    try { const r = await fetch(url); if (r.ok) { buf = Buffer.from(await r.arrayBuffer()); break; } } catch { /* try next */ }
  }
  if (buf) { writeFileSync(out, buf); ok++; } else { fail++; console.error('FAIL', id); }
}
console.log(`sprites: ${ok}/${ids.length} ready, ${fail} failed -> ${dir}`);
