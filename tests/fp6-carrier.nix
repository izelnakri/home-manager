# sos-fp6-carrier (modules/fairphone/fp6-carrier.py) without a phone, in seconds:
#  - the trailer reader, on the Vodafone TR profile's real MCFG_TRL bytes (the firmware's own list
#    of the networks a profile is for): its name and its network, 286 02;
#  - the choice, on a tree of profiles built here the same way: the one listing the SIM's network;
#    of several, the full one (VoLTE/Commercial) over Non_VoLTE/IMSless/VoWiFi/Cricket, never a
#    Lab/Test/M2M one; fp6-carriers.conf's exceptions win; no profile -> ROW; 3-digit MNCs;
#  - the phone's own pins (--set/--unset): they win over both, --unset drops only that network's;
#  - the modem's own IMS toggle: the FP6's readback parsed, one set request only when it differs;
#  - fp6-carriers.conf: every line an MCC MNC and a path, no network twice;
#  - the radio's network types: 2G-5G with the modem's voice, 4G-5G with imsd's (no SRVCC/CSFB).
# The modem's side (loading, activating, VoLTE) needs the phone: `sos-fp6-carrier --list` and
# `systemctl status sos-fp6-carrier` there, and MANUAL-TESTS.md.
#
#   make pi4-test T=fp6-carrier
{ pkgs }:
pkgs.runCommand "fp6-carrier-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  python3 -I - ${../modules/fairphone/fp6-carrier.py} ${../modules/fairphone/fp6-carriers.conf} <<'EOF'
  import os, re, struct, sys, tempfile
  g = {'__name__': 'test', '__file__': sys.argv[1]}
  exec(open(sys.argv[1]).read(), g)
  conf = sys.argv[2]

  # The Turkey-VoLTE profile's trailer, as the phone's firmware has it (modem 16.115).
  real = bytes.fromhex(
      '4d4346475f54524c' '0002000001' '0104000004090a' '02040006010200' '030c00'
      + b'Turkey-VoLTE'.hex()
      + '0406000001bab70d00' '0504000004090a' '06060000011e010200' '07040004000000')
  d = tempfile.mkdtemp()
  open(d + '/real.mbn', 'wb').write(b'\0' * 4096 + real)
  t = g['trailer'](d + '/real.mbn')
  assert t[3] == b'Turkey-VoLTE', t
  assert g['networks'](t) == [(286, 2)], g['networks'](t)
  assert int.from_bytes(t[4][2:6], 'little') == 899002  # (Vodafone TR's SIM issuer prefix)

  # A firmware tree: profiles with trailers listing their networks.
  def tlv(ty, v):
      return bytes([ty]) + struct.pack('<H', len(v)) + v
  def mbn(nets):
      lst = bytes([0, len(nets)]) + bytes().join(struct.pack('<HH', m, n) for m, n in nets)
      return b'\0' * 64 + b'MCFG_TRL' + bytes(5) + tlv(1, b'\0\4\11\12') + tlv(3, b'x') + tlv(6, lst) + tlv(7, b'\4\0\0\0')
  base = d + '/generic'
  tree = {
      'EU/Vodafone/VoLTE/Turkey': [(286, 2)],
      'NA/ATT/VoLTE': [(310, 150), (310, 410)],
      'NA/ATT/Non_VoLTE': [(310, 150), (310, 410)],
      'NA/ATT/Cricket': [(310, 150)],
      'NA/Verizon/IMSless': [(311, 480)],
      'NA/Verizon/hVoLTE': [(311, 480)],
      'NA/CBRS/Commercial/US': [(311, 480)],
      'China/CMCC/Lab/Conf_VoLTE': [(460, 4), (460, 99)],
      'China/CMCC/Commercial/Volte_OpenMkt': [(460, 4)],
      'EU/Vodafone/M2M/Commercial/Global': [(222, 10)],
      'EU/DT/Commercial/NL': [(204, 16)],
      'EU/Tele2/Commercial/NL': [(204, 16)],
      'common/ROW/Commercial': [],
  }
  for rel, nets in tree.items():
      os.makedirs(base + '/' + rel)
      open(base + '/' + rel + '/mcfg_sw.mbn', 'wb').write(mbn(nets))
  # The radio's network types: every one with the modem's own voice; with imsd's, no 2G/3G (a
  # call there has no audio on the phone: SRVCC, CSFB); SOS_MODES over both.
  def modes(env):
      saved = dict(os.environ); os.environ.update(env)
      try:
          h = {'__name__': 'test', '__file__': sys.argv[1]}; exec(open(sys.argv[1]).read(), h); return h['MODES']
      finally:
          os.environ.clear(); os.environ.update(saved)
  assert modes({'SOS_VOICE': 'modem'}) == '2g|3g|4g|5g'
  assert modes({'SOS_VOICE': 'imsd'}) == '4g|5g', modes({'SOS_VOICE': 'imsd'})
  assert modes({'SOS_VOICE': 'imsd', 'SOS_MODES': '3g|4g'}) == '3g|4g'
  print('ok: network types: 2G-5G with the modem\'s voice, 4G-5G with imsd, SOS_MODES over both')
  g2 = {'__name__': 'test', '__file__': sys.argv[1]}; exec(open(sys.argv[1]).read(), g2)
  g2['MODES'] = '4g|5g'
  assert g2['mode_args']() == ['--set-allowed-modes=4g|5g', '--set-preferred-mode=4g'], g2['mode_args']()
  g2['MODES'] = '4g'
  assert g2['mode_args']() == ['--set-allowed-modes=4g']
  print('ok: 4G preferred when it is among several (the modem has no 4G+5G without a preferred one)')

  cat = g['catalogue'](base)
  assert sorted(cat[(310, 150)]) == ['NA/ATT/Cricket', 'NA/ATT/Non_VoLTE', 'NA/ATT/VoLTE'], cat[(310, 150)]
  pick, over = g['pick'], g['mapping'](conf)
  assert pick(cat, {}, '28602') == 'EU/Vodafone/VoLTE/Turkey'             # this SIM
  assert pick(cat, {}, '28620') == 'common/ROW/Commercial'                # (286 20, not 286 02)
  assert pick(cat, {}, '310150') == 'NA/ATT/VoLTE'                        # over Non_VoLTE, Cricket
  assert pick(cat, {}, '310410') == 'NA/ATT/VoLTE'                        # (3-digit MNC)
  assert pick(cat, {}, '46004') == 'China/CMCC/Commercial/Volte_OpenMkt'  # never a Lab one
  assert pick(cat, {}, '46099') == 'common/ROW/Commercial'                # only a Lab one lists it
  assert pick(cat, {}, '22210') == 'common/ROW/Commercial'                # only an M2M one
  assert pick(cat, {}, '28601') == 'common/ROW/Commercial'                # Turkcell: none
  assert pick(cat, over, '311480') == 'NA/Verizon/hVoLTE'                 # the exceptions win
  assert pick(cat, over, '20416') == 'EU/DT/Commercial/NL'

  # The phone's own pins (sos-fp6-carrier --set/--unset): they win, --unset drops only that network's.
  g['OVERRIDES'] = d + '/state/overrides.conf'
  g['CONF'] = conf
  g['set_override']('28602', 'common/ROW/Commercial')
  g['set_override']('310410', 'NA/ATT/Non_VoLTE')
  assert pick(cat, g['overrides'](), '28602') == 'common/ROW/Commercial'
  assert pick(cat, g['overrides'](), '310410') == 'NA/ATT/Non_VoLTE'
  assert pick(cat, g['overrides'](), '311480') == 'NA/Verizon/hVoLTE'   # (the built-in ones stay)
  g['set_override']('28602', 'EU/Vodafone/VoLTE/Turkey')                # (a new pin replaces it)
  assert open(g['OVERRIDES']).read().count('28602') == 1
  g['set_override']('28602', None)
  assert pick(cat, g['overrides'](), '28602') == 'EU/Vodafone/VoLTE/Turkey'
  assert pick(cat, g['overrides'](), '310410') == 'NA/ATT/Non_VoLTE'

  # The modem's own IMS services (imsd mode: off; modem mode: on again). Its readback as qmicli
  # prints it on the FP6 (2026-12-13); a set only for what differs, the four services in one request.
  sent, state = [], {'voice': 'yes', 'sms': 'yes', 'ussd': 'yes', 'ut': 'yes'}
  def fake_qmi(*args, timeout=90):
    sent.append(args)
    if '--ims-bind=0' in args:
      return 0, "[qrtr://0] IMS Settings bind successful\n[qrtr://0] Client ID not released:\n\tService: 'ims'\n\t    CID: '3'\n"
    if '--ims-get-ims-services-enabled-setting' in args:
      return 0, ("[qrtr://0] IMS services:\n\t          Voice service enabled: %(voice)s\n"
                 "\tVideo Telephony service enabled: no\n\t     Voice WiFi service enabled: no\n"
                 "\t       IMS registration enabled: yes\n\t      UE to TAS service enabled: %(ut)s\n"
                 "\t            SMS service enabled: %(sms)s\n\t           USSD service enabled: %(ussd)s\n") % state
    for a in args:
      if a.startswith('--ims-set-ims-services-enabled-setting='):
        state.update(kv.split('=') for kv in a.split('=', 1)[1].split(','))
        return 0, '[qrtr://0] IMS services enabled setting updated\n'
    return 1, 'unexpected'
  g['qmi'], g['log'] = fake_qmi, lambda m: None
  assert g['ensure_modem_ims'](False) and set(state.values()) == {'no'}, state
  sets = [a for c in sent for a in c if a.startswith('--ims-set')]
  assert sets == ['--ims-set-ims-services-enabled-setting=voice=no,sms=no,ussd=no,ut=no'], sets
  assert all('--client-cid=3' in c for c in sent if '--ims-bind=0' not in c)
  del sent[:]
  assert g['ensure_modem_ims'](False) and not [c for c in sent if any(a.startswith('--ims-set') for a in c)]
  assert g['ensure_modem_ims'](True) and set(state.values()) == {'yes'}, state

  # fp6-carriers.conf
  seen = {}
  for n, line in enumerate(open(conf), 1):
      line = line.split('#', 1)[0].strip()
      if not line:
          continue
      k, sep, v = (x.strip() for x in line.partition('='))
      assert sep and re.fullmatch(r'\d{5,6}', k), 'line %d: %r' % (n, line)
      assert re.fullmatch(r'[A-Za-z0-9_]+(/[A-Za-z0-9_]+)+', v), 'line %d: path %r' % (n, v)
      assert g['plmn'](k) not in seen, 'line %d: %s also on line %d' % (n, k, seen[g['plmn'](k)])
      seen[g['plmn'](k)] = n
  assert len(over) == len(seen) >= 1
  print('fp6-carrier: trailer ok (286 02), choice ok, %d exceptions' % len(over))
  EOF
  touch $out
''
