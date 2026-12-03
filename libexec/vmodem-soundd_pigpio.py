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

import pigpio

GPIO_MASK = 1 << GPIO_PIN
CLIENT_ERRORS = (OSError, RuntimeError, ValueError)


def gpio_pulse(level, duration_us):
    return pigpio.pulse(GPIO_MASK if level else 0,
                        0 if level else GPIO_MASK, duration_us)


def prepare_dial(pi):
    pi.set_mode(GPIO_PIN, pigpio.OUTPUT)
    pi.write(GPIO_PIN, 0)


def open_gpio():
    pi = pigpio.pi()
    if not pi.connected:
        raise RuntimeError("Cannot connect to pigpiod (try: sudo pigpiod)")
    return pi


def create_square_wave(pi, freq):
    """Create one repeating square-wave cycle for a single frequency."""
    period_us = int(round(1000000.0 / freq))
    high_us = period_us // 2
    low_us = period_us - high_us

    pi.wave_add_new()
    pi.wave_add_generic([
        pigpio.pulse(GPIO_MASK, 0, high_us),
        pigpio.pulse(0, GPIO_MASK, low_us),
    ])
    wave_id = pi.wave_create()
    if wave_id < 0:
        raise RuntimeError(f"pigpio wave_create failed: {wave_id}")
    return wave_id


def tone(pi, freq, duration=None):
    wave_id = None

    try:
        pi.set_mode(GPIO_PIN, pigpio.OUTPUT)
        pi.write(GPIO_PIN, 0)

        wave_id = create_square_wave(pi, freq)
        pi.wave_send_repeat(wave_id)

        if duration is not None:
            end = time.monotonic() + duration
            while active() and time.monotonic() < end:
                time.sleep(0.05)
        else:
            while active():
                time.sleep(0.1)

    finally:
        pi.wave_tx_stop()
        if wave_id is not None:
            pi.wave_delete(wave_id)
        pi.write(GPIO_PIN, 0)


def play_pulses(pi, pulses):
    """Play one short DMA waveform; stop it promptly on SIGTERM/SIGINT."""
    pi.wave_add_new()
    pi.wave_add_generic(pulses)
    wave_id = pi.wave_create()
    if wave_id < 0:
        raise RuntimeError(f"pigpio wave_create failed: {wave_id}")

    try:
        pi.wave_send_once(wave_id)
        while active() and pi.wave_tx_busy():
            time.sleep(0.005)
    finally:
        if pi.wave_tx_busy():
            pi.wave_tx_stop()
        pi.wave_delete(wave_id)
        pi.write(GPIO_PIN, 0)


def play_ringback(pi, cycles, pause_seconds):
    """425 Hz ringback with configurable pauses between rings."""
    wave_id = None

    try:
        pi.set_mode(GPIO_PIN, pigpio.OUTPUT)
        pi.write(GPIO_PIN, 0)

        wave_id = create_square_wave(pi, DIALTONE_FREQ)

        for cycle in range(cycles):
            if not active():
                break

            pi.wave_send_repeat(wave_id)
            wait(RINGBACK_TONE_SECONDS)
            pi.wave_tx_stop()
            pi.write(GPIO_PIN, 0)

            # No extra pause after the final ring.
            if cycle < cycles - 1:
                wait(pause_seconds)

    finally:
        pi.wave_tx_stop()
        if wave_id is not None:
            pi.wave_delete(wave_id)
        pi.write(GPIO_PIN, 0)


def play_dtmf(pi, number):

    try:
        pi.set_mode(GPIO_PIN, pigpio.OUTPUT)
        pi.write(GPIO_PIN, 0)

        for digit in number:
            if not active():
                break
            if digit not in DTMF:
                continue

            freq1, freq2 = DTMF[digit]
            pulses = make_dual_tone(freq1, freq2, DTMF_TIME, gpio_pulse)

            # pigpiod outputs this short waveform via DMA.
            play_pulses(pi, pulses)

            if active():
                wait(DTMF_GAP)

    finally:
        pi.wave_tx_stop()
        pi.write(GPIO_PIN, 0)


