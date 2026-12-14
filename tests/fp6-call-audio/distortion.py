# How cleanly imsd-media's playback gain treats the far end's voice (tests/fp6-call-audio.nix): the
# same call decoded at unity gain (the reference: the gain stage passes it untouched) and at a
# higher PLAY_GAIN, both as imsd-media handed them to pw-play (its PCM dumps), lined up to the
# sample. In each loud 10 ms frame the best single gain is fitted; what's left is distortion: a
# hard clip, or a gain that moves fast within a frame (a stepping limiter at a word's onset: the
# speakerphone's roughness, 2026-12-14). A gain that glides leaves almost none.
#   distortion.py <reference call dir> <call dir>
#   prints JSON: distortion_db (residual over signal, loud frames), worst_frames_db (the worst 2%)
import json, sys
import numpy as np
s16 = lambda p: np.fromfile(p, '<i2').astype(np.float64) / 32768
a, b = s16(f'{sys.argv[1]}/dut.pcm'), s16(f'{sys.argv[2]}/dut.pcm')
n = min(len(a), len(b)); N = 1 << int(np.ceil(np.log2(2 * n)))
xc = np.fft.irfft(np.fft.rfft(b[:n], N) * np.conj(np.fft.rfft(a[:n], N)), N)
idx = np.r_[np.arange(0, 4000), np.arange(N - 4000, N)]            # within +-250 ms
l = int(idx[np.argmax(xc[idx])]); l = l if l < N // 2 else l - N
a2, b2 = (a[:len(b) - l], b[l:]) if l >= 0 else (a[-l:], b)
fr = 160; m = min(len(a2), len(b2)) // fr * fr
A, B = a2[:m].reshape(-1, fr), b2[:m].reshape(-1, fr)
e = (B ** 2).sum(1); g = (A * B).sum(1) / np.maximum((A * A).sum(1), 1e-12)
r = ((B - g[:, None] * A) ** 2).sum(1); loud = e > 0.1 * e.max()
w = np.sort(10 * np.log10(r[loud] / e[loud] + 1e-12))
print(json.dumps({"lag_samples": l,
                  "distortion_db": round(float(10 * np.log10(r[loud].sum() / e[loud].sum() + 1e-12)), 1),
                  "worst_frames_db": round(float(w[-max(1, len(w) // 50):].mean()), 1),
                  "frames": int(loud.sum())}))
