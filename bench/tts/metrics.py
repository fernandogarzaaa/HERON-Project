"""Timing math for the TTS bake-off. Standard library only."""

from __future__ import annotations

import statistics


def real_time_factor(wall_seconds: float, audio_seconds: float) -> float:
    """Wall-clock seconds of compute per second of audio.

    Below 1 the engine is faster than real time. Above 1 it is slower.
    """
    if wall_seconds < 0:
        raise ValueError("wall_seconds must be non-negative")
    if audio_seconds <= 0:
        raise ValueError("audio_seconds must be positive")
    return wall_seconds / audio_seconds


def audio_seconds(sample_count: int, sample_rate: int) -> float:
    if sample_count < 0:
        raise ValueError("sample_count must be non-negative")
    if sample_rate <= 0:
        raise ValueError("sample_rate must be positive")
    return sample_count / sample_rate


def times_realtime(rtf: float) -> float:
    """Audio seconds produced per second of compute. The inverse of RTF."""
    if rtf <= 0:
        raise ValueError("rtf must be positive")
    return 1.0 / rtf


def median(values: list[float]) -> float:
    if not values:
        raise ValueError("median of an empty list")
    return float(statistics.median(values))


def read_vm_kib(field: str) -> int | None:
    """Read one KiB field from /proc/self/status. None when /proc is absent."""
    try:
        with open("/proc/self/status", encoding="utf-8") as handle:
            for line in handle:
                if line.startswith(field + ":"):
                    return int(line.split()[1])
    except OSError:
        return None
    return None
