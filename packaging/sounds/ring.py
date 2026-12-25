#!/usr/bin/env python3
"""Makes the ringing of a call from Heron: ios/Heron/App/heron-ring.wav.

A soft phrase of plucked notes, repeated for 28 seconds, because iOS plays a notification's sound for
at most 30. The Mac app plays the same file (packaging/macos/build-app.sh copies it).
Written from scratch, so nobody else's sound is in it.

    python3 packaging/sounds/ring.py [out.wav]
"""
import math
import struct
import sys
from pathlib import Path

RATE = 16_000
PHRASE = 4.0
TIMES = 7
# When each note begins, in seconds, its pitch in hertz, and how loud it is.
NOTES = [(0.00, 523.25, 0.8), (0.18, 659.26, 0.8), (0.36, 783.99, 0.9), (0.72, 1046.50, 1.0), (1.40, 783.99, 0.7), (1.58, 1046.50, 0.9)]
# Overtones of a small wooden bar: how high, how loud, how fast they fade.
PARTIALS = [(1.0, 1.0, 4.0), (2.0, 0.22, 6.0), (3.93, 0.16, 11.0)]


def phrase():
    out = [0.0] * int(RATE * PHRASE)
    for start, pitch, loud in NOTES:
        first = int(start * RATE)
        for i in range(first, len(out)):
            t = (i - first) / RATE
            attack = min(t / 0.006, 1.0)
            out[i] += loud * attack * sum(a * math.exp(-t * fade) * math.sin(2 * math.pi * pitch * h * t) for h, a, fade in PARTIALS)
    top = max(map(abs, out))
    return [s / top * 0.6 for s in out]


def mulaw(sample):
    """G.711, half the size of 16-bit samples. iOS and macOS both play it."""
    value = int(sample * 32_635)
    sign = 0x80 if value < 0 else 0
    value = min(abs(value), 32_635) + 132
    exponent = value.bit_length() - 8
    return ~(sign | exponent << 4 | value >> (exponent + 3) & 0x0F) & 0xFF


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parents[2] / "ios/Heron/App/heron-ring.wav")
    data = bytes(map(mulaw, phrase())) * TIMES
    form = struct.pack("<HHIIHHH", 7, 1, RATE, RATE, 1, 8, 0)
    chunks = b"fmt " + struct.pack("<I", len(form)) + form + b"fact" + struct.pack("<II", 4, len(data)) + b"data" + struct.pack("<I", len(data)) + data
    out.write_bytes(b"RIFF" + struct.pack("<I", 4 + len(chunks)) + b"WAVE" + chunks)
    print(f"{out}: {len(data) / RATE:.0f} seconds, {out.stat().st_size // 1024} KB")


main()
