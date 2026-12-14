# sos-fp6-carrier: the modem's carrier profile (MCFG) for the SIM in it, and its radio settings.
#
# The modem ships ~155 operator profiles (modem_a: image/modem_pr/mcfg/configs/mcfg_sw) but holds
# none until one is loaded: Android's radio stack loads and picks them; on Linux nothing did, so
# the modem ran without one. ModemManager picks profiles only for one Foxconn module, not for
# qcom-soc. This picks the way Android does, from the profiles themselves: each one ends in
# Qualcomm's metadata (MCFG_TRL), with the networks (MCC MNC) it is for, kept by Qualcomm and
# Fairphone with the firmware (152 of the 155 list theirs: 284 networks). The SIM's operator code
# (MCC MNC: no personal data) -> the profile listing it; several -> the full one (VoLTE,
# Commercial) over its variants (Non_VoLTE, IMSless, VoWiFi, ...), never Lab/Test ones;
# fp6-carriers.conf only for what that rule can't decide; none -> common/ROW/Commercial.
# (Was: fp6-carriers.conf, our own table of 74 operators: it agreed with the profiles' lists on
# all 71 they share.)
# Loaded if the modem lacks it (qmicli's config ID is the file's SHA-1), activated if not active,
# then the modem restarted (the SIM stays powered: no PIN again). A profile is written into the
# modem's own storage (modemst, backed up), once per operator.
#
# Radio: every network type allowed (2G-5G; with imsd 4G-5G: MODES), the order left to the operator's profile (Vodafone
# TR's insists on 4G first: its 5G is NSA, on top of LTE: LTE+NR measured fastest, 129 Mbit/s),
# every band the hardware has (the default left UMTS band 6 out). Idempotent.
# (Was: "5G preferred": the modem reloaded "4G" each time and ModemManager reported a failure.)
#
# With imsd carrying calls (sos.fp6.voice = "imsd", SOS_VOICE): no profile, and the modem's own
# IMS services off (voice, SMS, USSD, UT; the IMS setting persists in its NV). Its VoLTE client
# would hold the ims PDN imsd needs ("interface-in-use-config-match"); a profile turns it on and
# deactivating or deleting the profile leaves it on (2026-12-13). With voice = "modem" they're on
# again (the revert path). The radio settings apply in both.
#
#   sos-fp6-carrier [--dry]         (--dry: say what it would do, change nothing)
#   sos-fp6-carrier --list          (every network the firmware has a profile for, and the pick)
#   sos-fp6-carrier --profiles      (every profile the firmware has)
#   sos-fp6-carrier --set PROFILE   (this SIM's network gets PROFILE, kept in OVERRIDES; then applied)
#   sos-fp6-carrier --unset         (back to the firmware's choice for this SIM's network)
import hashlib, os, re, subprocess, sys, time

QMICLI = os.environ.get('SOS_QMICLI', 'qmicli')
MMCLI = os.environ.get('SOS_MMCLI', 'mmcli')
CONF = os.environ.get('SOS_CARRIERS', os.path.join(os.path.dirname(__file__), 'fp6-carriers.conf'))
BASE = os.environ.get('SOS_MCFG', '/run/sos-modem-a/image/modem_pr/mcfg/configs/mcfg_sw/generic')
FALLBACK = 'common/ROW/Commercial'
VOICE = os.environ.get('SOS_VOICE', 'modem')
# With imsd carrying calls: 4G and 5G only. On 2G/3G a call is the modem's own (circuit-switched),
# which has no audio path on this phone: the network moved a live VoLTE call there (SRVCC: the far
# end stayed connected after the hang-up, 2026-12-14) and rang calls there unseen while imsd
# re-registered (CSFB, 05:17). Kept off, a call stays on VoLTE or doesn't reach the phone at all
# (the network's voicemail / "unreachable"), never a silent one. SOS_MODES overrides.
MODES = os.environ.get('SOS_MODES') or ('4g|5g' if VOICE == 'imsd' else '2g|3g|4g|5g')
# Was: MODES = '2g|3g|4g|5g' (every type, either voice).
OVERRIDES = os.environ.get('SOS_OVERRIDES', '/var/lib/sos-fp6-carrier/overrides.conf')
DRY = '--dry' in sys.argv


def log(*a):
    print('sos-fp6-carrier:', *a, flush=True)


def run(*cmd, timeout=90):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    return r.returncode, r.stdout + r.stderr


def qmi(*args, timeout=90):
    return run(QMICLI, '-p', '-d', 'qrtr://0', *args, timeout=timeout)


