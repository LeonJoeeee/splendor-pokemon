#!/usr/bin/env python3
"""Generates train/cpp/cards_data.hpp directly from src/data/cards.ts.

Usage:
  python3 train/scripts/gen_cpp_cards.py          # generate/overwrite
  python3 train/scripts/gen_cpp_cards.py --check  # exit 1 if drifted
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
TS_CARDS_PATH = REPO_ROOT / "src" / "data" / "cards.ts"
OUT_HPP_PATH = REPO_ROOT / "train" / "cpp" / "cards_data.hpp"

COLORS = ["red", "blue", "black", "pink", "yellow"]
PAYABLE = ["red", "blue", "black", "pink", "yellow", "master"]
KIND_MAP = {"normal": 0, "rare": 1, "legendary": 2}


def pile_index(card: dict) -> int:
    kind = card["kind"]
    if kind == "rare":
        return 3
    if kind == "legendary":
        return 4
    return int(card["stage"]) - 1  # 0, 1, 2


def render_hpp(cards: list[dict]) -> str:
    species_list = sorted({c["speciesId"] for c in cards})
    species_to_idx = {sp: i for i, sp in enumerate(species_list)}

    lines: list[str] = [
        "// GENERATED CODE — DO NOT MODIFY BY HAND.",
        "// Source: src/data/cards.ts via train/scripts/gen_cpp_cards.py",
        "#pragma once",
        "",
        "#include <array>",
        "#include <cstdint>",
        "",
        "namespace pokezero {",
        "",
        f"constexpr int kNumCards = {len(cards)};",
        f"constexpr int kNumSpecies = {len(species_list)};",
        "constexpr int kNumColors = 5;",
        "constexpr int kNumPayable = 6;",
        "constexpr int kNumPiles = 5;",
        "",
        "enum CardKind : uint8_t { kKindNormal = 0, kKindRare = 1, kKindLegendary = 2 };",
        "enum PileKey : uint8_t { kPileTier1 = 0, kPileTier2 = 1, kPileTier3 = 2, kPileRare = 3, kPileLegendary = 4 };",
        "",
        "struct CardDef {",
        "  int8_t index;",
        "  const char* id;",
        "  int8_t species_idx;",
        "  uint8_t kind;",
        "  uint8_t pile;",
        "  uint8_t stage;",
        "  int8_t cost[6];",
        "  int8_t bonus_color;",
        "  int8_t bonus_amount;",
        "  int8_t points;",
        "  int8_t evo_cost[5];",
        "  int8_t evolves_to_species;",
        "  bool can_evolve;",
        "};",
        "",
        f"inline constexpr std::array<CardDef, {len(cards)}> kCards = {{{{",
    ]

    for idx, c in enumerate(cards):
        sp_idx = species_to_idx[c["speciesId"]]
        kind = KIND_MAP[c["kind"]]
        pile = pile_index(c)
        stage = int(c["stage"])
        cost = [int(c["cost"].get(t, 0)) for t in PAYABLE]
        bonus_color = COLORS.index(c["bonus"])
        bonus_amount = int(c["bonusAmount"])
        pts = int(c["points"])
        evo_to_sp = c.get("evolvesToSpeciesId")
        evo_cost_raw = c.get("evolveCost") or {}
        evo_cost = [int(evo_cost_raw.get(col, 0)) for col in COLORS]
        can_evo = bool(evo_to_sp is not None and any(v > 0 for v in evo_cost))
        evo_to_idx = species_to_idx[evo_to_sp] if can_evo else -1
        cid = c["id"]

        cost_s = ", ".join(str(x) for x in cost)
        evo_s = ", ".join(str(x) for x in evo_cost)
        lines.append(
            f'  {{{idx}, "{cid}", {sp_idx}, {kind}, {pile}, {stage}, '
            f"{{{cost_s}}}, {bonus_color}, {bonus_amount}, {pts}, "
            f"{{{evo_s}}}, {evo_to_idx}, {'true' if can_evo else 'false'}}},"
        )

    lines.extend([
        "}};",
        "",
        "inline constexpr const char* kColorNames[5] = {\"red\", \"blue\", \"black\", \"pink\", \"yellow\"};",
        "inline constexpr const char* kPayableNames[6] = {\"red\", \"blue\", \"black\", \"pink\", \"yellow\", \"master\"};",
        "inline constexpr const char* kPileWireNames[5] = {\"1\", \"2\", \"3\", \"rare\", \"legendary\"};",
        "inline constexpr int kPileSlots[5] = {4, 4, 4, 1, 1};",
        "inline constexpr int kPileSlotOffsets[5] = {0, 4, 8, 12, 13};",
        "",
        "}  // namespace pokezero",
        "",
    ])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    ts_src = TS_CARDS_PATH.read_text(encoding="utf-8")
    m = re.search(r"export const CARDS: Card\[\] = (\[[\s\S]*\]);", ts_src)
    if not m:
        raise RuntimeError(f"Could not parse CARDS array from {TS_CARDS_PATH}")
    cards = json.loads(m.group(1))
    if len(cards) != 90:
        raise RuntimeError(f"Expected 90 cards, got {len(cards)}")

    rendered = render_hpp(cards)
    if args.check:
        if not OUT_HPP_PATH.exists():
            print(f"Missing {OUT_HPP_PATH}", file=sys.stderr)
            return 1
        existing = OUT_HPP_PATH.read_text(encoding="utf-8")
        if existing != rendered:
            print(f"{OUT_HPP_PATH} is out of sync with {TS_CARDS_PATH}", file=sys.stderr)
            return 1
        print(f"OK: {OUT_HPP_PATH} matches {TS_CARDS_PATH} (90 cards)")
        return 0

    OUT_HPP_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_HPP_PATH.write_text(rendered, encoding="utf-8")
    print(f"Generated {OUT_HPP_PATH} ({len(cards)} cards)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
