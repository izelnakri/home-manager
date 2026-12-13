# sos-fp6-carrier (modules/fairphone/fp6-carrier.py) without a phone, in seconds: the operator
# table parses (every line an MCC MNC and a path, no code twice), and the choice: an operator in
# it gets its profile (5 or 6 digits), any other gets ROW. The modem's side (loading, activating,
# VoLTE) needs the phone: `systemctl status sos-fp6-carrier` there, and MANUAL-TESTS.md.
#
#   make pi4-test T=fp6-carrier
{ pkgs }:
pkgs.runCommand "fp6-carrier-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  python3 -I - ${../modules/fairphone/fp6-carrier.py} ${../modules/fairphone/fp6-carriers.conf} <<'EOF'
  import re, sys
  g = {'__name__': 'test', '__file__': sys.argv[1]}
  exec(open(sys.argv[1]).read(), g)
  conf = sys.argv[2]
  seen = {}
  for n, line in enumerate(open(conf), 1):
      line = line.split('#', 1)[0].strip()
      if not line:
          continue
      k, sep, v = (x.strip() for x in line.partition('='))
      assert sep and re.fullmatch(r'\d{5,6}', k), 'line %d: %r' % (n, line)
      assert re.fullmatch(r'[A-Za-z0-9_]+(/[A-Za-z0-9_]+)+', v), 'line %d: path %r' % (n, v)
      assert k not in seen, 'line %d: %s also on line %d' % (n, k, seen[k])
      seen[k] = n
  t = g['mapping'](conf)
  assert len(t) == len(seen) > 50, len(t)
  pick = g['pick']
  assert pick(t, '28602') == 'EU/Vodafone/VoLTE/Turkey'      # Vodafone TR (this SIM)
  assert pick(t, '21407') == 'EU/Telefonica/Commercial/Spain' # Movistar
  assert pick(t, '214070') == 'EU/Telefonica/Commercial/Spain' # (a 6-digit code: its 5 digits)
  assert pick(t, '310410') == 'NA/ATT/VoLTE'                  # (6 digits in the table)
  assert pick(t, '28601') == 'common/ROW/Commercial'          # Turkcell: no profile
  assert pick(t, '99999') == 'common/ROW/Commercial'
  print('fp6-carrier: %d operators, choice ok' % len(t))
  EOF
  touch $out
''
