# The call's two voices for tests/fp6-call-audio.nix, from espeak-ng's WAVs (22050 Hz) at 16 kHz,
# on one timeline (seconds):
#   far:  2-8 alone (the echo, the canceller learning it) | 14-20 with the near end | 20-25 alone
#   near:                     8-14 alone                  | 14-20 with the far end
# and for the earpiece-to-speakerphone scene (nearsw.s16): the near end again at 25.5-30, alone,
# 10 dB quieter (the phone on the table now, not at the ear), plus speakerphone's microphone
# boost (UCM's, in dB: the analog stage is outside the simulated graph).
#
#   speech.py <dir with near1.wav near2.wav far1.wav far2.wav far3.wav> <out-dir> <seconds> [boost-dB]
import sys, wave
import numpy as np
from scipy.signal import resample_poly

src, out, secs = sys.argv[1], sys.argv[2], float(sys.argv[3])
boost = float(sys.argv[4]) if len(sys.argv) > 4 else 0.0
fs = 16000

def load(name, rms_db):
    with wave.open(f'{src}/{name}.wav') as w:
        x = np.frombuffer(w.readframes(w.getnframes()), '<i2').astype(np.float64) / 32768
        x = resample_poly(x, fs, w.getframerate())
    act = x[np.abs(x) > 1e-3]
    return x * 10 ** (rms_db / 20) / np.sqrt(np.mean(act ** 2))

def place(track, x, t0, t1):
    i0, n = int(t0 * fs), int((t1 - t0) * fs)
    x = x[:n]
    track[i0:i0 + len(x)] += x

near, far = np.zeros(int(secs * fs)), np.zeros(int(secs * fs))
# the near end at -30 dBFS (a phone at arm's length, as measured on the phone), the far end at -20
place(far, load('far1', -20), 2, 8)
place(near, load('near1', -30), 8, 14)
place(near, load('near2', -30), 14, 20)
place(far, load('far2', -20), 14, 20)
place(far, load('far3', -20), 20, 25)
nearsw, nearsw0 = near.copy(), near.copy()
place(nearsw, load('near1', -40 + boost), 25.5, 30)
place(nearsw0, load('near1', -40), 25.5, 30)        # without the boost: the test's check of itself
for name, t in (('near', near), ('far', far), ('nearsw', nearsw), ('nearsw0', nearsw0)):
    (np.clip(t, -1, 32767 / 32768) * 32768).astype('<i2').tofile(f'{out}/{name}.s16')