def mm_keys(*args):
    rc, out = run(MMCLI, *args, '-K', timeout=30)
    keys = {}
    for line in out.splitlines() if rc == 0 else []:
        k, _, v = line.partition(':')
        keys.setdefault(re.sub(r'\[\d+\]$', '', k.strip()), []).append(v.strip())
    return keys


def plmn(code):
    """'28602' -> (286, 2), '310410' -> (310, 410): compared as numbers, as the profiles keep them."""
    return int(code[:3]), int(code[3:])


def mapping(path):
    """fp6-carriers.conf: {(MCC, MNC): profile} (the choices the rule below can't make)."""
    table = {}
    for line in open(path):
        line = line.split('#', 1)[0].strip()
        if '=' in line:
            k, v = (x.strip() for x in line.split('=', 1))
            if re.fullmatch(r'\d{5,6}', k):
                table[plmn(k)] = v
    return table


def trailer(path):
    """A profile's MCFG_TRL, Qualcomm's metadata at its end: {type: bytes}; 3: its name,
    4: the SIM issuers (ICCID prefixes) it is for, 6: the networks it is for."""
    d = open(path, 'rb').read()
    i, t = d.rfind(b'MCFG_TRL'), {}
    if i < 0:
        return t
    p = i + 13  # (the magic, then a 5-byte header; then type u8, length u16 LE, value)
    while p + 3 <= len(d):
        ty, ln = d[p], int.from_bytes(d[p + 1:p + 3], 'little')
        if p + 3 + ln > len(d):
            break
        t.setdefault(ty, d[p + 3:p + 3 + ln])
        p += 3 + ln
    return t


def networks(t):
    """The networks a trailer lists: [(MCC, MNC)] (a reserved byte, a count, then u16 MCC, u16 MNC)."""
    v = t.get(6, b'')
    n = v[1] if len(v) >= 2 else 0
    return [(int.from_bytes(v[2 + 4 * k:4 + 4 * k], 'little'), int.from_bytes(v[4 + 4 * k:6 + 4 * k], 'little'))
            for k in range(n) if 6 + 4 * k <= len(v)]


def catalogue(base):
    """{(MCC, MNC): [profile, ...]} from every profile's own list."""
    cat = {}
    for root, _, files in os.walk(base):
        if 'mcfg_sw.mbn' in files:
            rel = os.path.relpath(root, base)
            for n in networks(trailer(os.path.join(root, 'mcfg_sw.mbn'))):
                cat.setdefault(n, []).append(rel)
    return cat


NEVER = re.compile(r'(^|/)(Lab|Test|CustomLab|M2M)(/|$)')           # bench and machine profiles
VARIANT = re.compile(r'Non_VoLTE|IMSless|CDMAless|VoWiFi|Cricket|FirstNet', re.I)
FULL = re.compile(r'VoLTE', re.I)


def rank(rel):
    variant = bool(VARIANT.search(rel))
    return (variant, variant or not FULL.search(rel), len(rel), rel)


def pick(cat, overrides, code):
    """The profile for operator CODE (MCC MNC): the override, else the best that lists it, else ROW."""
    if plmn(code) in overrides:
        return overrides[plmn(code)]
    found = [r for r in cat.get(plmn(code), []) if not NEVER.search(r)]
    return min(found, key=rank) if found else FALLBACK


def configs():
    """The modem's loaded software profiles: [(id, description, active)]."""
    rc, out = qmi('--pdc-list-configs=software', timeout=30)
    found, desc, active = [], None, False
    for line in out.splitlines():
        line = line.strip()
        if line.startswith('Description:'):
            desc = line.split(':', 1)[1].strip()
        elif line.startswith('Status:'):
            active = line.split(':', 1)[1].strip() == 'Active'
        elif line.startswith('ID:'):
            found.append((line.split(':', 1)[1].strip().replace(':', '').upper(), desc, active))
    return found


def sim_operator(wait):
    """The SIM's operator code, once ModemManager can read it (after the PIN), or None."""
    end = time.monotonic() + wait
    while time.monotonic() < end:
        code = (mm_keys('-i', 'any').get('sim.properties.operator-code') or ['--'])[0]
        if re.fullmatch(r'\d{5,6}', code):
            return code
        time.sleep(5)
    return None


