#!/usr/bin/env python3
#
# TPC-VModem - shared GPIO sound server
#
# Emits Dial tone, DTMF, ringback, V.34 handshake and line noise via GPIO18.
#
# Developed for TPC-VModem:
#   Gianpaolo Del Matto (THE PHINTAGE COLLECTOR), 2026
#
# Part of TPC-VModem, an extension of Oliver Molini's original
# VMODEM project (2020-2022).
#
# License: Creative Commons Attribution-NonCommercial-ShareAlike 4.0
# https://creativecommons.org/licenses/by-nc-sa/4.0/
#
import os
import sys
import time
from pathlib import Path

# The daemon is launched directly from libexec; the shared module lives in lib.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib" / "vmodem"))
from soundd import (
    GPIO_PIN, DIALTONE_FREQ, RINGBACK_TONE_SECONDS, DTMF,
    DTMF_TIME, DTMF_GAP, V34_CHUNK_MS, active, wait,
    make_dual_tone, load_v34_cache, v34_pulses, cli_main,
)

import lgpio

GPIO_CHIP = int(os.environ.get("VMODEM_GPIO_CHIP", "0"))
CLIENT_ERRORS = (OSError, RuntimeError, ValueError, lgpio.error)


def prepare_dial(chip):
    # open_gpio already claims the output group at level zero.
    pass


def open_gpio():
    chip = lgpio.gpiochip_open(GPIO_CHIP)
    try:
        lgpio.group_claim_output(chip, [GPIO_PIN], [0])
    except Exception:
        lgpio.gpiochip_close(chip)
        raise
    return chip


def gpio_pulse(level, duration_us):
    # Masks are group-relative: GPIO18 is bit zero of our one-pin group.
    return lgpio.pulse(int(bool(level)), 1, duration_us)


def wave_busy(chip):
    return bool(lgpio.tx_busy(chip, GPIO_PIN, lgpio.TX_WAVE))


def stop_wave(chip):
    # lgpio has no wave-stop call. Freeing the group cancels queued waves;
    # reclaim it at level zero before the next command.
    if wave_busy(chip) or lgpio.tx_busy(chip, GPIO_PIN, lgpio.TX_PWM):
        lgpio.group_free(chip, GPIO_PIN)
        lgpio.group_claim_output(chip, [GPIO_PIN], [0])
    lgpio.gpio_write(chip, GPIO_PIN, 0)


def queue_wave(chip, pulses, keep_running):
    while keep_running():
        if lgpio.tx_room(chip, GPIO_PIN, lgpio.TX_WAVE) > 0:
            if keep_running():
                lgpio.tx_wave(chip, GPIO_PIN, pulses)
                return True
            return False
        time.sleep(0.002)
    return False


def drain_waves(chip, keep_running):
    while keep_running() and wave_busy(chip):
        time.sleep(0.002)


def tone(chip, freq, duration=None):
    # Use lgpio's native software-timed pulse generator. Preserve the
    # integer-microsecond period of the original square wave.
    if duration == 0:
        return
    period = int(round(1000000.0 / freq))
    high = period // 2
    try:
        lgpio.tx_pulse(chip, GPIO_PIN, high, period - high)
        if duration is None:
            while active():
                time.sleep(0.05)
        else:
            wait(duration)
    finally:
        if lgpio.tx_busy(chip, GPIO_PIN, lgpio.TX_PWM):
            lgpio.tx_pulse(chip, GPIO_PIN, 0, 0)
        lgpio.gpio_write(chip, GPIO_PIN, 0)


def play_pulses(chip, pulses):
    try:
        if queue_wave(chip, pulses, active):
            drain_waves(chip, active)
    finally:
        stop_wave(chip)


def play_ringback(chip, cycles, pause_seconds):
    for cycle in range(cycles):
        if not active():
            break
        tone(chip, DIALTONE_FREQ, RINGBACK_TONE_SECONDS)
        if cycle < cycles - 1:
            wait(pause_seconds)


def play_dtmf(chip, number):
    for digit in number:
        if not active():
            break
        if digit not in DTMF:
            continue
        freq1, freq2 = DTMF[digit]
        play_pulses(chip, make_dual_tone(freq1, freq2, DTMF_TIME, gpio_pulse))
        if active():
            wait(DTMF_GAP)


def play_v34(chip):
    """Stream the existing packed V.34 cache using lgpio's wave queue."""
    sample_rate, count, data = load_v34_cache()
    sample_us = 1000000 // sample_rate
    chunk_samples = sample_rate * V34_CHUNK_MS // 1000
    try:
        for start in range(0, count, chunk_samples):
            if not active():
                break
            pulses = v34_pulses(data, start, min(start + chunk_samples, count), sample_us, gpio_pulse)
            if not queue_wave(chip, pulses, active):
                break
        drain_waves(chip, active)
    finally:
        stop_wave(chip)


def cleanup_gpio(chip):
    """Complete hardware cleanup before the lease becomes available."""
    try:
        stop_wave(chip)
    finally:
        lgpio.gpiochip_close(chip)


class NoiseStream:
    """PPP software waveform buffering; the shared daemon owns the GPIO lease."""

    def __init__(self, chip, keep_running, pause):
        self.chip = chip
        self.keep_running = keep_running
        self.pause = pause
        self.queue_capacity = lgpio.tx_room(chip, GPIO_PIN, lgpio.TX_WAVE)

    def ready(self):
        while (self.keep_running() and
               lgpio.tx_room(self.chip, GPIO_PIN, lgpio.TX_WAVE) < max(1, self.queue_capacity - 1)):
            self.pause(0.004)
        return self.keep_running()

    def send(self, pulses):
        return queue_wave(self.chip, pulses, self.keep_running)

    def drain(self):
        drain_waves(self.chip, self.keep_running)


if __name__ == "__main__":
    sys.exit(cli_main(sys.modules[__name__]))
