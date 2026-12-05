#!/usr/bin/env python3
"""Procedural copyright-free 16-bit retro-warm BGM & SFX synthesizer for Splendor: Pokémon.

Generates 100% original procedural audio assets (zero copyrighted melodies or samples):
- 3 seamless OGG Vorbis BGM loops (`bgm_lobby.ogg`, `bgm_table.ogg`, `bgm_final_round.ogg`)
- 10 crisp 22.05 kHz mono 16-bit WAV SFX (`sfx_*.wav`)

Requires only Python stdlib + numpy + ffmpeg.
"""

from __future__ import annotations

import math
import subprocess
import tempfile
import wave
from pathlib import Path

import numpy as np

SR_BGM = 22050
SR_SFX = 22050
OUT_DIR = Path(__file__).resolve().parents[1] / "assets" / "audio"


def midi_to_hz(note: float) -> float:
    return 440.0 * (2.0 ** ((note - 69.0) / 12.0))


def write_wav_mono16(path: Path, samples: np.ndarray, sr: int) -> None:
    peak = float(np.max(np.abs(samples))) if samples.size > 0 else 1.0
    if peak > 0.96:
        samples = samples * (0.94 / peak)
    pcm = np.clip(samples * 32767.0, -32768, 32767).astype(np.int16)
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm.tobytes())


def encode_ogg(samples: np.ndarray, out_path: Path, sr: int = SR_BGM, quality: int = 2) -> None:
    # Subtle 12ms cross-edge fade for guaranteed click-free seamless looping
    fade = min(int(sr * 0.012), samples.size // 8)
    if fade > 0:
        ramp = np.linspace(0.0, 1.0, fade, dtype=np.float64)
        samples = samples.copy()
        samples[:fade] *= ramp
        samples[-fade:] *= ramp[::-1]

    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tf:
        tmp_wav = Path(tf.name)
    try:
        write_wav_mono16(tmp_wav, samples, sr)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [
                "ffmpeg",
                "-y",
                "-loglevel",
                "error",
                "-i",
                str(tmp_wav),
                "-c:a",
                "libvorbis",
                "-q:a",
                str(quality),
                str(out_path),
            ],
            check=True,
        )
    finally:
        tmp_wav.unlink(missing_ok=True)


# ---------------- Waveform Primitives ----------------
def osc_warm_pulse(phase: np.ndarray, duty: float = 0.35) -> np.ndarray:
    """Band-softened retro pulse wave (2-harmonic warm tone, never harsh)."""
    return (
        0.65 * np.sin(phase)
        + 0.25 * np.sin(2.0 * phase + duty * math.pi)
        + 0.12 * np.sin(3.0 * phase)
        + 0.05 * np.sin(5.0 * phase)
    )


def osc_triangle(phase: np.ndarray) -> np.ndarray:
    return (2.0 / math.pi) * np.arcsin(np.sin(phase))


def osc_bell(phase: np.ndarray) -> np.ndarray:
    return 0.65 * np.sin(phase) + 0.25 * np.sin(2.0 * phase) + 0.12 * np.sin(4.0 * phase)


def adsr_env(n: int, sr: int, attack: float = 0.008, decay: float = 0.06, sustain: float = 0.55, release: float = 0.04) -> np.ndarray:
    a = min(n, max(1, int(sr * attack)))
    d = min(n - a, max(1, int(sr * decay)))
    r = min(n, max(1, int(sr * release)))
    s = max(0, n - a - d - r)
    parts = [
        np.linspace(0.0, 1.0, a, endpoint=False),
        np.linspace(1.0, sustain, d, endpoint=False),
        np.full(s, sustain),
        np.linspace(sustain, 0.0, r),
    ]
    env = np.concatenate(parts)
    if env.size < n:
        env = np.pad(env, (0, n - env.size))
    return env[:n]


