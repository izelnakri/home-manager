# sos-fp6-carrier: the modem's carrier profile (MCFG) for the SIM in it, and its radio settings.
#
# The modem ships ~160 operator profiles (modem_a: image/modem_pr/mcfg/configs/mcfg_sw) but holds
# none until one is loaded: Android's radio stack loads and picks them; on Linux nothing did, so
# the modem ran without one (no VoLTE: IMS "InvalidOperation"). ModemManager picks profiles only
# for one Foxconn module, not for qcom-soc. This: the SIM's operator code (MCC MNC: no personal
# data) -> fp6-carriers.conf -> the profile; not listed -> common/ROW/Commercial. Loaded if the
# modem lacks it (qmicli's config ID is the file's SHA-1), activated if not active, then the modem
# restarted (the SIM stays powered: no PIN again). A profile is written into the modem's own
# storage (modemst, backed up), once per operator.
#
# Radio: every network type allowed (2G-5G), the order left to the operator's profile (Vodafone
# TR's insists on 4G first: its 5G is NSA, on top of LTE: LTE+NR measured fastest, 129 Mbit/s),
# every band the hardware has (the default left UMTS band 6 out). Idempotent.
# (Was: "5G preferred": the modem reloaded "4G" each time and ModemManager reported a failure.)
#
#   sos-fp6-carrier [--dry]     (--dry: say what it would do, change nothing)
import hashlib, os, re, subprocess, sys, time

QMICLI = os.environ.get('SOS_QMICLI', 'qmicli')
MMCLI = os.environ.get('SOS_MMCLI', 'mmcli')
CONF = os.environ.get('SOS_CARRIERS', os.path.join(os.path.dirname(__file__), 'fp6-carriers.conf'))
BASE = os.environ.get('SOS_MCFG', '/run/sos-modem-a/image/modem_pr/mcfg/configs/mcfg_sw/generic')
FALLBACK = 'common/ROW/Commercial'
MODES = '2g|3g|4g|5g'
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


def mapping(path):
    table = {}
    for line in open(path):
        line = line.split('#', 1)[0].strip()
        if '=' in line:
            k, v = (x.strip() for x in line.split('=', 1))
            if re.fullmatch(r'\d{5,6}', k):
                table[k] = v
    return table


def pick(table, code):
    """The profile for operator CODE (MCC MNC, 5 or 6 digits): itself, its 5-digit form, else ROW."""
    return table.get(code) or table.get(code[:5]) or FALLBACK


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
    for r in sorted(os.listdir('/sys/class/remoteproc')):
        d = '/sys/class/remoteproc/' + r
        if open(d + '/name').read().strip() == 'modem':  # (only the modem: never the ADSP)
            open(d + '/state', 'w').write('stop')
            time.sleep(2)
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


def ensure_profile(code):
    table = mapping(CONF)
    rel = pick(table, code)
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
    restart_modem()
    log('registered again: %s' % (wait_registered(180) or 'not within 3 minutes'))
    return True


def ensure_radio():
    k = mm_keys('-m', 'any')
    modes = (k.get('modem.generic.current-modes') or [''])[0]
    allowed = set(re.sub(r'^allowed: *', '', modes.split(';')[0]).replace(' ', '').split(','))
    if allowed != set(MODES.split('|')):
        log('network types: %s -> allowed: %s (order: the operator\'s)' % (modes or '?', MODES))
        if not DRY:
            run(MMCLI, '-m', 'any', '--set-allowed-modes=' + MODES)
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
    code = sim_operator(int(os.environ.get('SOS_WAIT', '1800')))
    if not code:
        log('no SIM operator code (no SIM, or its PIN not entered): nothing changed')
        return 0
    ok = ensure_profile(code)
    ensure_radio()
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
