// Generates deterministic multi-seed golden traces from the root TypeScript engine
// for strict step-by-step Dart parity verification (sorted full legalMoves + full state fingerprint).
// Usage (from repo root): npx tsx app/tool/export_golden_traces.ts

import { writeFileSync, mkdirSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  applyAction,
  createGame,
  legalMoves,
  passTurn,
  gameWinners,
  type Action,
  type GameState,
} from '../../src/engine/index.ts';
import { CARDS } from '../../src/data/cards.ts';
import { makeRng } from '../../src/engine/rng.ts';
import { greedyPolicy, randomPolicy } from '../../src/ai/policies.ts';
import { ALL_PILES, PAYABLE_ORDER, COLOR_ORDER } from '../../src/engine/types.ts';

const __dirname = dirname(fileURLToPath(import.meta.url));
const outPath = resolve(__dirname, '../test/fixtures/golden_traces.json.gz');

function canonicalAction(a: Action): string {
  switch (a.type) {
    case 'TAKE_THREE':
      return `TAKE_THREE:${a.colors.join(',')}`;
    case 'TAKE_TWO':
      return `TAKE_TWO:${a.color}`;
    case 'RESERVE':
      return a.source.kind === 'board'
        ? `RESERVE:B:${a.source.cardId}`
        : `RESERVE:D:${a.source.pile}`;
    case 'BUY': {
      const p = a.payment
        ? PAYABLE_ORDER.map((t) => a.payment![t]).join(',')
        : '';
      return `BUY:${a.source.kind === 'board' ? 'B' : 'R'}:${a.source.cardId}:${p}`;
    }
    case 'DISCARD':
      return `DISCARD:${PAYABLE_ORDER.map((t) => a.tokens[t]).join(',')}`;
    case 'EVOLVE':
      return `EVOLVE:${a.fromCardId}->${a.toCardId}`;
    case 'END_TURN':
      return 'END_TURN';
  }
}

function stateFingerprint(s: GameState): string {
  const pool = PAYABLE_ORDER.map((t) => s.tokenPool[t]).join(',');
  const decks = ALL_PILES.map((k) => {
    const d = s.decks[k];
    const fu = d.faceUp.map((c) => c?.id ?? '_').join(',');
    const dp = d.drawPile.map((c) => c.id).join(',');
    return `${k}[${fu}|${dp}]`;
  }).join(';');
  const players = s.players
    .map((p) => {
      const tk = PAYABLE_ORDER.map((t) => p.tokens[t]).join(',');
      const bn = COLOR_ORDER.map((c) => p.bonuses[c]).join(',');
      const pur = p.purchased.map((c) => c.id).join(',');
      const res = p.reserved.map((c) => c.id).join(',');
      const evo = p.evolved.map((c) => c.id).join(',');
      return `${p.id}:${p.points}:tk(${tk}):bn(${bn}):pur(${pur}):res(${res}):evo(${evo})`;
    })
    .join('|');
  const winners = s.isGameOver ? gameWinners(s).map((w) => w.id).join(',') : '';
  return [
    `t=${s.turnNumber}`,
    `cur=${s.currentPlayerIndex}`,
    `lp=${s.lastProgressTurn}`,
    `end=${s.endTriggeredByPlayerIndex ?? 'n'}`,
    `over=${s.isGameOver ? 1 : 0}`,
    `win=${s.winnerId ?? 'n'}`,
    `ws=${winners}`,
    `disc=${s.awaitingDiscard ? 1 : 0}`,
    `evo=${s.awaitingEvolve ? 1 : 0}`,
    `pool=${pool}`,
    `decks=${decks}`,
    `players=${players}`,
  ].join('#');
}

const rngSamples = [1, 42, 0xdeadbeef].map((seed) => {
  const r = makeRng(seed);
  return { seed, ints1000: Array.from({ length: 32 }, () => r.int(1000)) };
});

const scenarios: Array<{
  seed: number;
  playerCount: number;
  policy: 'greedy' | 'random';
  evolveFromReserved: boolean;
}> = [];
for (let i = 0; i < 50; i++) {
  const playerCount = 2 + (i % 3); // 2, 3, 4
  const policy = i < 35 ? 'greedy' : 'random';
  const evolveFromReserved = i % 5 !== 0;
  scenarios.push({
    seed: 1001 + i * 7919,
    playerCount,
    policy,
    evolveFromReserved,
  });
}

const games = [];
let totalSteps = 0;

for (const sc of scenarios) {
  const players = Array.from({ length: sc.playerCount }, (_, idx) => ({
    id: `P${idx}`,
    name: `T${idx}`,
    isAI: true,
  }));
  let state = createGame({
    players,
    cards: CARDS,
    seed: sc.seed,
    config: { evolveFromReserved: sc.evolveFromReserved },
  });
  const policyRng = makeRng(sc.seed ^ 0xabcdef);
  const policy = sc.policy === 'greedy' ? greedyPolicy : randomPolicy;

  const initialFp = stateFingerprint(state);
  const steps: Array<{
    legal: string[];
    action: Action | null;
    fp: string;
  }> = [];

  let guard = 0;
  while (!state.isGameOver && guard++ < 1500) {
    const moves = legalMoves(state);
    const legal = moves.map(canonicalAction).sort();
    if (moves.length === 0) {
      state = passTurn(state);
      steps.push({ legal, action: null, fp: stateFingerprint(state) });
    } else {
      const action = policy(moves, state, policyRng);
      state = applyAction(state, action);
      steps.push({ legal, action, fp: stateFingerprint(state) });
    }
    totalSteps++;
  }

  if (!state.isGameOver) {
    throw new Error(`Game seed=${sc.seed} did not terminate within guard!`);
  }

  games.push({
    ...sc,
    initialFp,
    steps,
  });
}

mkdirSync(dirname(outPath), { recursive: true });
const rawJson = JSON.stringify({ rngSamples, games });
const gz = gzipSync(rawJson, { level: 9 });
writeFileSync(outPath, gz);
console.log(
  `Exported ${games.length} golden games (${totalSteps} steps, raw ${(rawJson.length / 1024).toFixed(0)} KB -> gz ${(gz.length / 1024).toFixed(0)} KB) -> ${outPath}`,
);