def add_note(
    buf: np.ndarray,
    sr: int,
    start_sec: float,
    dur_sec: float,
    midi: float,
    amp: float,
    voice: str = "pulse",
    release: float = 0.045,
) -> None:
    i0 = int(round(start_sec * sr))
    n = int(round(dur_sec * sr))
    if n <= 4 or i0 >= buf.size:
        return
    i1 = min(buf.size, i0 + n)
    m = i1 - i0
    t = np.arange(m, dtype=np.float64) / sr
    hz = midi_to_hz(midi)
    phase = 2.0 * math.pi * hz * t
    if voice == "pulse":
        vib = 1.0 + 0.003 * np.sin(2.0 * math.pi * 5.2 * t)
        sig = osc_warm_pulse(2.0 * math.pi * hz * t * vib)
        env = adsr_env(m, sr, attack=0.010, decay=0.08, sustain=0.52, release=release)
    elif voice == "tri":
        sig = osc_triangle(phase)
        env = adsr_env(m, sr, attack=0.006, decay=0.05, sustain=0.72, release=release)
    elif voice == "bell":
        sig = osc_bell(phase)
        env = np.exp(-t * 6.5) * np.minimum(1.0, t / 0.006)
    else:
        sig = np.sin(phase)
        env = adsr_env(m, sr, attack=0.008, decay=0.06, sustain=0.6, release=release)
    buf[i0:i1] += sig * env * amp


def add_percussion(buf: np.ndarray, sr: int, start_sec: float, kind: str, amp: float, rng: np.random.Generator) -> None:
    i0 = int(round(start_sec * sr))
    if i0 >= buf.size:
        return
    if kind == "kick":
        n = min(buf.size - i0, int(sr * 0.095))
        t = np.arange(n, dtype=np.float64) / sr
        freq = 125.0 * np.exp(-t * 28.0) + 42.0
        phase = 2.0 * math.pi * np.cumsum(freq) / sr
        sig = np.sin(phase) * np.exp(-t * 22.0)
        buf[i0 : i0 + n] += sig * amp
    elif kind == "hat":
        n = min(buf.size - i0, int(sr * 0.035))
        t = np.arange(n, dtype=np.float64) / sr
        noise = rng.standard_normal(n)
        # Simple high-pass difference filter for crisp chiptune hat
        hp = np.diff(noise, prepend=0.0)
        buf[i0 : i0 + n] += hp * np.exp(-t * 85.0) * amp * 0.45
    elif kind == "snare":
        n = min(buf.size - i0, int(sr * 0.08))
        t = np.arange(n, dtype=np.float64) / sr
        noise = rng.standard_normal(n)
        body = np.sin(2.0 * math.pi * 190.0 * t) * np.exp(-t * 36.0)
        buf[i0 : i0 + n] += (noise * np.exp(-t * 32.0) * 0.5 + body * 0.6) * amp