def restart_modem():
    """Stop the modem until it is offline, then start it. Its power is reference-counted (every
    start adds one: rmtfs's, ours), so one stop may only drop a reference: stop until offline.
    False if it stays up (then a new profile applies at the next boot)."""
    for r in sorted(os.listdir('/sys/class/remoteproc')):
        d = '/sys/class/remoteproc/' + r
        if open(d + '/name').read().strip() != 'modem':  # (only the modem: never the ADSP)
            continue
        for _ in range(8):
            if open(d + '/state').read().strip() == 'offline':
                break
            try:
                open(d + '/state', 'w').write('stop')
            except OSError:
                pass
            time.sleep(1)
        if open(d + '/state').read().strip() != 'offline':
            return False
        open(d + '/state', 'w').write('start')
        return True
    return False


def wait_registered(wait):
    end = time.monotonic() + wait
    while time.monotonic() < end:
        st = (mm_keys('-m', 'any').get('modem.3gpp.registration-state') or ['--'])[0]
        if st in ('home', 'roaming'):
            return st
        time.sleep(4)
    return None


def overrides():
    """The built-in exceptions, then the phone's own pins (sos-fp6-carrier --set): those win."""
    table = mapping(CONF)
    if os.path.exists(OVERRIDES):
        table.update(mapping(OVERRIDES))
    return table


def profiles():
    return sorted(os.path.relpath(r, BASE) for r, _, f in os.walk(BASE) if 'mcfg_sw.mbn' in f)


def set_override(code, rel):
    """Pin REL for CODE's network in OVERRIDES (None: unpin)."""
    keep = []
    if os.path.exists(OVERRIDES):
        for line in open(OVERRIDES):
            k = line.split('#', 1)[0].split('=', 1)[0].strip()
            if '=' in line and re.fullmatch(r'\d{5,6}', k) and plmn(k) != plmn(code):
                keep.append(line)
    if rel:
        keep.append('%s = %s\n' % (code, rel))
    os.makedirs(os.path.dirname(OVERRIDES), exist_ok=True)
    with open(OVERRIDES + '.new', 'w') as f:
        f.write("# sos-fp6-carrier --set: this phone's own picks (MCC MNC = profile); --unset removes one.\n")
        f.writelines(keep)
    os.replace(OVERRIDES + '.new', OVERRIDES)


IMS_SERVICES = ('voice', 'sms', 'ussd', 'ut')
IMS_LABELS = {'voice': 'Voice service enabled', 'sms': 'SMS service enabled',
              'ussd': 'USSD service enabled', 'ut': 'UE to TAS service enabled'}


def ims_client():
    """A kept IMS settings client (CID) bound to the default subscription, or None."""
    rc, out = qmi('--ims-bind=0', '--client-no-release-cid', timeout=30)
    m = re.search(r"CID: *'?(\d+)", out)
    return m.group(1) if rc == 0 and m else None


def ensure_modem_ims(on):
    """The modem's own IMS services (IMS_SERVICES) on or off. True if they are as wanted."""
    cid = ims_client()
    if not cid:
        log("no answer from the modem's IMS settings service: its IMS left as it is")
        return False
    keep = ('--client-cid=' + cid, '--client-no-release-cid')
    rc, out = qmi(*keep, '--ims-get-ims-services-enabled-setting', timeout=30)
    want = 'yes' if on else 'no'
    now = {k: re.search(r'%s: (yes|no)' % IMS_LABELS[k], out) for k in IMS_SERVICES}
    wrong = [k for k in IMS_SERVICES if not now[k] or now[k].group(1) != want]
    if not wrong:
        log("the modem's own IMS (%s): %s" % (', '.join(IMS_SERVICES), 'on' if on else 'off'))
        return True
    if DRY:
        log("would turn the modem's own %s %s" % (', '.join(wrong), 'on' if on else 'off'))
        return True
    rc, out = qmi(*keep, '--ims-set-ims-services-enabled-setting=' +
                  ','.join('%s=%s' % (k, want) for k in IMS_SERVICES), timeout=30)
    log("the modem's own IMS (%s) turned %s: %s" % (
        ', '.join(IMS_SERVICES), 'on' if on else 'off', 'ok' if rc == 0 else out.strip()[-200:]))
    return rc == 0


def modem_volte():
    """The modem's own VoLTE client: 'registered', 'not-registered', ..., or None (no answer)."""
    rc, out = qmi('--imsa-bind=0', '--client-no-release-cid', timeout=30)
    m = re.search(r"CID: *'?(\d+)", out)
    if rc != 0 or not m:
        return None
    rc, out = qmi('--imsa-get-ims-registration-status', '--client-cid=' + m.group(1), timeout=30)
    m = re.search(r"Status: *'([^']+)'", out)
    return m.group(1) if rc == 0 and m else None


