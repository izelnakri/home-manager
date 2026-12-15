# The headset scene of tests/fp6-call-audio.nix: a call that starts on the phone, moves to a
# headset when the headset becomes the default (as when a Bluetooth headset connects) and comes
# back when the phone's devices are the default again. From the speakers' recordings (phone,
# headset) and the uplink: where the far end's voice played, and that the near end still went out.
#
#   headset.py <dir> <to-headset-s> <back-s>     prints the numbers as JSON
import json, sys
import numpy as np

d, t_in, t_back = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
fs = 16000
s16 = lambda p: np.fromfile(p, '<i2').astype(np.float64) / 32768
lvl = lambda x, t0, t1: float(10 * np.log10(np.mean(x[int(t0 * fs):int(t1 * fs)] ** 2) + 1e-12))
phone, head, up = s16(f'{d}/spk.s16'), s16(f'{d}/headset-spk.s16'), s16(f'{d}/peer.pcm')
# the far end talks 14-20 s and 20-25 s (speech.py); a second for the switch to settle
print(json.dumps({
    'on_headset_phone_db': lvl(phone, t_in + 3, t_back - 0.5),
    'on_headset_headset_db': lvl(head, t_in + 3, t_back - 0.5),
    'back_phone_db': lvl(phone, t_back + 1, 25),
    'back_headset_db': lvl(head, t_back + 1, 25),
    # the headset's microphone (the near end's voice, 14-20 s) in what the call sent
    'on_headset_uplink_db': lvl(up, t_in + 3.5, t_back),
}, indent=1))
