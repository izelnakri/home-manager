# The earpiece-to-speakerphone scene of tests/fp6-call-audio.nix: at <t> s the phone's speaker
# and microphone nodes go and come back (callaudiod switching the card's profile), the echo 10 dB
# louder on another path (the loudspeaker), the near end 10 dB quieter (the phone on the table).
# From the microphone's own sound, the speaker's and what the call sent:
#   - the echo removed in the first 2 s the new path is live (the canceller re-learning), and after;
#   - the echo path as the microphone heard it, before and after (the switch really happened);
#   - the near end as sent, after the switch against before: in its first second, and settled
#     (after 2.5 s of speech: the level control making up for the distance).
#
#   modeswitch.py <dir> <t-live> [t-gone]     prints the numbers as JSON
import json, sys
import numpy as np

d, t_sw = sys.argv[1], float(sys.argv[2])
# <t>: when the new echo path went live; [t-gone]: when the devices went (before: up to then)
t_gone = float(sys.argv[3]) if len(sys.argv) > 3 else 21.0
fs, fr = 16000, 320
s16 = lambda p: np.fromfile(p, '<i2').astype(np.float64) / 32768
mic, spk, up = s16(f'{d}/mic.s16'), s16(f'{d}/spk.s16'), s16(f'{d}/peer.pcm')

def frames(x):
    k = len(x) // fr
    return (x[:k * fr].reshape(k, fr) ** 2).mean(1)

# The call's delay (codec, network), from the near end talking alone at the ear (8.5-14 s: no
# echo, nothing else in the uplink). Was: over the whole recording, where the echo (cancelled,
# so missing from the uplink) and the switch's gap gave other peaks: a wrong lag misread every
# window after it, the scene flaky (3 of 4 runs, 2026-12-14).
def env_lag(ref, sig, max_s=1.5, t0=8.5, t1=14.0):
    a, b = [np.maximum(10 * np.log10(frames(x) + 1e-10), -70) for x in (ref, sig)]
    i0, i1 = int(t0 * fs / fr), int(t1 * fs / fr)
    x = a[i0:i1] - a[i0:i1].mean()
    best, lag = -np.inf, 0
    for l in range(int(max_s * fs / fr)):
        y = b[i0 + l:i1 + l]
        if len(y) < len(x): break
        y = y - y.mean()
        c = np.dot(x, y) / (np.linalg.norm(x) * np.linalg.norm(y) + 1e-12)
        if c > best:
            best, lag = c, l
    return lag

Pm = frames(mic); k = len(Pm)
def on_mic(x, lag):
    P = frames(x)[lag:]
    return np.pad(P, (0, max(0, k - len(P))))[:k]
Ps, Pu = on_mic(spk, 0), on_mic(up, env_lag(mic, up))
t = np.arange(k) * fr / fs
dbf = lambda P: 10 * np.log10(P + 1e-12)
far = Ps > 10 ** (-45 / 10)
def med(x, m):
    return float(np.median(x[m])) if m.any() else float('nan')
# The echo path: the microphone's energy over the speaker's in a window (was the median of 20 ms
# frames' ratios: the remade speaker's recording shifts against the microphone's by a few frames,
# and on speech that biased the median by up to 6 dB, run to run).
def path(m):
    return float(10 * np.log10(Pm[m].sum() / Ps[m].sum())) if m.any() else float('nan')
win = lambda a, b: (t >= a) & (t < b)
# the near end alone, by the microphone's own level (no far end then): 8-14 s at the ear,
# 30-34.5 s on the table (the far end alone 20-29.5 s)
near_before, near_after = win(8.5, 13.5) & ~far, win(30.5, 34) & ~far
loud = lambda m: m & (Pm > 10 ** (-60 / 10))
r = {
    # (the first 2 s the new path is live: the canceller re-learning; then the rest of the far
    # end's speech, to 29.5 s)
    'echo_removed_first_2s_db': med(dbf(Pm) - dbf(Pu), win(t_sw + 0.3, t_sw + 2.3) & far),
    'echo_removed_after_db': med(dbf(Pm) - dbf(Pu), win(t_sw + 2.3, 29.5) & far),
    'echo_removed_before_db': med(dbf(Pm) - dbf(Pu), win(t_gone - 1, t_gone) & far),
    # the microphone against the speaker, the far end alone: before (20-21 s) and after
    'echo_path_before_db': path(win(20.2, t_gone) & far),
    'echo_path_after_db': path(win(t_sw + 0.3, 29.5) & far),
    'near_mic_before_db': med(dbf(Pm), loud(near_before)),
    'near_mic_after_db': med(dbf(Pm), loud(near_after)),
}
# The near end as sent: its loud frames (90th percentile of 20 ms frames: speech, not pauses).
def p90(x, t0, t1):
    seg = x[int(t0 * fs):int(t1 * fs)]
    return float(np.percentile(dbf(frames(seg)), 90))
lag_s = env_lag(mic, up) * fr / fs                 # the call's delay (codec, network)
before = p90(up, 8.5 + lag_s, 14 + lag_s)
r['call_delay_s'] = lag_s
r['near_sent_before_db'] = before
r['near_sent_first_s_db'] = p90(up, 30 + lag_s, 31 + lag_s) - before
r['near_sent_settled_db'] = p90(up, 32.5 + lag_s, 34 + lag_s) - before
print(json.dumps(r, indent=1))
