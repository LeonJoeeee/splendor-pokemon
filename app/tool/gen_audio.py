#!/usr/bin/env python3
"""Authentic Game Boy (DMG-01) 8-bit chiptune BGM & SFX synthesizer for Splendor: Pokémon.

Synthesizes 100% original retro 8-bit pocket-monster adventure music using classic
4-channel handheld hardware architecture:
  - CH1 (Lead):    25% / 50% duty square pulse wave with subtle pitch vibrato & grace slides
  - CH2 (Harmony): 12.5% / 25% duty pulse counter-melody & crisp 16th-note chord arpeggios
  - CH3 (Bass):    4-bit quantized Nintendo-style bouncy wave-channel bassline
  - CH4 (Drums):   Hardware-style stepped LFSR pseudo-noise percussion (kick/snare/hi-hat)

Outputs:
  - 3 rich 16-bar seamless OGG Vorbis BGM loops (`bgm_lobby.ogg`, `bgm_table.ogg`, `bgm_final_round.ogg`)
  - 10 crisp 22.05 kHz mono 16-bit 8-bit chiptune WAV SFX (`sfx_*.wav`)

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
    if peak > 0.95:
        samples = samples * (0.92 / peak)
    pcm = np.clip(samples * 32767.0, -32768, 32767).astype(np.int16)
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm.tobytes())


def encode_ogg(samples: np.ndarray, out_path: Path, sr: int = SR_BGM, quality: int = 3) -> None:
    # Normalize BGM cleanly to ~-15.5 dBFS RMS (capped at 0.88 peak) so 8-bit chiptune
    # stays crisp and audible on phone speakers under GameAudioManager's 0.28 BGM mix.
    samples = samples.copy()
    rms = float(np.sqrt(np.mean(samples * samples))) if samples.size > 0 else 0.0
    if rms > 1e-6:
        gain = min(0.17 / rms, 0.88 / max(1e-6, float(np.max(np.abs(samples)))))
        samples *= gain

    # Mild 10ms edge fade for guaranteed click-free seamless looping
    fade = min(int(sr * 0.010), samples.size // 8)
    if fade > 0:
        ramp = np.linspace(0.0, 1.0, fade, dtype=np.float64)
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


# ---------------- Authentic Game Boy DMG-01 4-Channel Primitives ----------------
def osc_gb_pulse(phase: np.ndarray, duty: float = 0.25, harmonics: int = 9) -> np.ndarray:
    """Band-limited 8-bit Game Boy square/pulse wave (crisp & nostalgic, zero aliasing buzz)."""
    out = np.zeros_like(phase)
    # Fourier series of pulse wave with duty cycle d: sum_{k=1..H} (2/(k*pi)) * sin(k*pi*d) * cos(k*phase)
    # Soft roll-off on upper harmonics preserves genuine 8-bit bite without ear fatigue on phone speakers.
    for k in range(1, harmonics + 1):
        coeff = (2.0 / (k * math.pi)) * math.sin(k * math.pi * duty)
        if abs(coeff) < 1e-6:
            continue
        rolloff = 1.0 / (1.0 + (k / 7.5) ** 2)
        out += coeff * rolloff * np.sin(k * phase)
    return out


def osc_gb_wave_bass(phase: np.ndarray) -> np.ndarray:
    """4-bit quantized Game Boy CH3 wave-channel bass (punchy, warm triangle+square hybrid)."""
    raw = (2.0 / math.pi) * np.arcsin(np.sin(phase)) * 0.75 + 0.30 * np.sin(2.0 * phase)
    # Authentic 4-bit (16-level) DAC quantization
    return np.round(raw * 7.5) / 7.5


def gb_env(n: int, sr: int, attack: float = 0.004, decay: float = 0.075, sustain: float = 0.45, release: float = 0.025) -> np.ndarray:
    a = min(n, max(1, int(sr * attack)))
    d = min(n - a, max(1, int(sr * decay)))
    r = min(n, max(1, int(sr * release)))
    s = max(0, n - a - d - r)
    env = np.concatenate(
        [
            np.linspace(0.0, 1.0, a, endpoint=False),
            np.linspace(1.0, sustain, d, endpoint=False),
            np.full(s, sustain),
            np.linspace(sustain, 0.0, r),
        ]
    )
    if env.size < n:
        env = np.pad(env, (0, n - env.size))
    return env[:n]


def add_gb_note(
    buf: np.ndarray,
    sr: int,
    start_sec: float,
    dur_sec: float,
    midi: float,
    amp: float,
    channel: str = "pulse25",
    sustain: float = 0.48,
    vibrato: bool = False,
    slide_from: float | None = None,
) -> None:
    i0 = int(round(start_sec * sr))
    n = int(round(dur_sec * sr))
    if n <= 4 or i0 >= buf.size:
        return
    i1 = min(buf.size, i0 + n)
    m = i1 - i0
    t = np.arange(m, dtype=np.float64) / sr
    hz = midi_to_hz(midi)

    if slide_from is not None:
        hz0 = midi_to_hz(slide_from)
        slide_t = np.minimum(1.0, t / min(0.045, dur_sec * 0.35))
        freq = hz0 + (hz - hz0) * slide_t
    else:
        freq = np.full(m, hz, dtype=np.float64)

    if vibrato:
        # Authentic delayed GB vibrato (kicks in smoothly after 70ms)
        vib_depth = 0.007 * np.clip((t - 0.07) / 0.08, 0.0, 1.0)
        freq = freq * (1.0 + vib_depth * np.sin(2.0 * math.pi * 6.2 * t))

    phase = 2.0 * math.pi * np.cumsum(freq) / sr

    if channel == "pulse50":
        sig = osc_gb_pulse(phase, duty=0.50, harmonics=9)
        env = gb_env(m, sr, attack=0.004, decay=0.065, sustain=sustain, release=0.024)
    elif channel == "pulse25":
        sig = osc_gb_pulse(phase, duty=0.25, harmonics=9)
        env = gb_env(m, sr, attack=0.003, decay=0.075, sustain=sustain, release=0.022)
    elif channel == "pulse12":
        sig = osc_gb_pulse(phase, duty=0.125, harmonics=11)
        env = gb_env(m, sr, attack=0.002, decay=0.055, sustain=sustain * 0.72, release=0.018)
    elif channel == "wave":
        sig = osc_gb_wave_bass(phase)
        env = gb_env(m, sr, attack=0.003, decay=0.045, sustain=0.78, release=0.020)
    else:
        sig = np.sin(phase)
        env = gb_env(m, sr, attack=0.005, decay=0.06, sustain=sustain, release=0.025)

    buf[i0:i1] += sig * env * amp


def add_gb_drum(
    buf: np.ndarray,
    sr: int,
    start_sec: float,
    kind: str,
    amp: float,
    rng: np.random.Generator,
) -> None:
    """Authentic stepped 8-bit Game Boy CH4 LFSR noise & pitch-drop kick."""
    i0 = int(round(start_sec * sr))
    if i0 >= buf.size:
        return
    if kind == "kick":
        n = min(buf.size - i0, int(sr * 0.085))
        t = np.arange(n, dtype=np.float64) / sr
        freq = 165.0 * np.exp(-t * 34.0) + 46.0
        phase = 2.0 * math.pi * np.cumsum(freq) / sr
        sig = osc_gb_wave_bass(phase) * np.exp(-t * 24.0)
        buf[i0 : i0 + n] += sig * amp
    elif kind == "hat":
        n = min(buf.size - i0, int(sr * 0.032))
        t = np.arange(n, dtype=np.float64) / sr
        # Sample-and-hold stepped binary noise (classic GB LFSR hiss)
        step = 3
        raw = rng.choice([-1.0, 1.0], size=(n + step - 1) // step)
        noise = np.repeat(raw, step)[:n]
        hp = np.diff(noise, prepend=0.0)
        buf[i0 : i0 + n] += hp * np.exp(-t * 95.0) * amp * 0.36
    elif kind == "snare":
        n = min(buf.size - i0, int(sr * 0.090))
        t = np.arange(n, dtype=np.float64) / sr
        step = 5
        raw = rng.choice([-1.0, 1.0], size=(n + step - 1) // step)
        noise = np.repeat(raw, step)[:n]
        body = osc_gb_pulse(2.0 * math.pi * (210.0 * np.exp(-t * 18.0)) * t, duty=0.5, harmonics=5)
        buf[i0 : i0 + n] += (noise * np.exp(-t * 32.0) * 0.42 + body * np.exp(-t * 38.0) * 0.40) * amp


def add_arp_chord(
    buf: np.ndarray,
    sr: int,
    start_sec: float,
    dur_sec: float,
    notes: list[int],
    amp: float,
    step_sec: float,
    channel: str = "pulse12",
) -> None:
    """Fast 8-bit chiptune chord arpeggio (classic Game Boy harmonic shimmer)."""
    t = 0.0
    idx = 0
    while t < dur_sec - 1e-4:
        d = min(step_sec * 0.90, dur_sec - t)
        add_gb_note(buf, sr, start_sec + t, d, notes[idx % len(notes)], amp, channel=channel, sustain=0.35)
        t += step_sec
        idx += 1


# ---------------- 3 Authentic 8-Bit Pocket-Monster Adventure BGM Loops ----------------
def build_bgm_lobby() -> np.ndarray:
    """Bright nostalgic 8-bit Starting Town / Adventure March (G major, 122 BPM, 16 bars = ~31.5s)."""
    bpm = 122.0
    e = 60.0 / bpm / 2.0  # eighth note
    total_e = 128  # 16 bars of 4/4
    buf = np.zeros(int(round(total_e * e * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(1996)

    # Chord progression (16 bars: cheerful A-section + heartwarming B-section)
    # G -> D/F# -> Em -> Bm | C -> G/B -> Am -> D7 | G -> B7 -> Em -> G7 | C -> D -> G -> D7
    chords = [
        [67, 71, 74], [66, 69, 74], [64, 67, 71], [62, 66, 71],
        [60, 64, 67], [59, 62, 67], [57, 60, 64], [62, 66, 69],
        [67, 71, 74], [66, 71, 75], [64, 67, 71], [65, 67, 71],
        [60, 64, 67], [62, 66, 69], [67, 71, 74], [62, 66, 69],
    ]
    basses = [
        43, 42, 40, 47, 48, 47, 45, 50,
        43, 47, 40, 43, 48, 50, 43, 50,
    ]

    # Catchy 8-bit pocket-town melody (start_eighth, dur_eighths, midi)
    lead = [
        # Bars 1-4 (A1: cheerful sunlit adventure motif)
        (0, 1.5, 74), (1.5, 0.5, 76), (2, 1, 79), (3, 1, 78), (4, 1.5, 76), (5.5, 0.5, 74), (6, 2, 71),
        (8, 1.5, 74), (9.5, 0.5, 76), (10, 1, 78), (11, 1, 81), (12, 3.5, 79),
        (16, 1.5, 76), (17.5, 0.5, 79), (18, 1, 83), (19, 1, 81), (20, 1.5, 79), (21.5, 0.5, 76), (22, 2, 74),
        (24, 1, 71), (25, 1, 74), (26, 1, 76), (27, 1, 78), (28, 3.5, 74),
        # Bars 5-8 (A2: bright answer resolving home)
        (32, 1.5, 76), (33.5, 0.5, 74), (34, 1, 72), (35, 1, 74), (36, 1.5, 76), (37.5, 0.5, 79), (38, 2, 76),
        (40, 1.5, 74), (41.5, 0.5, 71), (42, 1, 67), (43, 1, 71), (44, 3.5, 74),
        (48, 1, 72), (49, 1, 74), (50, 1, 76), (51, 1, 79), (52, 1.5, 81), (53.5, 0.5, 79), (54, 2, 78),
        (56, 1, 74), (57, 1, 76), (58, 1, 78), (59, 1, 81), (60, 3.5, 78),
        # Bars 9-12 (B1: heroic bridge lifting higher)
        (64, 1.5, 79), (65.5, 0.5, 81), (66, 1, 83), (67, 1, 79), (68, 2, 74), (70, 2, 79),
        (72, 1.5, 78), (73.5, 0.5, 79), (74, 1, 81), (75, 1, 78), (76, 3.5, 75),
        (80, 1.5, 76), (81.5, 0.5, 78), (82, 1, 79), (83, 1, 83), (84, 1.5, 81), (85.5, 0.5, 79), (86, 2, 76),
        (88, 1.5, 74), (89.5, 0.5, 76), (90, 1, 77), (91, 1, 79), (92, 3.5, 83),
        # Bars 13-16 (B2: joyful turnaround back to Bar 1)
        (96, 1.5, 84), (97.5, 0.5, 83), (98, 1, 81), (99, 1, 79), (100, 1.5, 76), (101.5, 0.5, 79), (102, 2, 84),
        (104, 1.5, 83), (105.5, 0.5, 81), (106, 1, 79), (107, 1, 78), (108, 2, 81), (110, 2, 78),
        (112, 1.5, 79), (113.5, 0.5, 78), (114, 1, 79), (115, 1, 83), (116, 3.5, 79),
        (120, 1, 74), (121, 1, 76), (122, 1, 78), (123, 1, 79), (124, 1.5, 81), (125.5, 0.5, 79), (126, 1.8, 78),
    ]

    for pos, dur, midi in lead:
        add_gb_note(buf, SR_BGM, pos * e, dur * e * 0.90, midi, 0.23, channel="pulse25", sustain=0.52, vibrato=(dur >= 2.0))
        # Subtle 8-bit echo / harmony third on sustained notes
        if dur >= 2.0:
            add_gb_note(buf, SR_BGM, (pos + 0.5) * e, (dur - 0.5) * e * 0.85, midi - 5, 0.08, channel="pulse12", sustain=0.35)

    for bar in range(16):
        t_bar = bar * 8 * e
        ch = chords[bar]
        bass_root = basses[bar]
        # Classic Game Boy bouncy oom-pah / walking 4-bit bass
        bass_pat = [
            (0, bass_root), (2, bass_root + 7), (4, bass_root), (6, bass_root + 7), (7, bass_root + 5),
        ]
        for off, bn in bass_pat:
            add_gb_note(buf, SR_BGM, t_bar + off * e, e * 0.85, bn, 0.24, channel="wave")

        # Gentle 8-bit harmony offbeat stabs + arpeggio fill every 4th bar
        if bar % 4 == 3:
            add_arp_chord(buf, SR_BGM, t_bar, 8 * e, ch, 0.095, step_sec=e * 0.5, channel="pulse12")
        else:
            for beat in (1, 3, 5, 7):
                add_gb_note(buf, SR_BGM, t_bar + beat * e, e * 0.65, ch[beat % 3], 0.09, channel="pulse12", sustain=0.25)

        # Light marching handheld percussion
        add_gb_drum(buf, SR_BGM, t_bar + 0 * e, "kick", 0.19, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 2 * e, "hat", 0.10, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 4 * e, "snare", 0.14, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 6 * e, "hat", 0.10, rng)
        if bar % 2 == 1:
            add_gb_drum(buf, SR_BGM, t_bar + 7 * e, "snare", 0.10, rng)

    return buf * 0.62


def build_bgm_table() -> np.ndarray:
    """Energetic 8-bit Route / Trainer-Duel Adventure theme (C major / A minor, 138 BPM, 16 bars = ~27.8s)."""
    bpm = 138.0
    e = 60.0 / bpm / 2.0
    total_e = 128
    buf = np.zeros(int(round(total_e * e * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(1998)

    # Classic upbeat handheld adventure/battle harmony (16 bars)
    # C -> G -> Am -> Em | F -> C -> Dm -> G7 | Am -> F -> G -> C | Dm -> Em -> F -> G7
    chords = [
        [60, 64, 67], [59, 62, 67], [57, 60, 64], [55, 59, 64],
        [53, 57, 60], [60, 64, 67], [62, 65, 69], [59, 62, 67],
        [57, 60, 64], [53, 57, 60], [55, 59, 62], [60, 64, 67],
        [62, 65, 69], [64, 67, 71], [65, 69, 72], [67, 71, 74],
    ]
    basses = [
        48, 43, 45, 40, 41, 48, 50, 43,
        45, 41, 43, 48, 50, 52, 53, 43,
    ]

    # Heroic, driving 8-bit Trainer adventure melody
    lead = [
        # Bars 1-4 (A1: crisp heroic call)
        (0, 1, 72), (1, 1, 76), (2, 1.5, 79), (3.5, 0.5, 81), (4, 1, 79), (5, 1, 76), (6, 2, 74),
        (8, 1, 71), (9, 1, 74), (10, 1.5, 79), (11.5, 0.5, 77), (12, 1, 76), (13, 1, 74), (14, 2, 72),
        (16, 1, 69), (17, 1, 72), (18, 1.5, 76), (19.5, 0.5, 79), (20, 1, 81), (21, 1, 79), (22, 2, 76),
        (24, 1.5, 74), (25.5, 0.5, 76), (26, 1, 79), (27, 1, 76), (28, 3.5, 74),
        # Bars 5-8 (A2: soaring lift)
        (32, 1.5, 77), (33.5, 0.5, 76), (34, 1, 77), (35, 1, 81), (36, 2, 84), (38, 2, 81),
        (40, 1.5, 79), (41.5, 0.5, 76), (42, 1, 72), (43, 1, 76), (44, 3.5, 79),
        (48, 1, 74), (49, 1, 77), (50, 1, 81), (51, 1, 79), (52, 1, 77), (53, 1, 76), (54, 2, 74),
        (56, 1, 79), (57, 0.5, 77), (57.5, 0.5, 76), (58, 1, 74), (59, 1, 76), (60, 3.5, 79),
        # Bars 9-12 (B1: energetic battle-route push in Am -> F -> G -> C)
        (64, 1, 81), (65, 1, 76), (66, 1, 81), (67, 1, 84), (68, 1.5, 83), (69.5, 0.5, 81), (70, 2, 79),
        (72, 1, 77), (73, 1, 72), (74, 1, 77), (75, 1, 81), (76, 1.5, 79), (77.5, 0.5, 77), (78, 2, 76),
        (80, 1, 74), (81, 1, 79), (82, 1, 83), (83, 1, 81), (84, 1, 79), (85, 1, 77), (86, 2, 74),
        (88, 1.5, 76), (89.5, 0.5, 79), (90, 1, 84), (91, 1, 83), (92, 3.5, 84),
        # Bars 13-16 (B2: classic 8-bit climbing cadence back to bar 1)
        (96, 1.5, 86), (97.5, 0.5, 84), (98, 1, 81), (99, 1, 77), (100, 1.5, 81), (101.5, 0.5, 79), (102, 2, 77),
        (104, 1.5, 83), (105.5, 0.5, 81), (106, 1, 79), (107, 1, 76), (108, 1.5, 79), (109.5, 0.5, 77), (110, 2, 76),
        (112, 1, 77), (113, 1, 81), (114, 1, 84), (115, 1, 86), (116, 2, 84), (118, 2, 81),
        (120, 1, 79), (121, 1, 81), (122, 1, 83), (123, 1, 84), (124, 1.5, 86), (125.5, 0.5, 83), (126, 1.8, 79),
    ]

    for pos, dur, midi in lead:
        add_gb_note(buf, SR_BGM, pos * e, dur * e * 0.88, midi, 0.22, channel="pulse25", sustain=0.50, vibrato=(dur >= 2.0))

    # Counter-melody / octave-bounce harmony in CH2
    for bar in range(16):
        t_bar = bar * 8 * e
        ch = chords[bar]
        br = basses[bar]

        # Driving 8-bit octave bassline (iconic GB route/duel feel!)
        for step_i in range(8):
            bn = br if (step_i % 2 == 0) else (br + 12 if step_i in (1, 5) else br + 7)
            add_gb_note(buf, SR_BGM, t_bar + step_i * e, e * 0.78, bn, 0.22, channel="wave")

        # Fast 16th-note chiptune chord arpeggios (louder in B section for energy lift!)
        arp_amp = 0.095 if bar >= 8 else 0.075
        add_arp_chord(buf, SR_BGM, t_bar, 8 * e, ch, arp_amp, step_sec=e * 0.5, channel="pulse12")

        # Crisp 8-bit drum groove
        add_gb_drum(buf, SR_BGM, t_bar + 0 * e, "kick", 0.22, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 1 * e, "hat", 0.09, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 2 * e, "snare", 0.16, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 3 * e, "hat", 0.09, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 4 * e, "kick", 0.20, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 5 * e, "kick", 0.13, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 6 * e, "snare", 0.17, rng)
        add_gb_drum(buf, SR_BGM, t_bar + 7 * e, "hat", 0.11, rng)
        if bar in (7, 15):
            # Classic 8-bit drum fill at section turnaround!
            add_gb_drum(buf, SR_BGM, t_bar + 6.5 * e, "snare", 0.14, rng)
            add_gb_drum(buf, SR_BGM, t_bar + 7.0 * e, "snare", 0.16, rng)
            add_gb_drum(buf, SR_BGM, t_bar + 7.5 * e, "snare", 0.19, rng)

    return buf * 0.58


def add_piano_note(
    buf: np.ndarray,
    sr: int,
    start_sec: float,
    dur_sec: float,
    midi: float,
    amp: float,
) -> None:
    """Crisp classical grand-piano tone for the Champion Encounter prelude."""
    i0 = int(round(start_sec * sr))
    n = int(round((dur_sec + 0.22) * sr))
    if n <= 8 or i0 >= buf.size:
        return
    i1 = min(buf.size, i0 + n)
    m = i1 - i0
    t = np.arange(m, dtype=np.float64) / sr
    hz = midi_to_hz(midi)
    # Struck-string harmonic decay (higher partials decay faster like a real grand piano)
    sig = (
        1.00 * np.sin(2.0 * math.pi * hz * t) * np.exp(-t * 3.2)
        + 0.42 * np.sin(2.0 * math.pi * (2.0 * hz) * t) * np.exp(-t * 5.8)
        + 0.20 * np.sin(2.0 * math.pi * (3.0 * hz) * t) * np.exp(-t * 9.0)
        + 0.11 * np.sin(2.0 * math.pi * (4.0 * hz) * t) * np.exp(-t * 14.0)
        + 0.06 * np.sin(2.0 * math.pi * (5.0 * hz) * t) * np.exp(-t * 20.0)
    )
    attack = min(m, max(1, int(sr * 0.004)))
    env = np.ones(m, dtype=np.float64)
    env[:attack] = np.linspace(0.0, 1.0, attack, endpoint=False)
    rel = min(m, max(1, int(sr * 0.045)))
    env[-rel:] *= np.linspace(1.0, 0.0, rel)
    buf[i0:i1] += sig * env * amp


def build_bgm_final_round() -> np.ndarray:
    """Dramatic Classical Piano Encounter Prelude -> High-Octane 8-Bit Champion Battle (~29s).

    Triggered dynamically once any trainer crosses >10 VP (second-half climax & final round):
      - Intro (4 bars, ~5.7s): Brooding classical solo piano minor 16th-note arpeggio prelude
        with ominous low piano octaves building suspense before the clash.
      - Main (16 bars, ~22.9s, 168 BPM): Blazing 4-channel 8-bit Champion Battle duel.
    """
    bpm = 168.0
    e = 60.0 / bpm / 2.0  # eighth note (~0.1786s)
    s16 = e / 2.0  # sixteenth note (~0.0893s)
    intro_e = 32  # 4 bars of piano encounter prelude
    main_e = 128  # 16 bars of fierce 8-bit battle
    total_e = intro_e + main_e
    buf = np.zeros(int(round(total_e * e * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(2026)

    # ---- Part 1: Brooding Classical Grand-Piano Prelude (E minor -> D#dim -> Cmaj7 -> B7) ----
    # Fast classical 16th-note piano cascade (original composition evoking Champion encounter tension)
    prelude_arps = [
        # Bar 1 (Em9): intense rolling cascade
        [64, 71, 74, 76, 79, 76, 74, 71, 64, 71, 76, 79, 83, 79, 76, 71],
        # Bar 2 (C#dim / Em/C# -> Am6 tension): chromatic suspense
        [63, 69, 72, 76, 79, 76, 72, 69, 64, 72, 76, 81, 84, 81, 76, 72],
        # Bar 3 (Cmaj7 -> Am9): dramatic swell
        [60, 67, 71, 76, 79, 76, 71, 67, 57, 64, 69, 72, 76, 79, 81, 84],
        # Bar 4 (B7b9 dominant climb into battle explosion!)
        [59, 66, 69, 71, 75, 78, 81, 83, 81, 78, 75, 78, 83, 86, 87, 91],
    ]
    prelude_bass = [
        (0, 40), (8, 40), (16, 45), (24, 48), (32, 36), (40, 45), (48, 35), (56, 47),
    ]
    for bar_idx, notes16 in enumerate(prelude_arps):
        for step16, midi in enumerate(notes16):
            pos_sec = (bar_idx * 16 + step16) * s16
            # Accent downbeats & crest notes
            a = 0.25 if (step16 % 4 == 0) else 0.19
            if bar_idx == 3 and step16 >= 10:
                a += 0.06  # crescendo into the drop!
            add_piano_note(buf, SR_BGM, pos_sec, s16 * 1.4, midi, a)
    for step16, bm in prelude_bass:
        pos_sec = step16 * s16
        add_piano_note(buf, SR_BGM, pos_sec, s16 * 6.5, bm, 0.28)
        add_piano_note(buf, SR_BGM, pos_sec, s16 * 6.5, bm + 12, 0.16)
    # Dramatic drum-roll pickup on the final beat of the piano prelude!
    for k_i in range(4):
        add_gb_drum(buf, SR_BGM, (intro_e - 2.0 + k_i * 0.5) * e, "snare", 0.16 + k_i * 0.04, rng)

    # ---- Part 2: Blazing 16-Bar 8-Bit Champion Battle ----
    t0 = intro_e * e
    # Intense minor battle progression: Em -> C -> D -> B7 | Em -> G -> Am -> B7 (x2 with climb)
    chords = [
        [64, 67, 71], [60, 64, 67], [62, 66, 69], [59, 63, 66],
        [64, 67, 71], [67, 71, 74], [69, 72, 76], [59, 63, 66],
        [64, 67, 71], [60, 64, 67], [62, 66, 69], [64, 67, 71],
        [60, 64, 67], [62, 66, 69], [63, 66, 71], [59, 63, 66],
    ]
    basses = [
        40, 48, 50, 47, 40, 43, 45, 47,
        40, 48, 50, 40, 48, 50, 51, 47,
    ]

    lead = [
        # Bars 1-4: relentless syncopated 8-bit boss riff
        (0, 1, 76), (1, 0.5, 79), (1.5, 0.5, 78), (2, 1, 76), (3, 1, 74), (4, 1, 76), (5, 1, 79), (6, 2, 83),
        (8, 1, 84), (9, 1, 83), (10, 1, 79), (11, 1, 76), (12, 1.5, 79), (13.5, 0.5, 76), (14, 2, 72),
        (16, 1, 74), (17, 0.5, 78), (17.5, 0.5, 76), (18, 1, 74), (19, 1, 78), (20, 1, 81), (21, 1, 79), (22, 2, 78),
        (24, 1, 75), (25, 1, 78), (26, 1, 83), (27, 1, 81), (28, 3.5, 79),
        # Bars 5-8: soaring tension
        (32, 1, 76), (33, 1, 83), (34, 1.5, 88), (35.5, 0.5, 86), (36, 1, 83), (37, 1, 79), (38, 2, 83),
        (40, 1, 86), (41, 1, 83), (42, 1, 79), (43, 1, 83), (44, 3.5, 86),
        (48, 1, 88), (49, 1, 86), (50, 1, 84), (51, 1, 81), (52, 1, 84), (53, 1, 83), (54, 2, 81),
        (56, 1, 83), (57, 1, 81), (58, 1, 78), (59, 1, 75), (60, 3.5, 83),
        # Bars 9-12: octave-pumping climax
        (64, 1.5, 88), (65.5, 0.5, 86), (66, 1, 83), (67, 1, 79), (68, 1, 83), (69, 1, 86), (70, 2, 88),
        (72, 1.5, 84), (73.5, 0.5, 83), (74, 1, 79), (75, 1, 76), (76, 1, 79), (77, 1, 83), (78, 2, 84),
        (80, 1.5, 86), (81.5, 0.5, 84), (82, 1, 81), (83, 1, 78), (84, 1, 81), (85, 1, 84), (86, 2, 86),
        (88, 1, 88), (89, 1, 86), (90, 1, 83), (91, 1, 79), (92, 3.5, 83),
        # Bars 13-16: final sprint turnaround
        (96, 1, 84), (97, 1, 83), (98, 1, 84), (99, 1, 88), (100, 2, 84), (102, 2, 79),
        (104, 1, 86), (105, 1, 84), (106, 1, 86), (107, 1, 90), (108, 2, 86), (110, 2, 81),
        (112, 1, 87), (113, 1, 83), (114, 1, 87), (115, 1, 91), (116, 2, 87), (118, 2, 83),
        (120, 1, 83), (121, 1, 81), (122, 1, 79), (123, 1, 78), (124, 1, 79), (125, 1, 81), (126, 1.8, 83),
    ]

    for pos, dur, midi in lead:
        add_gb_note(buf, SR_BGM, t0 + pos * e, dur * e * 0.86, midi, 0.23, channel="pulse50", sustain=0.52, vibrato=(dur >= 2.0))

    for bar in range(16):
        t_bar = t0 + bar * 8 * e
        ch = chords[bar]
        br = basses[bar]
        # Galloping 8-bit boss bassline!
        for step_i in range(8):
            bn = br if (step_i % 2 == 0) else br + 12
            add_gb_note(buf, SR_BGM, t_bar + step_i * e, e * 0.72, bn, 0.24, channel="wave")
        # Layer dramatic piano hits on bars 0, 4, 8, 12 to unify the Encounter motif!
        if bar % 4 == 0:
            add_piano_note(buf, SR_BGM, t_bar, e * 2.5, ch[0] + 12, 0.14)
            add_piano_note(buf, SR_BGM, t_bar, e * 2.5, ch[2] + 12, 0.12)
        add_arp_chord(buf, SR_BGM, t_bar, 8 * e, ch, 0.095, step_sec=e * 0.5, channel="pulse12")
        for step_i in range(8):
            if step_i in (0, 3, 4):
                add_gb_drum(buf, SR_BGM, t_bar + step_i * e, "kick", 0.24, rng)
            elif step_i in (2, 6):
                add_gb_drum(buf, SR_BGM, t_bar + step_i * e, "snare", 0.20, rng)
            else:
                add_gb_drum(buf, SR_BGM, t_bar + step_i * e, "hat", 0.12, rng)
        if bar in (7, 15):
            add_gb_drum(buf, SR_BGM, t_bar + 6.5 * e, "snare", 0.18, rng)
            add_gb_drum(buf, SR_BGM, t_bar + 7.5 * e, "snare", 0.22, rng)

    return buf * 0.60


# ---------------- 10 Crisp 8-Bit Game Boy Chiptune SFX ----------------
def build_sfx_assets() -> dict[str, np.ndarray]:
    rng = np.random.default_rng(777)
    assets: dict[str, np.ndarray] = {}

    # 1. sfx_ball_pick: crisp 8-bit GB menu-select blip
    b = np.zeros(int(SR_SFX * 0.085))
    add_gb_note(b, SR_SFX, 0.000, 0.032, 79, 0.40, channel="pulse25", sustain=0.4)
    add_gb_note(b, SR_SFX, 0.028, 0.048, 86, 0.36, channel="pulse25", sustain=0.35)
    assets["sfx_ball_pick.wav"] = b

    # 2. sfx_ball_confirm: upbeat 3-note 8-bit item-pickup climb
    b = np.zeros(int(SR_SFX * 0.28))
    for i, m in enumerate((72, 76, 79, 84)):
        add_gb_note(b, SR_SFX, i * 0.055, 0.095, m, 0.34, channel="pulse25", sustain=0.4)
    assets["sfx_ball_confirm.wav"] = b

    # 3. sfx_ball_discard: quick descending 8-bit drop
    b = np.zeros(int(SR_SFX * 0.22))
    add_gb_note(b, SR_SFX, 0.00, 0.08, 72, 0.34, channel="pulse50", slide_from=76)
    add_gb_note(b, SR_SFX, 0.08, 0.11, 64, 0.30, channel="wave", slide_from=69)
    assets["sfx_ball_discard.wav"] = b

    # 4. sfx_buy_card: classic handheld Pokéball wobble-click -> lock -> "Gotcha!" fanfare (~1.05s)
    b = np.zeros(int(SR_SFX * 1.08))
    # Phase A: crisp Pokéball latch click + metallic lock shimmer
    add_gb_note(b, SR_SFX, 0.00, 0.045, 76, 0.30, channel="pulse12", slide_from=71)
    add_gb_drum(b, SR_SFX, 0.055, "hat", 0.22, rng)
    add_gb_note(b, SR_SFX, 0.075, 0.055, 84, 0.36, channel="pulse25", slide_from=79)
    add_gb_note(b, SR_SFX, 0.075, 0.055, 91, 0.20, channel="pulse12")
    # Phase B: joyful 8-bit "Gotcha! / 收服成功" celebratory jingle (G major bounce!)
    gotcha_lead = [
        (0.18, 0.085, 79), (0.27, 0.085, 79), (0.36, 0.085, 79),
        (0.46, 0.140, 83), (0.61, 0.105, 86), (0.72, 0.320, 91),
    ]
    gotcha_harm = [
        (0.18, 0.085, 74), (0.27, 0.085, 74), (0.36, 0.085, 74),
        (0.46, 0.140, 79), (0.61, 0.105, 83), (0.72, 0.320, 86),
    ]
    gotcha_bass = [
        (0.18, 0.16, 55), (0.36, 0.10, 62), (0.46, 0.14, 59), (0.61, 0.10, 62), (0.72, 0.30, 55),
    ]
    for st, d, m in gotcha_lead:
        add_gb_note(b, SR_SFX, st, d, m, 0.36, channel="pulse25", sustain=0.55, vibrato=(d >= 0.25))
    for st, d, m in gotcha_harm:
        add_gb_note(b, SR_SFX, st, d, m, 0.19, channel="pulse12", sustain=0.45)
    for st, d, m in gotcha_bass:
        add_gb_note(b, SR_SFX, st, d, m, 0.22, channel="wave")
    add_gb_drum(b, SR_SFX, 0.18, "snare", 0.18, rng)
    add_gb_drum(b, SR_SFX, 0.46, "kick", 0.22, rng)
    add_gb_drum(b, SR_SFX, 0.72, "kick", 0.26, rng)
    add_arp_chord(b, SR_SFX, 0.72, 0.32, [79, 83, 86, 91], 0.13, step_sec=0.04, channel="pulse12")
    assets["sfx_buy_card.wav"] = b

    # 5. sfx_buy_special: Master-Ball sparkle -> heroic Legendary/Rare capture fanfare (~1.42s)
    b = np.zeros(int(SR_SFX * 1.44))
    # Shimmering master-lock chime
    for i, m in enumerate((81, 86, 90, 93)):
        add_gb_note(b, SR_SFX, i * 0.042, 0.085, m, 0.28, channel="pulse12")
    # Heroic D-major triumph fanfare
    leg_lead = [
        (0.22, 0.09, 74), (0.32, 0.09, 78), (0.42, 0.09, 81),
        (0.52, 0.18, 86), (0.71, 0.11, 85), (0.83, 0.11, 86), (0.95, 0.44, 93),
    ]
    leg_harm = [
        (0.22, 0.09, 69), (0.32, 0.09, 74), (0.42, 0.09, 78),
        (0.52, 0.18, 81), (0.71, 0.11, 81), (0.83, 0.11, 81), (0.95, 0.44, 86),
    ]
    leg_bass = [
        (0.22, 0.28, 50), (0.52, 0.18, 57), (0.71, 0.22, 55), (0.95, 0.42, 50),
    ]
    for st, d, m in leg_lead:
        add_gb_note(b, SR_SFX, st, d, m, 0.36, channel="pulse50", sustain=0.58, vibrato=(d >= 0.30))
    for st, d, m in leg_harm:
        add_gb_note(b, SR_SFX, st, d, m, 0.20, channel="pulse25", sustain=0.50)
    for st, d, m in leg_bass:
        add_gb_note(b, SR_SFX, st, d, m, 0.24, channel="wave")
    for st, k in ((0.22, "snare"), (0.52, "kick"), (0.71, "snare"), (0.95, "kick")):
        add_gb_drum(b, SR_SFX, st, k, 0.24, rng)
    add_arp_chord(b, SR_SFX, 0.95, 0.44, [74, 78, 81, 86, 90, 93], 0.14, step_sec=0.038, channel="pulse12")
    assets["sfx_buy_special.wav"] = b

    # 6. sfx_reserve: crisp 8-bit Pokéball lock-in + metallic ping
    b = np.zeros(int(SR_SFX * 0.32))
    add_gb_note(b, SR_SFX, 0.00, 0.08, 69, 0.32, channel="pulse50", slide_from=64)
    add_gb_note(b, SR_SFX, 0.09, 0.08, 76, 0.34, channel="pulse25")
    add_gb_note(b, SR_SFX, 0.17, 0.13, 81, 0.32, channel="pulse12")
    assets["sfx_reserve.wav"] = b

    # 7. sfx_evolve: classic handheld accelerating evolution buildup -> flash -> triumphant fanfare (~1.95s)
    b = np.zeros(int(SR_SFX * 1.98))
    # Stage 1 (0.00-1.02s): Iconic accelerating alternating 2-tone Game Boy evolution pulse stepping upward
    evo_pulses = [
        # (start, dur, noteA, noteB_harmony, bass)
        (0.00, 0.12, 67, 72, 48), (0.13, 0.12, 72, 76, 48),
        (0.26, 0.10, 69, 74, 50), (0.37, 0.10, 74, 77, 50),
        (0.48, 0.085, 71, 76, 52), (0.57, 0.085, 76, 79, 52),
        (0.66, 0.070, 72, 77, 53), (0.735, 0.070, 77, 81, 53),
        (0.81, 0.055, 74, 79, 55), (0.87, 0.055, 79, 83, 55),
        (0.93, 0.048, 76, 81, 55), (0.98, 0.048, 83, 86, 55),
    ]
    for st, d, na, nb, bs in evo_pulses:
        add_gb_note(b, SR_SFX, st, d * 0.90, na, 0.30, channel="pulse25", sustain=0.52)
        add_gb_note(b, SR_SFX, st, d * 0.85, nb, 0.16, channel="pulse12", sustain=0.40)
        add_gb_note(b, SR_SFX, st, d * 0.85, bs, 0.20, channel="wave")
    # Stage 2 (1.05-1.16s): Crisp bright white-flash whoosh + chime burst
    add_gb_drum(b, SR_SFX, 1.05, "snare", 0.26, rng)
    add_arp_chord(b, SR_SFX, 1.05, 0.13, [79, 83, 86, 91, 96], 0.20, step_sec=0.025, channel="pulse12")
    # Stage 3 (1.20-1.94s): Joyful "Congratulations! Evolved!" classic RPG fanfare in C major
    evo_fanfare = [
        (1.20, 0.09, 72), (1.30, 0.09, 76), (1.40, 0.09, 79),
        (1.50, 0.42, 84),
    ]
    for st, d, m in evo_fanfare:
        add_gb_note(b, SR_SFX, st, d, m, 0.38, channel="pulse50", sustain=0.60, vibrato=(d >= 0.3))
        add_gb_note(b, SR_SFX, st, d, m - 12, 0.22, channel="wave")
    add_gb_note(b, SR_SFX, 1.50, 0.42, 88, 0.22, channel="pulse25", vibrato=True)
    add_gb_note(b, SR_SFX, 1.50, 0.42, 79, 0.18, channel="pulse12")
    add_arp_chord(b, SR_SFX, 1.50, 0.42, [72, 76, 79, 84, 88, 91], 0.13, step_sec=0.036, channel="pulse12")
    add_gb_drum(b, SR_SFX, 1.20, "snare", 0.22, rng)
    add_gb_drum(b, SR_SFX, 1.50, "kick", 0.28, rng)
    assets["sfx_evolve.wav"] = b

    # 8. sfx_my_turn: clean 2-note 8-bit "Your Turn!" ping
    b = np.zeros(int(SR_SFX * 0.26))
    add_gb_note(b, SR_SFX, 0.00, 0.09, 76, 0.30, channel="pulse25")
    add_gb_note(b, SR_SFX, 0.09, 0.15, 83, 0.34, channel="pulse50")
    assets["sfx_my_turn.wav"] = b

    # 9. sfx_final_round: urgent 8-bit low-HP / final-lap brass alert!
    b = np.zeros(int(SR_SFX * 0.58))
    for i, (m, d) in enumerate(((76, 0.09), (79, 0.09), (83, 0.11), (88, 0.24))):
        add_gb_note(b, SR_SFX, i * 0.105, d, m, 0.36, channel="pulse50", vibrato=(i == 3))
        add_gb_note(b, SR_SFX, i * 0.105, d, m - 12, 0.20, channel="wave")
    add_gb_drum(b, SR_SFX, 0.0, "snare", 0.22, rng)
    add_gb_drum(b, SR_SFX, 0.31, "kick", 0.26, rng)
    assets["sfx_final_round.wav"] = b

    # 10. sfx_victory: classic 8-bit Champion Victory Fanfare!
    b = np.zeros(int(SR_SFX * 1.45))
    mel = [
        (0.00, 0.10, 72), (0.11, 0.10, 76), (0.22, 0.10, 79),
        (0.33, 0.22, 84), (0.57, 0.10, 79), (0.68, 0.10, 81),
        (0.79, 0.10, 83), (0.90, 0.50, 84),
    ]
    for st, d, m in mel:
        add_gb_note(b, SR_SFX, st, d, m, 0.34, channel="pulse25", vibrato=(d >= 0.3))
        add_gb_note(b, SR_SFX, st, d, m - 12, 0.18, channel="wave")
    for m in (72, 76, 79, 88):
        add_gb_note(b, SR_SFX, 0.90, 0.50, m, 0.16, channel="pulse12", vibrato=True)
    for st, k in ((0.00, "snare"), (0.33, "kick"), (0.57, "snare"), (0.79, "snare"), (0.90, "kick")):
        add_gb_drum(b, SR_SFX, st, k, 0.24, rng)
    assets["sfx_victory.wav"] = b

    return assets


def build_bgm_table_mid() -> np.ndarray:
    """Mid-game rival escalation 8-bit theme (D minor / F major, 144 BPM, 16 bars = ~26.7s).

    Bridges the relaxed opening table groove (0-6 VP) and the intense Champion Battle
    climax (12+ VP) with driving syncopated square leads, counter-arps, and crisp drums.
    """
    bpm = 144.0
    e = 60.0 / bpm / 2.0  # eighth note
    total_e = 128  # 16 bars of 4/4
    buf = np.zeros(int(round(total_e * e * SR_BGM)), dtype=np.float64)
    rng = np.random.default_rng(1999)

    # Dm -> Bb -> C -> A7 | Dm -> F -> Gm -> A7 | Bb -> C -> Dm -> F | Gm -> Bb -> A7 -> A7
    chords = [
        [62, 65, 69], [58, 62, 65], [60, 64, 67], [57, 61, 64],
        [62, 65, 69], [65, 69, 72], [67, 70, 74], [57, 61, 64],
        [58, 62, 65], [60, 64, 67], [62, 65, 69], [65, 69, 72],
        [67, 70, 74], [58, 62, 65], [57, 61, 64], [57, 61, 67],
    ]
    basses = [50, 46, 48, 45, 50, 53, 55, 45, 46, 48, 50, 53, 55, 46, 45, 45]

    for bar in range(16):
        t0 = bar * 8 * e
        broot = basses[bar]
        ch = chords[bar]
        # Driving octave-pumping 8-bit wave bass
        for step in range(8):
            st = t0 + step * e
            note = broot + (12 if step % 2 == 1 else 0)
            if step == 7 and bar % 4 == 3:
                note = broot + 7
            add_gb_note(buf, SR_BGM, st, e * 0.85, note, 0.25, channel="wave")

        # Energetic 16th-note pulse12 harmonic arpeggio
        add_arp_chord(buf, SR_BGM, t0, 8 * e, ch, 0.085, step_sec=e * 0.5, channel="pulse12")

        # Upbeat gym-rival drum pattern (kick-hat-snare-hat with fills on bar 7 & 15)
        for step in range(8):
            st = t0 + step * e
            if step in (0, 3, 4):
                add_gb_drum(buf, SR_BGM, st, "kick", 0.27, rng)
            if step in (2, 6):
                add_gb_drum(buf, SR_BGM, st, "snare", 0.23, rng)
            if step % 2 == 1:
                add_gb_drum(buf, SR_BGM, st, "hat", 0.14, rng)
        if bar in (7, 15):
            for s in (5, 6, 7):
                add_gb_drum(buf, SR_BGM, t0 + s * e, "snare", 0.22 + 0.03 * (s - 5), rng)

    # Catchy rising hero-rival square melody across 16 bars (pos_in_eighths, dur_in_eighths, midi)
    melody = [
        # Bars 0-3
        (0, 1.5, 74), (1.5, 1.5, 77), (3, 1, 76), (4, 2, 74), (6, 2, 72),
        (8, 1.5, 70), (9.5, 1.5, 74), (11, 1, 72), (12, 2, 70), (14, 2, 69),
        (16, 1.5, 72), (17.5, 1.5, 76), (19, 1, 74), (20, 2, 72), (22, 2, 74),
        (24, 3, 73), (27, 1, 74), (28, 2, 76), (30, 2, 73),
        # Bars 4-7
        (32, 1.5, 74), (33.5, 1.5, 77), (35, 1, 81), (36, 2, 79), (38, 2, 77),
        (40, 2, 81), (42, 1, 79), (43, 1, 77), (44, 2, 76), (46, 2, 77),
        (48, 1.5, 79), (49.5, 1.5, 82), (51, 1, 81), (52, 2, 79), (54, 2, 77),
        (56, 4, 76), (60, 2, 73), (62, 2, 76),
        # Bars 8-11 (Bridge lift!)
        (64, 2, 82), (66, 1, 81), (67, 1, 79), (68, 2, 77), (70, 2, 74),
        (72, 2, 79), (74, 1, 77), (75, 1, 76), (76, 2, 72), (78, 2, 76),
        (80, 1.5, 77), (81.5, 1.5, 81), (83, 1, 79), (84, 2, 77), (86, 2, 74),
        (88, 2, 81), (90, 2, 84), (92, 2, 81), (94, 2, 77),
        # Bars 12-15 (Resolution turnaround)
        (96, 1.5, 79), (97.5, 1.5, 82), (99, 1, 81), (100, 2, 79), (102, 2, 77),
        (104, 2, 74), (106, 2, 77), (108, 2, 79), (110, 2, 77),
        (112, 2, 76), (114, 1, 77), (115, 1, 79), (116, 2, 81), (118, 2, 79),
        (120, 3, 76), (123, 1, 74), (124, 2, 73), (126, 2, 76),
    ]
    for pos, dur, m in melody:
        add_gb_note(
            buf,
            SR_BGM,
            pos * e,
            dur * e * 0.92,
            m,
            0.27,
            channel="pulse50",
            sustain=0.52,
            vibrato=(dur >= 2.5),
        )
        # Subtle lower-third/fifth pulse25 harmony on strong accents
        if pos % 4 == 0:
            add_gb_note(buf, SR_BGM, pos * e, dur * e * 0.85, m - 5, 0.11, channel="pulse25", sustain=0.40)

    return buf


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    bgms = {
        "bgm_lobby.ogg": build_bgm_lobby(),
        "bgm_table.ogg": build_bgm_table(),
        "bgm_table_mid.ogg": build_bgm_table_mid(),
        "bgm_final_round.ogg": build_bgm_final_round(),
    }
    total_bytes = 0
    for name, samples in bgms.items():
        p = OUT_DIR / name
        encode_ogg(samples, p, sr=SR_BGM, quality=3)
        sz = p.stat().st_size
        total_bytes += sz
        print(f"Generated {p.name:20s} ({len(samples)/SR_BGM:5.2f}s, {sz/1024:6.1f} KB)")

    for name, samples in build_sfx_assets().items():
        p = OUT_DIR / name
        write_wav_mono16(p, samples, sr=SR_SFX)
        sz = p.stat().st_size
        total_bytes += sz
        print(f"Generated {p.name:20s} ({len(samples)/SR_SFX:5.2f}s, {sz/1024:6.1f} KB)")

    print(f"\nTotal generated 8-bit audio assets: {total_bytes/1024:.1f} KB ({len(bgms)+10} files)")


if __name__ == "__main__":
    main()
