# sos-data-usage: mobile data counted per billing cycle, a warning and a limit (as Android's).
#
# Counted on rmnet_ipa0, which carries every mobile bearer (the internet's qmapmux0.N and imsd's
# ims PDN alike, their names changing with each connect) as vnstat keeps it (per day, saved every
# 5 minutes). Wi-Fi, USB and Bluetooth never count.
#
#   sos-data-usage                    this cycle: used, the warning and the limit, days left
#   sos-data-usage --json             the same, for scripts (the bar)
#   sudo sos-data-usage --limit 20G   mobile data off at 20 GB this cycle (off: no limit)
#   sudo sos-data-usage --warn 15G    a notification at 15 GB (off: none)
#   sudo sos-data-usage --cycle-day 5 cycles start on the 5th (1-28; default 1)
#   sudo sos-data-usage --resume      mobile data on again this cycle, past the limit
#   sos-data-usage --check            (the timer, every 5 minutes: notify, stop, restart)
#
# At the limit the NetworkManager mobile connection goes down and stays down (autoconnect off)
# until the next cycle, a higher limit, --limit off or --resume. Only the internet connection:
# calls, SMS and imsd's ims PDN aren't NetworkManager's and go on.
import datetime
import json
import os
import re
import subprocess
import sys

IFACE = os.environ.get('SOS_DATA_IFACE', 'rmnet_ipa0')
STATE = os.environ.get('SOS_DATA_STATE', '/var/lib/sos-data-usage/state.json')
VNSTAT = os.environ.get('SOS_VNSTAT', 'vnstat')
NMCLI = os.environ.get('SOS_NMCLI', 'nmcli')
UNITS = {'': 1, 'B': 1, 'K': 10**3, 'M': 10**6, 'G': 10**9, 'T': 10**12}


def log(msg):
    print('sos-data-usage: ' + msg, flush=True)


def size(text):
    """'20G', '1.5 GB', '500M', '0', 'off' -> bytes (decimal, as carriers bill; '2 GiB' binary),
    None for off."""
    if text.strip().lower() in ('off', 'none', 'no'):
        return None
    m = re.fullmatch(r'\s*(\d+(?:\.\d+)?)\s*([KMGT]?)(I?)B?\s*', text.upper())
    if not m:
        raise ValueError('not a size: %r (e.g. 20G, 500M, off)' % text)
    unit = 1024 ** 'KMGT'.index(m.group(2)) * 1024 if m.group(3) and m.group(2) else UNITS[m.group(2)]
    return int(float(m.group(1)) * unit)


def human(n):
    for unit in ('TB', 'GB', 'MB', 'kB'):
        if n >= UNITS[unit[0].upper()]:
            return '%.2f %s' % (n / UNITS[unit[0].upper()], unit)
    return '%d B' % n


def cycle_start(today, day):
    """The first day of the cycle TODAY is in, cycles starting on DAY (1-28)."""
    if today.day >= day:
        return today.replace(day=day)
    first = today.replace(day=1) - datetime.timedelta(days=1)   # (last month)
    return first.replace(day=day)


def next_cycle(start):
    return (start.replace(day=28) + datetime.timedelta(days=4)).replace(day=start.day)


def used(vnstat_json, start):
    """Bytes (rx, tx) on the days from START, from `vnstat --json d`'s output."""
    rx = tx = 0
    for iface in json.loads(vnstat_json).get('interfaces', []):
        for d in iface.get('traffic', {}).get('day', []):
            if datetime.date(d['date']['year'], d['date']['month'], d['date']['day']) >= start:
                rx, tx = rx + d['rx'], tx + d['tx']
    return rx, tx


def load():
    try:
        with open(STATE) as f:
            st = json.load(f)
    except (OSError, ValueError):
        st = {}
    st.setdefault('cycle_day', 1)
    st.setdefault('limit', None)
    st.setdefault('warn', None)
    st.setdefault('warned', None)    # (the cycle start of the last warning: one per cycle)
    st.setdefault('stopped', None)   # (the cycle start the limit stopped data in)
    st.setdefault('resumed', None)   # (the cycle start --resume was given in)
    return st


def save(st):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE + '.new', 'w') as f:
        json.dump(st, f, indent=1)
    os.replace(STATE + '.new', STATE)


