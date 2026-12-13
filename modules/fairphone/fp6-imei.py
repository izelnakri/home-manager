# sos-fp6-imei: the phone's own IMEIs, from its traceability partition, into its modem: what
# Android's tctd (Fairphone's vendor daemon) does at every boot. Without it the modem has no IMEI on
# Linux (`qmicli --dms-get-ids`: none) and networks reject the phone ("illegal ME", 2026-12-13).
#
# tctd (vendor/bin/tctd, FP6.QREL.16.115) reads both IMEIs from the traceability partition and
# writes each as NV item 550 (NV_UE_IMEI_I) through Fairphone's own QMI service 0x2ff, message
# 0x30. Its request, from the service's IDL tables in tctd: TLV 1 the NV item (u16), TLV 2 the
# data's length (u32), TLV 3 the data (a fixed 512-byte array: the request is at most 527 bytes).
# The data: the IMEI in 3GPP TS 24.008's BCD (0x08, then 0xA and the first digit, then the other
# 14 digits two per byte, low nibble first), then the SIM slot (0, 1). The reply: TLV 1 the
# length, TLV 2 the status (0: written), TLV 3 the data.
#
# Where: tctd reads 15 bytes at 0x24 for SIM slot 1 and 15 at 0x263 for slot 2 (lseek64/read
# before the two sends); so does this, each checked (15 digits, the Luhn checksum) before use.
# Only this phone's own numbers, read from its own factory partition (read-only): nothing to pass
# in, and nothing printed but their count. `--check FILE`: parse FILE only (the tests).
# (Was: every checksum-valid 15-digit run in the partition, in order of appearance: the same two
# here, but the slots only by luck.)
import socket, struct, sys, time

AF_QIPCRTR = 42
QRTR_PORT_CTRL = 0xFFFFFFFE
QRTR_TYPE_NEW_SERVER, QRTR_TYPE_NEW_LOOKUP = 4, 10
SERVICE, MSG_NV_WRITE, NV_UE_IMEI = 0x2FF, 0x30, 550
TRACEABILITY = '/dev/disk/by-partlabel/traceability'
OFFSETS = (0x24, 0x263)  # SIM slot 1, slot 2 (tctd's)


def luhn(s):
    total = 0
    for i, c in enumerate(reversed(s)):
        d = int(c)
        if i % 2:
            d = d * 2 - 9 if d > 4 else d * 2
        total += d
    return total % 10 == 0


def imeis(data):
    """The IMEIs at tctd's offsets in DATA (slot 1, then slot 2), up to the first not valid."""
    found = []
    for o in OFFSETS:
        f = data[o:o + 15]
        ok = len(f) == 15 and f.isdigit() and luhn(f.decode())
        ok = ok and not data[o + 15:o + 16].isdigit() and not (o and data[o - 1:o].isdigit())
        if not ok:
            break
        found.append(f.decode())
    return found


def nv550(imei):
    d = [int(c) for c in imei]
    return bytes([0x08, (d[0] << 4) | 0xA] + [(d[i + 1] << 4) | d[i] for i in range(1, 15, 2)])


def tlv(t, v):
    return struct.pack('<BH', t, len(v)) + v


def tlvs(pkt):
    out, i = {}, 7
    while i + 3 <= len(pkt):
        t, n = struct.unpack_from('<BH', pkt, i)
        out[t] = pkt[i + 3:i + 3 + n]
        i += 3 + n
    return out


def find_service(sock, service, wait):
    """The modem's (node, port) for SERVICE, waiting up to WAIT seconds for it to appear."""
    sock.sendto(struct.pack('<5I', QRTR_TYPE_NEW_LOOKUP, service, 0, 0, 0),
                (sock.getsockname()[0], QRTR_PORT_CTRL))
    end = time.monotonic() + wait
    while time.monotonic() < end:
        sock.settimeout(max(0.1, end - time.monotonic()))
        try:
            pkt, _ = sock.recvfrom(64)
        except socket.timeout:
            break
        cmd, srv, _inst, node, port = struct.unpack_from('<5I', pkt)
        if cmd == QRTR_TYPE_NEW_SERVER and srv == service:
            return node, port
        # (srv 0: the end of the servers there now; later ones still come)
    raise SystemExit('sos-fp6-imei: QMI service 0x%x not on the modem after %d s' % (service, wait))


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        ids = imeis(open(sys.argv[2], 'rb').read())
        print('sos-fp6-imei: %d IMEI(s) found' % len(ids))
        return 0
    ids = imeis(open(TRACEABILITY, 'rb').read())
    if not 1 <= len(ids) <= 2:
        raise SystemExit('sos-fp6-imei: %d IMEIs in traceability, expected 1 or 2: nothing written' % len(ids))
    sock = socket.socket(AF_QIPCRTR, socket.SOCK_DGRAM)
    node, port = find_service(sock, SERVICE, 90)
    failed = 0
    for slot, imei in enumerate(ids):
        data = nv550(imei) + bytes([slot])
        body = (tlv(0x01, struct.pack('<H', NV_UE_IMEI)) + tlv(0x02, struct.pack('<I', len(data)))
                + tlv(0x03, data.ljust(512, b'\0')))
        txn = 1 + slot
        sock.settimeout(10)
        sock.sendto(struct.pack('<BHHH', 0, txn, MSG_NV_WRITE, len(body)) + body, (node, port))
        while True:
            pkt, _ = sock.recvfrom(4096)
            _typ, rtxn, mid, _n = struct.unpack_from('<BHHH', pkt)
            if rtxn == txn and mid == MSG_NV_WRITE:
                break
        status = tlvs(pkt).get(0x02)
        ok = status == b'\0'
        print('sos-fp6-imei: SIM slot %d: %s' % (slot + 1, 'written' if ok else 'not written (status %s)' % (status.hex() if status else 'none')))
        failed |= not ok
    return failed


sys.exit(main())
