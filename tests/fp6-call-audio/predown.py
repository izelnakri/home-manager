# The answered-in-the-profile-switch scene's figures (tests/fp6-call-audio.nix), from the phone's
# imsd-media: its closing stats line (frames from the microphone, frames played of those received)
# and what it sent, as the network decoded it (peer.pcm), from 3 s on.
#   predown.py <call dir> <secs>
import json, re, sys
import numpy as np
d, secs = sys.argv[1], float(sys.argv[2])
log = open(f"{d}/dut.log").read()
m = re.search(r"codec=\S+ tx=(\d+) tx_mic=(\d+) .*? rx=(\d+) rx_played=(\d+)", log)
tx, mic, rx, played = (int(x) for x in m.groups()) if m else (0, 0, 0, 0)
sent = np.fromfile(f"{d}/peer.pcm", dtype=np.int16).astype(float) / 32768
tail = sent[3 * 16000:]
level = 10 * np.log10(np.mean(tail ** 2) + 1e-12) if len(tail) else -120.0
print(json.dumps({
    "mic_frames": mic, "frames_sent": tx, "received": rx,
    "played_pct": round(100 * played / rx, 1) if rx else 0.0,
    "sent_level_db": round(float(level), 1),
    "restarts": len(re.findall(r"started again", log)),
}))