def run(*cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout + p.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return 1, str(e)


def measure(st, today):
    start = cycle_start(today, st['cycle_day'])
    rc, out = run(VNSTAT, '-i', IFACE, '--json', 'd')
    rx, tx = used(out, start) if rc == 0 else (0, 0)
    return {'interface': IFACE, 'counted': rc == 0, 'cycle_start': start.isoformat(),
            'cycle_end': (next_cycle(start) - datetime.timedelta(days=1)).isoformat(),
            'days_left': (next_cycle(start) - today).days, 'rx': rx, 'tx': tx, 'used': rx + tx,
            'warn': st['warn'], 'limit': st['limit'],
            'stopped': st['stopped'] == start.isoformat()}


def mobile_connections():
    rc, out = run(NMCLI, '-t', '-f', 'NAME,TYPE', 'connection', 'show')
    return [line.rsplit(':', 1)[0].replace('\\:', ':') for line in out.splitlines()
            if rc == 0 and line.endswith(':gsm')]


def mobile_data(on):
    for c in mobile_connections():
        run(NMCLI, 'connection', 'modify', c, 'connection.autoconnect', 'yes' if on else 'no')
        run(NMCLI, 'connection', 'up' if on else 'down', c)


def notify(title, body):
    """A notification in the seat's graphical session (Phosh), as its user."""
    rc, out = run('loginctl', 'list-sessions', '--no-legend')
    for line in out.splitlines():
        f = line.split()
        if len(f) >= 4 and f[3] == 'seat0':
            uid = f[1]
            run('systemd-run', '--quiet', '--machine=%s@.host' % f[2], '--user', '--collect',
                'notify-send', '--app-name=Mobile data', '--icon=network-cellular-symbolic',
                title, body)
            return uid
    return None


def check(st, today):
    """What the timer does: a new cycle restarts data stopped by the limit; the warning once;
    the limit stops data, unless resumed this cycle."""
    m = measure(st, today)
    start = m['cycle_start']
    if not m['counted']:
        return m, 'not counted (vnstat has no %s yet)' % IFACE
    if st['stopped'] and (st['stopped'] != start or st['limit'] is None or m['used'] < st['limit']):
        st['stopped'] = None
        save(st)
        mobile_data(True)
        notify('Mobile data on again', 'A new cycle or a higher limit: %s used.' % human(m['used']))
        return m, 'data on again'
    if st['warn'] is not None and m['used'] >= st['warn'] and st['warned'] != start:
        st['warned'] = start
        save(st)
        notify('Mobile data: %s used' % human(m['used']),
               'Warning at %s; the cycle ends %s.' % (human(st['warn']), m['cycle_end']))
    if (st['limit'] is not None and m['used'] >= st['limit'] and st['stopped'] != start
            and st['resumed'] != start):
        st['stopped'] = start
        save(st)
        mobile_data(False)
        notify('Mobile data off: the %s limit' % human(st['limit']),
               'On again on %s, or: sudo sos-data-usage --resume' % next_cycle(
                   datetime.date.fromisoformat(start)).isoformat())
        return m, 'limit reached: data off'
    return m, 'ok'


def report(m):
    def of(n):
        return ' of %s (%d%%)' % (human(n), 100 * m['used'] // n) if n else ''
    print('Mobile data, %s to %s (%d days left):' % (m['cycle_start'], m['cycle_end'], m['days_left']))
    print('  used     %s%s  (down %s, up %s)' % (human(m['used']), of(m['limit']),
                                                 human(m['rx']), human(m['tx'])))
    print('  warning  %s' % (human(m['warn']) if m['warn'] else 'none'))
    print('  limit    %s%s' % (human(m['limit']) if m['limit'] else 'none',
                               '  (reached: data off; sudo sos-data-usage --resume)' if m['stopped'] else ''))
    if not m['counted']:
        print('  (%s is not counted yet: vnstat starts at its first traffic)' % m['interface'])


def main(argv):
    st, today = load(), datetime.date.today()
    changed = False
    for opt in ('--limit', '--warn', '--cycle-day'):
        if opt in argv:
            val = argv[argv.index(opt) + 1] if argv.index(opt) + 1 < len(argv) else ''
            try:
                if opt == '--cycle-day':
                    if not re.fullmatch(r'\d+', val) or not 1 <= int(val) <= 28:
                        raise ValueError('a day from 1 to 28')
                    st['cycle_day'] = int(val)
                else:
                    st[opt[2:]] = size(val)
            except ValueError as e:
                log('%s: %s' % (opt, e))
                return 2
            changed = True
    if '--resume' in argv:
        st['resumed'] = cycle_start(today, st['cycle_day']).isoformat()
        changed = True
    if changed:
        try:
            save(st)
        except OSError as e:
            log("can't save (%s): run it with sudo" % e.strerror)
            return 1
    if changed or '--check' in argv:
        m, what = check(st, today)
        if '--resume' in argv and st['stopped']:
            st['stopped'] = None
            save(st)
            mobile_data(True)
            what = 'data on again this cycle'
        if '--check' in argv:
            log('%s used this cycle; %s' % (human(m['used']), what))
            return 0
    m = measure(st, today)
    if '--json' in argv:
        print(json.dumps(m))
    else:
        report(m)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