def play_v34(pi):
    """Stream the prepared V.8/V.34 handshake using pigpio DMA waves."""
    sample_rate, count, data = load_v34_cache()
    # 40 kHz GPIO sample rate = 25 us, exact integer pigpio timing.
    sample_us = 1000000 // sample_rate
    chunk_samples = sample_rate * V34_CHUNK_MS // 1000
    previous_id = None
    try:
        pi.set_mode(GPIO_PIN, pigpio.OUTPUT)
        pi.write(GPIO_PIN, 0)
        pi.wave_clear()
        for start in range(0, count, chunk_samples):
            if not active():
                break
            pulses = v34_pulses(data, start, min(start + chunk_samples, count), sample_us, gpio_pulse)
            pi.wave_add_new()
            pi.wave_add_generic(pulses)
            wave_id = pi.wave_create_and_pad(50)
            if wave_id < 0:
                raise RuntimeError(f"pigpio V.34 wave_create failed: {wave_id}")

            if previous_id is None:
                pi.wave_send_once(wave_id)
            elif pi.wave_tx_busy():
                # Let pigpio switch on the precise previous-wave boundary.
                pi.wave_send_using_mode(wave_id, pigpio.WAVE_MODE_ONE_SHOT_SYNC)
                while active():
                    active_wave = pi.wave_tx_at()
                    if active_wave == wave_id:
                        break
                    if active_wave == pigpio.NO_TX_WAVE:
                        # A slow Pi may underrun while preparing the next wave.
                        print("vmodem-soundd: V.34 playback underrun", file=sys.stderr)
                        pi.wave_send_once(wave_id)
                        break
                    time.sleep(0.004)
                if not active():
                    break
                pi.wave_delete(previous_id)
            else:
                print("vmodem-soundd: V.34 playback underrun", file=sys.stderr)
                pi.wave_delete(previous_id)
                pi.wave_send_once(wave_id)
            previous_id = wave_id

        while active() and pi.wave_tx_busy():
            time.sleep(0.01)
    finally:
        pi.wave_tx_stop()
        pi.wave_clear()
        pi.write(GPIO_PIN, 0)


def cleanup_gpio(pi):
    """Complete hardware cleanup before the lease becomes available."""
    try:
        pi.wave_tx_stop()
        pi.wave_clear()
        pi.write(GPIO_PIN, 0)
    finally:
        pi.stop()


class NoiseStream:
    """PPP DMA waveform buffering; the shared daemon owns the GPIO lease."""

    def __init__(self, pi, keep_running, pause):
        self.pi = pi
        self.keep_running = keep_running
        self.pause = pause
        prepare_dial(pi)
        pi.wave_clear()
        self.previous_id = None

    def ready(self):
        return self.keep_running()

    def send(self, pulses):
        pi = self.pi
        previous_id = self.previous_id
        pi.wave_add_new()
        pi.wave_add_generic(pulses)
        wave_id = pi.wave_create_and_pad(50)
        if wave_id < 0:
            raise RuntimeError(f'pigpio cannot allocate wave: {wave_id}')
        if previous_id is None or not pi.wave_tx_busy():
            if previous_id is not None:
                print('vmodem-soundd: PPP audio underrun', file=sys.stderr)
            pi.wave_send_once(wave_id)
        else:
            pi.wave_send_using_mode(wave_id, pigpio.WAVE_MODE_ONE_SHOT_SYNC)
            while self.keep_running():
                wave_at = pi.wave_tx_at()
                if wave_at in (wave_id, pigpio.NO_TX_WAVE):
                    break
                self.pause(0.004)
            if not self.keep_running():
                return False
        if previous_id is not None:
            pi.wave_delete(previous_id)
        self.previous_id = wave_id
        return True

    def drain(self):
        while self.keep_running() and self.pi.wave_tx_busy():
            self.pause(0.01)


if __name__ == "__main__":
    sys.exit(cli_main(sys.modules[__name__]))
