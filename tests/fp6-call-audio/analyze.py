# The measurements for tests/fp6-call-audio.nix, from one simulated call: what the microphone
# node, the speaker node and the echo canceller's output carried (recorded in the call), the near
# end's voice (its file), and what each side decoded (imsd-media's PCM dumps).
#
# Who talks when comes from the sources themselves (the speaker's recording: the far end; the near
# end's file, placed where it lies in the microphone), the signals lined up by their loudness
# envelopes (robust to the canceller's and the codec's processing). Where the far end talks alone,
# all the microphone hears is the echo.
#
#   analyze.py <dir> <near.s16> <far.s16> <play-gain>     prints the numbers as JSON
import json, sys
import numpy as np

d, near_path, far_path, play_gain = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
fs, fr = 16000, 320            # 20 ms frames
s16 = lambda p: np.fromfile(p, '<i2').astype(np.float64) / 32768
mic, spk, aec = s16(f'{d}/mic.s16'), s16(f'{d}/spk.s16'), s16(f'{d}/aec.s16')
near_src, up, far = s16(near_path), s16(f'{d}/peer.pcm'), s16(far_path)
db = lambda p: float(10 * np.log10(np.mean(p) + 1e-12)) if np.size(p) else float('nan')

def frames(x):
    k = len(x) // fr
    return (x[:k * fr].reshape(k, fr) ** 2).mean(1)

def env_lag(ref, sig, max_s=2.0):
    """How much later sig follows ref, in frames, by their log-energy envelopes."""
    a, b = [np.maximum(10 * np.log10(frames(x) + 1e-10), -70) for x in (ref, sig)]
    a, b = a - a.mean(), b - b.mean()
    best, lag = -np.inf, 0
    for l in range(int(max_s * fs / fr)):
        n = min(len(a), len(b) - l)
        c = np.dot(a[:n], b[l:l + n]) / n
        if c > best:
            best, lag = c, l
    return lag

# Everything on the microphone's frames.
Pm = frames(mic)
k = len(Pm)
def on_mic(x, lag):
    P = frames(x)[lag:]
    return np.pad(P, (0, max(0, k - len(P))))[:k]
Ps = on_mic(spk, 0)                               # the speaker, on the same clock
ln = env_lag(near_src, mic)                       # the near end's file starts this late in the mic
Pn = np.zeros(k)
src = frames(near_src)[:k - ln]
Pn[ln:ln + len(src)] = src
Pu, Pa = on_mic(up, env_lag(mic, up)), on_mic(aec, env_lag(mic, aec, 0.5))
far_on, near_on = Ps > 10 ** (-45 / 10), Pn > 10 ** (-50 / 10)
# "alone" keeps 300 ms clear of the other side (speech's quiet edges, the canceller's tail)
grow = lambda m: np.convolve(m.astype(float), np.ones(31), 'same') > 0
far_only, near_only, both = far_on & ~grow(near_on), near_on & ~grow(far_on), near_on & far_on
# per frame, in dB, the median: a few loud frames don't decide
ddb = lambda a, b, m: float(np.median(10 * np.log10(a[m] + 1e-12) - 10 * np.log10(b[m] + 1e-12))) if m.any() else float('nan')
gain_near = ddb(Pu, Pn, near_only)
tf = np.arange(k) * fr / fs
def wratio(t0, t1):
    m = (tf >= t0) & (tf < t1)
    return float(10 * np.log10(Pu[m].sum() + 1e-12) - 10 * np.log10(Pn[m].sum() + 1e-12))
r = {
    'frames': {'far_only': int(far_only.sum()), 'near_only': int(near_only.sum()), 'double_talk': int(both.sum())},
    # the microphone's samples at full scale, of all the call sent
    'uplink_clipped_pct': float(100 * np.mean(np.abs(up) >= 32000 / 32768)),
    # the near end's voice as sent, alone
    'uplink_level_db': db(Pu[near_only]),
    # the echo as the microphone heard it, over what went on of it, the far end alone: by the
    # canceller itself, and as the call sent it (the codec and imsd-media after it)
    'canceller_echo_removed_db': ddb(Pm, Pa, far_only),
    'echo_removed_db': ddb(Pm, Pu, far_only),
    # the near end's voice while the far end talks, against while it talks alone (0 = kept whole)
    # By the energy of whole windows, 14-20 s (both talk) against 8-14 s (the near end alone), the
    # call's voice over the near end's own: a frame or two of misalignment doesn't move it. (Was
    # the median of 20 ms frames, ddb(Pu, Pn, both) - gain_near: speech is so bursty that it swung
    # by 15 dB from run to run, -38 to +13 in the headset scene; 2026-12-14.)
    'double_talk_kept_db': wratio(14.3, 19.7) - wratio(8.3, 13.7),
    # the speaker against the far end's own voice (the codec keeps its level): the playback gain
    'downlink_gain_db': db(frames(spk)) - db(frames(far)),
    'downlink_gain_expected_db': float(20 * np.log10(play_gain)),
    'speaker_clipped_pct': float(100 * np.mean(np.abs(spk) >= 32000 / 32768)),
}
print(json.dumps(r, indent=1))