def ensure_profile(code):
    rel = pick(catalogue(BASE), overrides(), code)
    path = os.path.join(BASE, rel, 'mcfg_sw.mbn')
    if not os.path.exists(path):
        log('profile %s missing from the modem firmware: %s instead' % (rel, FALLBACK))
        rel, path = FALLBACK, os.path.join(BASE, FALLBACK, 'mcfg_sw.mbn')
    want = hashlib.sha1(open(path, 'rb').read()).hexdigest().upper()
    have = configs()
    log('SIM operator %s: profile %s' % (code, rel))
    if not any(i == want for i, _, _ in have):
        log('loading it into the modem')
        if not DRY:
            rc, out = qmi('--pdc-load-config=' + path, timeout=120)
            if rc != 0 or 'Finished loading' not in out:
                log('loading failed:', out.strip().splitlines()[-1:] or rc)
                return False
    if any(i == want and a for i, _, a in have):
        log('already active')
        return True
    log('activating it, then restarting the modem (the SIM stays unlocked)')
    if DRY:
        return True
    rc, out = qmi('--pdc-activate-config=software,' + want, timeout=60)
    if rc != 0:
        log('activation failed:', out.strip().splitlines()[-1:])
        return False
    time.sleep(3)
    if restart_modem():
        log('registered again: %s' % (wait_registered(180) or 'not within 3 minutes'))
    else:
        log('the modem stays up (held): the profile applies at the next boot')
    return True


def mode_args():
    """mmcli's arguments for MODES: with 4G among several, 4G preferred (the modem lists 4G+5G
    only with a preferred one; Vodafone TR's profile wants 4G first: its 5G is NSA, on LTE)."""
    a = ['--set-allowed-modes=' + MODES]
    if '4g' in MODES.split('|') and '|' in MODES:
        a.append('--set-preferred-mode=4g')
    return a


def ensure_radio():
    k = mm_keys('-m', 'any')
    modes = (k.get('modem.generic.current-modes') or [''])[0]
    allowed = set(re.sub(r'^allowed: *', '', modes.split(';')[0]).replace(' ', '').split(','))
    if allowed != set(MODES.split('|')):
        log('network types: %s -> allowed: %s (order: the operator\'s)' % (modes or '?', MODES))
        if not DRY:
            rc, out = run(MMCLI, '-m', 'any', *mode_args())
            log('network types set' if rc == 0 else 'network types not set: %s' % out.strip()[-200:])
            # (Was: the result unread: "4g|5g" alone is no combination the modem has (it needs a
            # preferred one), refused, and 2G/3G stayed on unseen, 2026-12-14.)
    else:
        log('network types: %s' % modes)
    sup = sorted(v for v in k.get('modem.generic.supported-bands.value', []) if v != '--')
    cur = sorted(v for v in k.get('modem.generic.current-bands.value', []) if v != '--')
    if sup and sup != cur:
        log('bands: %d of %d on -> all' % (len(cur), len(sup)))
        if not DRY:
            run(MMCLI, '-m', 'any', '--set-current-bands=any')
    else:
        log('bands: all %d on' % len(sup))


def main():
    if '--profiles' in sys.argv:
        print('\n'.join(profiles()))
        return 0
    if '--list' in sys.argv:
        cat, over = catalogue(BASE), overrides()
        for m, n in sorted(set(cat) | set(over)):
            print('MCC %03d MNC %-3d %s' % (m, n, pick(cat, over, '%03d%03d' % (m, n))))
        return 0
    code = sim_operator(int(os.environ.get('SOS_WAIT', '1800')))
    if not code:
        log('no SIM operator code (no SIM, or its PIN not entered): nothing changed')
        return 0
    if '--set' in sys.argv or '--unset' in sys.argv:
        rel = sys.argv[sys.argv.index('--set') + 1] if '--set' in sys.argv else None
        if rel and rel not in profiles():
            log('no profile %s in the firmware (sos-fp6-carrier --profiles)' % rel)
            return 2
        if not DRY:
            set_override(code, rel)
        log('%s: %s' % (code, ('pinned to ' + rel) if rel else "the firmware's choice again"))
    if VOICE == 'imsd':
        log('calls through imsd: no carrier profile (its VoLTE would hold the ims PDN imsd needs)')
        ok = ensure_modem_ims(False)
        time.sleep(0 if DRY else 5)
        if modem_volte() == 'registered':
            log("WARNING: the modem's own VoLTE is still registered: imsd can't bring the ims PDN up")
            ok = False
    else:
        ok = ensure_modem_ims(True) & ensure_profile(code)
    ensure_radio()
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
