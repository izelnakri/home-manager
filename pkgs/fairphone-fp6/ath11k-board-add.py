#!/usr/bin/env python3
# ath11k's board-2.bin: add one board entry, or list the entries (the format of the kernel's
# drivers/net/wireless/ath/ath11k/core.h, "ATH11K_BD_IE_*"). The Fairphone 6 needs this: its Wi-Fi
# asks for variant "Fairphone_Gen_6", which linux-firmware's WCN6750 board-2.bin lacks, so ath11k
# fell back to generic RF calibration: weak on both bands, every 5 GHz authentication timed out
# (round 15; as found by Luma, github.com/SimplyLuma/luma/pull/326). The calibration itself is
# Fairphone's, on the phone's modem partition: never in git or the Nix store (sos-fp6-wifi-board).
#
#   ath11k-board-add.py add IN OUT NAME DATA    IN + one entry NAME (its data: the file DATA)
#   ath11k-board-add.py list FILE               the entries: name, data size, sha256 (12)
import hashlib
import struct
import sys

MAGIC = b"QCA-ATH11K-BOARD\0"
IE_BOARD, IE_REGDB = 0, 1  # top-level elements
IE_NAME, IE_DATA = 0, 1  # inside a board element


def pad4(b):
    return b + b"\0" * (-len(b) % 4)


def ie(kind, payload):
    return struct.pack("<II", kind, len(payload)) + pad4(payload)


def elements(buf, off):
    while off + 8 <= len(buf):
        kind, length = struct.unpack_from("<II", buf, off)
        off += 8
        if off + length > len(buf):
            raise SystemExit(f"element at {off - 8} runs past the end ({length} bytes)")
        yield kind, buf[off:off + length]
        off += length + (-length % 4)


def body_offset(buf):
    if not buf.startswith(MAGIC):
        raise SystemExit("not a board-2.bin (no QCA-ATH11K-BOARD magic)")
    return len(pad4(MAGIC))


def entries(buf):
    for kind, payload in elements(buf, body_offset(buf)):
        if kind not in (IE_BOARD, IE_REGDB):
            continue
        name, data = None, None
        for k, v in elements(payload, 0):
            if k == IE_NAME:
                name = v.decode("ascii", "replace")
            elif k == IE_DATA:
                data = v
        yield ("board" if kind == IE_BOARD else "regdb"), name, data


def main(argv):
    if len(argv) == 3 and argv[1] == "list":
        buf = open(argv[2], "rb").read()
        for kind, name, data in entries(buf):
            digest = hashlib.sha256(data or b"").hexdigest()[:12]
            print(f"{kind}\t{name}\t{len(data or b'')}\t{digest}")
        return 0
    if len(argv) == 6 and argv[1] == "add":
        _, _, src, out, name, data_file = argv
        buf = open(src, "rb").read()
        data = open(data_file, "rb").read()
        if not data:
            raise SystemExit(f"{data_file} is empty")
        names = [n for k, n, _ in entries(buf) if k == "board"]
        if name in names:
            raise SystemExit(f"{src} already has {name}")
        # (a trailing partial element would be a corrupt input: entries() above has read it all)
        buf = pad4(buf) + ie(IE_BOARD, ie(IE_NAME, name.encode("ascii")) + ie(IE_DATA, data))
        open(out, "wb").write(buf)
        return 0
    print(__doc__ or "usage: add IN OUT NAME DATA | list FILE", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
