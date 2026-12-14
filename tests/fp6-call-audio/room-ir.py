# The room's echo path for tests/fp6-call-audio.nix, as an impulse response for PipeWire's
# convolver (the room is a filter-chain in the graph, fp6-call-audio.nix: the echo reaches the
# canceller as soon as on the phone): 50 ms to the microphone, then 80 ms of reflections fading
# with a 20 ms time constant, at the coupling given. Also the near end's voice as a stereo file,
# left channel only (the room's other input is the speaker).
#
#   room-ir.py <ir.wav> <coupling-dB> <near.s16> <near-stereo.s16> [delay-ms seed]
import sys, wave
import numpy as np

ir_path, coupling_db, near_path, near2_path = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4]
delay_ms, seed = (float(sys.argv[5]), int(sys.argv[6])) if len(sys.argv) > 6 else (50.0, 1)
fs = 48000
rng = np.random.default_rng(seed)
d = int(delay_ms / 1000 * fs)
h = np.zeros(d + int(0.08 * fs))
h[d] = 1.0
n = len(h) - d - 1
h[d + 1:] = 0.3 * rng.standard_normal(n) * np.exp(-np.arange(n) / (0.02 * fs))
h *= 10 ** (coupling_db / 20) / np.sqrt(np.sum(h ** 2))
with wave.open(ir_path, 'wb') as w:       # 16-bit is plenty for an impulse response at -20 dB
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(fs)
    w.writeframes((np.clip(h, -1, 1) * 32767).astype('<i2').tobytes())

near = np.fromfile(near_path, '<i2').astype(np.float64)
near += rng.standard_normal(len(near)) * 32768 * 10 ** (-65 / 20)   # the room's own noise
st = np.zeros((len(near), 2)); st[:, 0] = near
np.clip(st, -32768, 32767).astype('<i2').tofile(near2_path)
