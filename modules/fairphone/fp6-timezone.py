# sos-fp6-timezone (modules/fairphone/timezone.nix): the phone's time zone from the mobile
# network it is on, offline. The network's operator code starts with its country's MCC (214:
# Spain); mobile-broadband-provider-info names the country of each MCC, tzdata's zone.tab the
# country's zones, its main one first. Abroad with data roaming off, geoclue (GNOME's automatic
# time zone) has nothing to look the location up with; the network's code is there the moment
# the phone registers.
#
# The choice, for the network's country:
#   - the zone set now is one of the country's: kept (the user's own choice, or a border town);
#   - the country has 1-3 zones: its first (Europe/Madrid for Spain, not the Canaries);
#   - more (US, Russia, Brazil...): kept, and said in the log: choose in Settings.
# No network (or no operator code): kept.
#
#   fp6-timezone.py            every POLL seconds (default 60): mmcli, then timedatectl
#   fp6-timezone.py --once     one look (the test)
# Environment: MBPI (serviceproviders.xml), ZONETAB (zone.tab), POLL, MMCLI, TIMEDATECTL.
import os, subprocess, sys, time
import xml.etree.ElementTree as ET

MBPI = os.environ['MBPI']
ZONETAB = os.environ['ZONETAB']
POLL = float(os.environ.get('POLL', '60'))
MMCLI = os.environ.get('MMCLI', 'mmcli')
TIMEDATECTL = os.environ.get('TIMEDATECTL', 'timedatectl')
MAX_ZONES = 3

def log(msg):
    print(f'sos-fp6-timezone: {msg}', flush=True)

def mcc_countries(path):
    """MCC -> {country code: how many of its networks use that MCC}."""
    out = {}
    for country in ET.parse(path).getroot().iter('country'):
        cc = country.get('code', '').upper()
        for nid in country.iter('network-id'):
            mcc = nid.get('mcc')
            if mcc:
                out.setdefault(mcc, {}).setdefault(cc, 0)
                out[mcc][cc] += 1
    return out

def country_zones(path):
    out = {}
    with open(path) as f:
        for line in f:
            if line.startswith('#') or not line.strip():
                continue
            cols = line.rstrip('\n').split('\t')
            if len(cols) >= 3:
                out.setdefault(cols[0], []).append(cols[2])
    return out

def choose(mcc, current, mccs, zones):
    """(zone to set or None, why)."""
    cs = mccs.get(mcc)
    if not cs:
        return None, f'MCC {mcc}: no country known'
    cc = max(cs, key=lambda c: cs[c])          # an MCC shared (rare): the country most of its networks are in
    zs = zones.get(cc, [])
    if not zs:
        return None, f'{cc}: no time zone known'
    if current in zs:
        return None, f'{cc}: {current} is one of its zones'
    if len(zs) > MAX_ZONES:
        return None, f'{cc} has {len(zs)} time zones: choose yours in Settings, Date & Time'
    return zs[0], f'{cc} (MCC {mcc})'

def operator_code():
    try:
        out = subprocess.run([MMCLI, '-m', 'any', '-K'], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    for line in out.splitlines():
        k, _, v = line.partition(':')
        if k.strip() == 'modem.3gpp.operator-code':
            v = v.strip()
            return v if v.isdigit() and len(v) >= 5 else None
    return None

def current_zone():
    try:
        return subprocess.run([TIMEDATECTL, 'show', '-p', 'Timezone', '--value'],
                              capture_output=True, text=True, timeout=20).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ''

def look(mccs, zones, said):
    code = operator_code()
    if not code:
        return said
    zone, why = choose(code[:3], current_zone(), mccs, zones)
    if zone:
        r = subprocess.run([TIMEDATECTL, 'set-timezone', zone], capture_output=True, text=True)
        if r.returncode == 0:
            log(f'time zone {zone}: the network is in {why}')
        else:
            log(f'time zone {zone} not set: {r.stderr.strip()}')
        return None
    if why != said:                             # each reason once, not every minute
        log(f'time zone kept: {why}')
    return why

def main():
    mccs, zones = mcc_countries(MBPI), country_zones(ZONETAB)
    said = None
    if '--once' in sys.argv:
        look(mccs, zones, said)
        return
    while True:
        said = look(mccs, zones, said)
        time.sleep(POLL)

if __name__ == '__main__':
    main()
