#!/usr/bin/env python3
"""Compiles train/cpp/verify_golden.cpp and verifies 5,479-step TS Golden Oracle parity."""

from __future__ import annotations

import gzip
import json
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
GOLDEN_GZ = REPO_ROOT / "app" / "test" / "fixtures" / "golden_traces.json.gz"
CPP_SRC = REPO_ROOT / "train" / "cpp" / "verify_golden.cpp"
BIN_PATH = Path("/tmp/pokezero_verify_golden")

PAYABLE = ["red", "blue", "black", "pink", "yellow", "master"]


def canonical_action(a: dict | None) -> str:
    if a is None:
        return "PASS"
    t = a["type"]
    if t == "TAKE_THREE":
        return "TAKE_THREE:" + ",".join(a["colors"])
    if t == "TAKE_TWO":
        return "TAKE_TWO:" + a["color"]
    if t == "RESERVE":
        src = a["source"]
        if src["kind"] == "board":
            return f"RESERVE:B:{src['cardId']}"
        return f"RESERVE:D:{src['pile']}"
    if t == "BUY":
        src = a["source"]
        pay = a.get("payment")
        p_str = ",".join(str(pay[k]) for k in PAYABLE) if pay else ""
        return f"BUY:{'B' if src['kind'] == 'board' else 'R'}:{src['cardId']}:{p_str}"
    if t == "DISCARD":
        return "DISCARD:" + ",".join(str(a["tokens"][k]) for k in PAYABLE)
    if t == "EVOLVE":
        return f"EVOLVE:{a['fromCardId']}->{a['toCardId']}"
    if t == "END_TURN":
        return "END_TURN"
    raise ValueError(f"Unknown action: {a}")


def main() -> int:
    # 1. Verify cards_data.hpp is in sync with src/data/cards.ts
    subprocess.run(
        [sys.executable, str(REPO_ROOT / "train" / "scripts" / "gen_cpp_cards.py"), "--check"],
        check=True,
    )

    # 2. Compile with strict warnings
    subprocess.run(
        [
            "g++",
            "-std=c++17",
            "-O3",
            "-Wall",
            "-Wextra",
            "-Werror",
            str(CPP_SRC),
            "-o",
            str(BIN_PATH),
        ],
        check=True,
    )

    # 3. Stream decompressed golden traces to verify_golden
    data = json.loads(gzip.decompress(GOLDEN_GZ.read_bytes()).decode("utf-8"))
    lines: list[str] = []
    for sample in data["rngSamples"]:
        ints = ",".join(str(x) for x in sample["ints1000"])
        lines.append(f"RNG\t{sample['seed']}\t{ints}")

    for game in data["games"]:
        evo_res = "1" if game["evolveFromReserved"] else "0"
        lines.append(
            f"GAME\t{game['seed']}\t{game['playerCount']}\t{evo_res}\t{game['initialFp']}"
        )
        for step in game["steps"]:
            legal = ";".join(step["legal"])
            act = canonical_action(step["action"])
            lines.append(f"STEP\t{legal}\t{act}\t{step['fp']}")

    payload = "\n".join(lines) + "\n"
    proc = subprocess.run(
        [str(BIN_PATH)],
        input=payload,
        text=True,
        check=False,
    )
    return proc.returncode


if __name__ == "__main__":
    raise SystemExit(main())
