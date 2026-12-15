# sos-fp6-imei (modules/fairphone/fp6-imei.py) without a phone, in seconds: which numbers it takes
# from a traceability partition (at tctd's offsets, checksum-valid, 15 digits alone) and how it
# encodes them for the modem (NV item 550). Only published example numbers here (3GPP TS 23.003's
# and Wikipedia's), never a real phone's. The modem's side (QMI service 0x2ff over QRTR) needs the
# phone: sos-fp6-check's mobile network part, and `systemctl status sos-fp6-imei` there.
#
#   make pi4-test T=fp6-imei
{ pkgs }:
pkgs.runCommand "fp6-imei-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  s=${../modules/fairphone/fp6-imei.py}
  # Stand-in partitions: the two numbers at tctd's offsets (0x24 slot 1, 0x263 slot 2), decoys
  # elsewhere; a bad checksum in slot 2; nothing.
  python3 -I - <<'EOF'
  def img(a, b):
      d = bytearray(b'\0' * 4096)
      d[0x24:0x24 + 15] = a; d[0x263:0x263 + 15] = b
      d[0x100:0x100 + 15] = b'356938035643809'  # (valid, but not where tctd reads)
      return bytes(d)
  open('trace.img', 'wb').write(img(b'490154203237518', b'356938035643809'))
  open('bad2.img', 'wb').write(img(b'490154203237518', b'356938035643808'))
  open('none.img', 'wb').write(b'\0' * 4096 + b'12345')
  EOF
  r=$(python3 -I $s --check trace.img); echo "$r"
  [ "$r" = "sos-fp6-imei: 2 IMEI(s) found" ]
  r=$(python3 -I $s --check bad2.img); echo "$r"
  [ "$r" = "sos-fp6-imei: 1 IMEI(s) found" ]
  r=$(python3 -I $s --check none.img); echo "$r"
  [ "$r" = "sos-fp6-imei: 0 IMEI(s) found" ]
  # The encoding: TS 23.003's example IMEI as NV item 550 holds it (0x08, 0xA + first digit, BCD).
  python3 -I - "$s" <<'EOF'
  import sys
  src = open(sys.argv[1]).read().replace('\nsys.exit(main())\n', '\n')
  g = {}; exec(src, g)
  d = bytearray(4096); d[0x24:0x24 + 15] = b'490154203237518'
  assert g['imeis'](bytes(d)) == ['490154203237518']
  d[0x24 + 15] = ord('7')  # (16 digits: not an IMEI)
  assert g['imeis'](bytes(d)) == []
  got = g['nv550']('490154203237518').hex()
  assert got == '084a09512430325781', got
  assert g['luhn']('356938035643809') and not g['luhn']('356938035643808')
  print('encoding: ok')
  EOF
  # Without a modem (no QRTR in the build sandbox) it fails loudly, never "written".
  if r=$(python3 -I $s 2>&1); then echo "ran without a phone: $r"; exit 1; fi
  ! echo "$r" | grep -q written
  touch $out
''