# ---------------- 3 Original Seamless BGM Loops ----------------
def build_bgm_lobby() -> np.ndarray:
    """Cozy sunny pentatonic town theme (108 BPM, 8 bars = ~17.8s)."""
    bpm = 108.0
    step = 60.0 / bpm / 2.0  # eighth note
    total_steps = 64  # 8 bars of 4/4
    buf = np.zeros(int(round(total_steps * step * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(101)

    # Chord progression: Cmaj7 - Am7 - Fmaj7 - G6 (repeated twice with gentle variation)
    chords = [
        (48, [60, 64, 67, 71]),  # C
        (45, [57, 60, 64, 67]),  # Am
        (41, [53, 57, 60, 64]),  # F
        (43, [55, 59, 62, 67]),  # G
        (48, [60, 64, 67, 72]),  # C
        (45, [57, 60, 64, 69]),  # Am
        (41, [53, 57, 60, 67]),  # Fadd9
        (43, [55, 59, 62, 67]),  # G
    ]
    # Original relaxed melody (step_idx, midi, len_steps)
    melody = [
        (0, 72, 2), (2, 74, 1), (3, 76, 2), (5, 79, 2), (7, 76, 1),
        (8, 74, 2), (10, 72, 2), (12, 69, 3), (15, 72, 1),
        (16, 74, 2), (18, 76, 1), (19, 74, 2), (21, 72, 2), (23, 69, 1),
        (24, 67, 3), (28, 71, 2), (30, 74, 2),
        (32, 76, 2), (34, 79, 2), (36, 81, 2), (38, 79, 2),
        (40, 76, 2), (42, 74, 1), (43, 72, 2), (45, 74, 3),
        (48, 72, 2), (50, 74, 1), (51, 76, 2), (53, 72, 2), (55, 69, 1),
        (56, 71, 3), (60, 74, 2), (62, 72, 2),
    ]
    for bar, (bass, arp) in enumerate(chords):
        b0 = bar * 8
        add_note(buf, SR_BGM, b0 * step, 3.6 * step, bass, 0.22, voice="tri")
        add_note(buf, SR_BGM, (b0 + 4) * step, 3.6 * step, bass + 7, 0.16, voice="tri")
        for s in range(8):
            note = arp[s % len(arp)]
            add_note(buf, SR_BGM, (b0 + s) * step, 0.9 * step, note, 0.085, voice="bell")
        if bar % 2 == 1:
            add_percussion(buf, SR_BGM, (b0 + 6) * step, "hat", 0.05, rng)

    for s_idx, midi, dur in melody:
        add_note(buf, SR_BGM, s_idx * step, dur * step * 0.92, midi, 0.21, voice="pulse")

    return buf * 0.72


def build_bgm_table() -> np.ndarray:
    """Upbeat adventurous strategy theme (124 BPM, 16 bars = ~31s)."""
    bpm = 124.0
    step = 60.0 / bpm / 2.0  # eighth note
    total_steps = 128
    buf = np.zeros(int(round(total_steps * step * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(202)

    # G major adventurous progression (16 bars)
    chords = [
        (43, [62, 67, 71, 74]),  # G
        (42, [62, 66, 69, 74]),  # D/F#
        (40, [59, 64, 67, 71]),  # Em
        (38, [57, 62, 66, 69]),  # D
        (48, [60, 64, 67, 72]),  # C
        (43, [59, 62, 67, 71]),  # G
        (45, [57, 60, 64, 69]),  # Am
        (38, [57, 62, 66, 69]),  # D
    ] * 2

    # Section A (bars 0..7) + Section B lift (bars 8..15)
    melody = [
        # A
        (0, 74, 1.5), (2, 76, 1), (3, 79, 2), (5, 78, 1), (6, 74, 2),
        (8, 76, 1.5), (10, 74, 1), (11, 71, 2), (14, 74, 2),
        (16, 76, 1.5), (18, 79, 1.5), (20, 81, 2), (22, 79, 2),
        (24, 78, 3), (28, 76, 1), (29, 74, 2), (31, 71, 1),
        (32, 72, 2), (34, 74, 1), (35, 76, 2), (37, 79, 2), (39, 76, 1),
        (40, 74, 2), (42, 71, 2), (44, 74, 3),
        (48, 72, 1.5), (50, 76, 1.5), (52, 74, 2), (54, 72, 2),
        (56, 74, 4), (60, 78, 2), (62, 76, 2),
        # B (higher heroic motif)
        (64, 79, 2), (66, 81, 1), (67, 83, 2), (69, 81, 1), (70, 79, 2),
        (72, 78, 2), (74, 76, 1), (75, 74, 3), (78, 76, 2),
        (80, 79, 2), (82, 83, 2), (84, 86, 2), (86, 83, 2),
        (88, 81, 3), (92, 79, 2), (94, 78, 2),
        (96, 76, 2), (98, 79, 2), (100, 81, 2), (102, 79, 2),
        (104, 76, 2), (106, 74, 2), (108, 71, 3),
        (112, 72, 1.5), (114, 74, 1.5), (116, 76, 2), (118, 79, 2),
        (120, 78, 3), (124, 76, 2), (126, 74, 2),
    ]

    for bar, (bass, arp) in enumerate(chords):
        b0 = bar * 8
        # Bouncy root-fifth bass line
        add_note(buf, SR_BGM, (b0 + 0) * step, 1.7 * step, bass, 0.23, voice="tri")
        add_note(buf, SR_BGM, (b0 + 2) * step, 1.2 * step, bass + 12, 0.14, voice="tri")
        add_note(buf, SR_BGM, (b0 + 4) * step, 1.7 * step, bass + 7, 0.20, voice="tri")
        add_note(buf, SR_BGM, (b0 + 6) * step, 1.4 * step, bass + 12, 0.14, voice="tri")

        for s in range(8):
            add_note(buf, SR_BGM, (b0 + s) * step, 0.75 * step, arp[s % 4], 0.075, voice="bell")

        add_percussion(buf, SR_BGM, (b0 + 0) * step, "kick", 0.22, rng)
        add_percussion(buf, SR_BGM, (b0 + 4) * step, "kick", 0.18, rng)
        add_percussion(buf, SR_BGM, (b0 + 2) * step, "hat", 0.08, rng)
        add_percussion(buf, SR_BGM, (b0 + 6) * step, "hat", 0.08, rng)
        if bar % 2 == 1:
            add_percussion(buf, SR_BGM, (b0 + 7) * step, "hat", 0.06, rng)

    for s_idx, midi, dur in melody:
        add_note(buf, SR_BGM, s_idx * step, dur * step * 0.88, midi, 0.22, voice="pulse")

    return buf * 0.72


def build_bgm_final_round() -> np.ndarray:
    """Urgent high-tempo final-round sprint theme (148 BPM, 8 bars = ~13s)."""
    bpm = 148.0
    step = 60.0 / bpm / 2.0  # eighth note
    total_steps = 64
    buf = np.zeros(int(round(total_steps * step * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(303)

    chords = [
        (38, [62, 65, 69, 74]),  # Dm
        (38, [62, 65, 69, 74]),  # Dm
        (46, [58, 62, 65, 70]),  # Bb
        (48, [60, 64, 67, 72]),  # C
        (38, [62, 65, 69, 74]),  # Dm
        (43, [58, 62, 67, 70]),  # Gm
        (46, [58, 62, 65, 70]),  # Bb
        (45, [57, 61, 64, 69]),  # A7 tension -> loops cleanly into Dm!
    ]
    melody = [
        (0, 74, 1), (1, 77, 1), (2, 81, 2), (4, 79, 1), (5, 77, 1), (6, 76, 2),
        (8, 74, 2), (10, 77, 1), (11, 79, 2), (13, 81, 3),
        (16, 82, 2), (18, 81, 1), (19, 79, 2), (21, 77, 1), (22, 74, 2),
        (24, 76, 2), (26, 79, 2), (28, 84, 2), (30, 81, 2),
        (32, 86, 2), (34, 84, 1), (35, 81, 2), (37, 79, 1), (38, 77, 2),
        (40, 79, 2), (42, 82, 2), (44, 81, 2), (46, 79, 2),
        (48, 77, 1.5), (50, 79, 1.5), (52, 81, 2), (54, 82, 2),
        (56, 81, 2), (58, 79, 1), (59, 76, 2), (61, 73, 3),
    ]

    for bar, (bass, arp) in enumerate(chords):
        b0 = bar * 8
        for s in range(8):
            oct_off = 12 if (s % 2 == 1) else 0
            add_note(buf, SR_BGM, (b0 + s) * step, 0.8 * step, bass + oct_off, 0.20, voice="tri")
            add_note(buf, SR_BGM, (b0 + s) * step, 0.65 * step, arp[s % 4], 0.09, voice="bell")
        add_percussion(buf, SR_BGM, (b0 + 0) * step, "kick", 0.28, rng)
        add_percussion(buf, SR_BGM, (b0 + 2) * step, "snare", 0.16, rng)
        add_percussion(buf, SR_BGM, (b0 + 4) * step, "kick", 0.25, rng)
        add_percussion(buf, SR_BGM, (b0 + 6) * step, "snare", 0.18, rng)
        for s in (1, 3, 5, 7):
            add_percussion(buf, SR_BGM, (b0 + s) * step, "hat", 0.09, rng)

    for s_idx, midi, dur in melody:
        add_note(buf, SR_BGM, s_idx * step, dur * step * 0.85, midi, 0.24, voice="pulse")

    return buf * 0.76


# ---------------- 10 Crisp Tactile SFX ----------------
def build_sfx_all() -> dict[str, np.ndarray]:
    sr = SR_SFX
    sfx: dict[str, np.ndarray] = {}

    # 1. sfx_ball_pick: crisp tactile pop
    b = np.zeros(int(sr * 0.09), dtype=np.float64)
    t = np.arange(b.size) / sr
    freq = 640.0 + 380.0 * np.exp(-t * 45.0)
    b += np.sin(2.0 * math.pi * np.cumsum(freq) / sr) * np.exp(-t * 36.0) * 0.7
    sfx["sfx_ball_pick"] = b

    # 2. sfx_ball_confirm: upbeat 3-note pluck chime
    b = np.zeros(int(sr * 0.26), dtype=np.float64)
    for i, m in enumerate([72, 76, 79]):
        add_note(b, sr, i * 0.055, 0.14, m, 0.48, voice="bell")
    sfx["sfx_ball_confirm"] = b

    # 3. sfx_ball_discard: soft descending wooden clack
    b = np.zeros(int(sr * 0.22), dtype=np.float64)
    for i, m in enumerate([67, 62]):
        add_note(b, sr, i * 0.065, 0.12, m, 0.44, voice="tri")
    sfx["sfx_ball_discard"] = b

    # 4. sfx_buy_card: celebratory capture chime (C5-E5-G5-C6)
    b = np.zeros(int(sr * 0.44), dtype=np.float64)
    for i, m in enumerate([72, 76, 79, 84]):
        add_note(b, sr, i * 0.065, 0.22, m, 0.40, voice="pulse", release=0.08)
        add_note(b, sr, i * 0.065, 0.24, m + 12, 0.18, voice="bell")
    sfx["sfx_buy_card"] = b

    # 5. sfx_buy_special: shimmering Rare/Legendary fanfare
    b = np.zeros(int(sr * 0.65), dtype=np.float64)
    for i, m in enumerate([72, 76, 79, 83, 84, 88]):
        add_note(b, sr, i * 0.06, 0.30, m, 0.36, voice="pulse", release=0.10)
        add_note(b, sr, i * 0.06, 0.35, m + 12, 0.22, voice="bell")
    sfx["sfx_buy_special"] = b

    # 6. sfx_reserve: crisp lock click + sparkling master ping
    b = np.zeros(int(sr * 0.32), dtype=np.float64)
    add_note(b, sr, 0.0, 0.10, 64, 0.42, voice="tri")
    add_note(b, sr, 0.07, 0.22, 81, 0.42, voice="bell")
    add_note(b, sr, 0.12, 0.20, 88, 0.26, voice="bell")
    sfx["sfx_reserve"] = b

    # 7. sfx_evolve: ascending luminous energy arpeggio + radiant chord burst!
    b = np.zeros(int(sr * 0.72), dtype=np.float64)
    arp = [67, 71, 74, 76, 79, 83, 86]
    for i, m in enumerate(arp):
        add_note(b, sr, i * 0.048, 0.18, m, 0.30, voice="pulse")
        add_note(b, sr, i * 0.048, 0.22, m + 12, 0.20, voice="bell")
    for m in [79, 83, 86, 91]:
        add_note(b, sr, 0.34, 0.36, m, 0.24, voice="bell")
    sfx["sfx_evolve"] = b

    # 8. sfx_my_turn: warm gentle 2-note bell notification
    b = np.zeros(int(sr * 0.28), dtype=np.float64)
    add_note(b, sr, 0.0, 0.15, 76, 0.38, voice="bell")
    add_note(b, sr, 0.09, 0.18, 83, 0.42, voice="bell")
    sfx["sfx_my_turn"] = b

    # 9. sfx_final_round: urgent dramatic brassy warning
    b = np.zeros(int(sr * 0.56), dtype=np.float64)
    for i, m in enumerate([69, 69, 74]):
        dur = 0.10 if i < 2 else 0.30
        st = i * 0.12
        add_note(b, sr, st, dur, m, 0.42, voice="pulse")
        add_note(b, sr, st, dur, m - 12, 0.30, voice="tri")
    sfx["sfx_final_round"] = b

    # 10. sfx_victory: triumphant 16-bit champion fanfare!
    b = np.zeros(int(sr * 1.35), dtype=np.float64)
    notes = [
        (0.00, 0.12, 72),
        (0.12, 0.12, 76),
        (0.24, 0.12, 79),
        (0.36, 0.24, 84),
        (0.62, 0.12, 79),
        (0.76, 0.55, 84),
    ]
    for st, dur, m in notes:
        add_note(b, sr, st, dur, m, 0.34, voice="pulse", release=0.08)
        add_note(b, sr, st, dur, m - 12, 0.24, voice="tri", release=0.08)
    for m in [72, 76, 79, 84, 88]:
        add_note(b, sr, 0.76, 0.56, m, 0.20, voice="bell")
    sfx["sfx_victory"] = b

    return sfx


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    encode_ogg(build_bgm_lobby(), OUT_DIR / "bgm_lobby.ogg")
    encode_ogg(build_bgm_table(), OUT_DIR / "bgm_table.ogg")
    encode_ogg(build_bgm_final_round(), OUT_DIR / "bgm_final_round.ogg")

    for name, wav_data in build_sfx_all().items():
        write_wav_mono16(OUT_DIR / f"{name}.wav", wav_data, SR_SFX)

    files = sorted(OUT_DIR.glob("*"))
    total_kb = sum(f.stat().st_size for f in files) / 1024.0
    print(f"Generated {len(files)} original audio files in {OUT_DIR} ({total_kb:.1f} KB total):")
    for f in files:
        print(f"  {f.name:24s} {f.stat().st_size / 1024.0:6.1f} KB")


if __name__ == "__main__":
    main()
