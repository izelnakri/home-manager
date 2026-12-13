# sos-fp6-imei (modules/fairphone/fp6-imei.py) without a phone, in seconds: which numbers it takes
# from a traceability partition (checksum-valid, 15 digits standing alone, each once) and how it
# encodes them for the modem (NV item 550). Only published example numbers here (3GPP TS 23.003's
# and Wikipedia's), never a real phone's. The modem's side (QMI service 0x2ff over QRTR) needs the
# phone: sos-fp6-check's mobile network part, and `systemctl status sos-fp6-imei` there.
#
#   make pi4-test T=fp6-imei
{ pkgs }:
pkgs.runCommand "fp6-imei-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  s=${../modules/fairphone/fp6-imei.py}
  # A stand-in partition: two good numbers among decoys (a bad checksum, 16 digits, a repeat).
  python3 -I - <<'EOF'
  b = b'\0' * 64 + b'490154203237518' + b'\0' * 9 + b'490154203237519' + b'X1234567890123456'
  b += b'\xff' * 20 + b'356938035643809' + b'\0' + b'490154203237518' + b'\0' * 100
  open('trace.img', 'wb').write(b)
  open('none.img', 'wb').write(b'\0' * 4096 + b'12345')
  EOF
  r=$(python3 -I $s --check trace.img); echo "$r"
  [ "$r" = "sos-fp6-imei: 2 IMEI(s) found" ]
  r=$(python3 -I $s --check none.img); echo "$r"
  [ "$r" = "sos-fp6-imei: 0 IMEI(s) found" ]
  # The encoding: TS 23.003's example IMEI as NV item 550 holds it (0x08, 0xA + first digit, BCD).
  python3 -I - "$s" <<'EOF'
  import sys
  src = open(sys.argv[1]).read().replace('\nsys.exit(main())\n', '\n')
  g = {}; exec(src, g)
  assert g['imeis'](b'a490154203237518b') == ['490154203237518']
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
