"""Speak a line into a WAV through an effect (macOS `say`, then numpy/scipy).

  python voice_fx.py <fx> <voice> <rate> <slow> <out.wav> <text>

fx "cosmic" (the Elder Spiral): a voice from across the void. The line is
slowed down (`slow` < 1: deeper and more deliberate), doubled with a slightly
detuned copy (a faint chorus), and given a big Schroeder reverb whose tail is
cut short, so lines don't wait long on each other.
"""
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np
from scipy.signal import lfilter

fx, voice, rate, slow, dst, text = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4]), sys.argv[5], sys.argv[6]
assert fx == 'cosmic', 'unknown fx: ' + fx
SR = 22050
TAIL = 1.5  # seconds of reverb after the last word

fd, raw = tempfile.mkstemp(suffix='.wav')
os.close(fd)
try:
    subprocess.run(['say', '-v', voice, '-r', str(rate), '--file-format=WAVE', '--data-format=LEI16@%d' % SR, '-o', raw, text],
                   check=True, timeout=30)
    w = wave.open(raw)
    x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float64) / 32768
    w.close()
finally:
    os.unlink(raw)


def resample(sig, factor):
    """play `sig` at `factor` speed (pitch moves with it)"""
    idx = np.arange(0, len(sig) - 1, factor)
    return np.interp(idx, np.arange(len(sig)), sig)


v = resample(x, slow)
chorus = resample(x, slow * 1.012)
n = max(len(v), len(chorus))
v = np.pad(v, (0, n - len(v))) + 0.35 * np.pad(chorus, (0, n - len(chorus)))

dry = np.pad(v, (0, int(SR * TAIL)))
wet = np.zeros_like(dry)
for ms, g in ((50.7, 0.84), (56.3, 0.83), (61.1, 0.82), (68.9, 0.81)):  # feedback combs
    d = int(SR * ms / 1000)
    a = np.zeros(d + 1)
    a[0], a[d] = 1, -g
    wet += lfilter([1.0], a, dry) / 4
for ms, g in ((12.6, 0.7), (4.1, 0.7)):  # allpasses
    d = int(SR * ms / 1000)
    b, a = np.zeros(d + 1), np.zeros(d + 1)
    b[0], b[d], a[0], a[d] = -g, 1, 1, -g
    wet = lfilter(b, a, wet)
out = 0.75 * dry + 0.45 * wet
fade = int(SR * 0.6)
out[-fade:] *= np.linspace(1, 0, fade)
out = out / max(1e-9, np.max(np.abs(out))) * 0.9

tmp = dst + '.tmp'
o = wave.open(tmp, 'wb')
o.setnchannels(1)
o.setsampwidth(2)
o.setframerate(SR)
o.writeframes((out * 32767).astype(np.int16).tobytes())
o.close()
os.replace(tmp, dst)
