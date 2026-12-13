# sos-data-usage (modules/fairphone/data-usage.py) without a phone, in seconds. The script runs as
# on the phone, the command line included; only its peers are stand-ins: vnstat answers with its
# 2.14 JSON (the phone's own shape, 2026-12-13), nmcli and systemd-run record what they're asked.
#  - sizes as carriers bill them (20G, 1.5GB, 500M, off), cycles from any day 1-28 across months
#    and years, the cycle's days summed and the days before it not;
#  - the warning once per cycle; at the limit the mobile connection down with autoconnect off,
#    and nothing else touched; --resume, a higher limit, --limit off and a new cycle each bring
#    it back; settings refused without root (an unwritable state) and bad values refused.
# The phone's side (rmnet_ipa0 counted, the notification shown): MANUAL-TESTS.md.
#
#   make pi4-test T=fp6-data-usage
{ pkgs }:
pkgs.runCommand "fp6-data-usage-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  python3 -I - ${../modules/fairphone/data-usage.py} <<'EOF'
  import datetime, json, os, stat, subprocess, sys, tempfile
  script = sys.argv[1]
  d = tempfile.mkdtemp()
  log = d + '/calls'

  def peer(name, body):
    p = '%s/%s' % (d, name)
    with open(p, 'w') as f:
      f.write('#!/bin/sh\necho "%s $*" >> %s\n%s\n' % (name, log, body))
    os.chmod(p, 0o755)
    return p

  def days(*rows):
    return {'vnstatversion': '2.14', 'jsonversion': '2', 'interfaces': [{'name': 'rmnet_ipa0',
      'traffic': {'total': {'rx': 0, 'tx': 0}, 'day': [
        {'id': i, 'date': {'year': y, 'month': m, 'day': dd}, 'timestamp': 0, 'rx': rx, 'tx': tx}
        for i, (y, m, dd, rx, tx) in enumerate(rows)]}}]}

  env = dict(os.environ, SOS_DATA_STATE=d + '/state/state.json', PATH=d + ':' + os.environ['PATH'],
             SOS_VNSTAT=d + '/vnstat', SOS_NMCLI=d + '/nmcli')
  peer('nmcli', 'case "$*" in *"connection show"*) echo "Wi\\:Fi home:802-11-wireless"; echo "mobile:gsm";; esac')
  peer('loginctl', 'echo " c1 1000 izelnakri seat0 3232 user tty1 yes 16min ago"')
  peer('systemd-run', 'true')

  def run(*args, vn=None):
    if vn is not None:
      with open(d + '/vn.json', 'w') as f:
        json.dump(vn, f)
      peer('vnstat', 'cat %s/vn.json' % d)
    open(log, 'w').close()
    p = subprocess.run([sys.executable, '-I', script, *args], env=env, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr, open(log).read()

  # The pure parts, from the script itself.
  g = {'__name__': 'test'}
  exec(open(script).read(), g)
  size, cs, nc = g['size'], g['cycle_start'], g['next_cycle']
  assert size('20G') == 20 * 10**9 and size('1.5GB') == 1500 * 10**6 and size('500m') == 5 * 10**8
  assert size('2 GiB') == 2 * 2**30 and size('1KiB') == 1024 and size('0') == 0 and size('off') is None
  for bad in ('lots', '-1G', '5X'):
    try: size(bad); raise AssertionError(bad)
    except ValueError: pass
  D = datetime.date
  assert cs(D(2026, 12, 13), 1) == D(2026, 12, 1) and cs(D(2026, 12, 13), 20) == D(2026, 11, 20)
  assert cs(D(2027, 1, 3), 5) == D(2026, 12, 5) and nc(D(2026, 12, 5)) == D(2027, 1, 5)
  assert cs(D(2027, 3, 1), 28) == D(2027, 2, 28) and nc(D(2027, 1, 28)) == D(2027, 2, 28)
  today = D.today()
  start = cs(today, 1)
  before = start - datetime.timedelta(days=1)
  G = 10**9

  # Counting: this cycle's days only, down and up.
  vn = days((before.year, before.month, before.day, 50 * G, 5 * G),
            (start.year, start.month, start.day, 3 * G, 1 * G),
            (today.year, today.month, today.day, 2 * G, 0))
  rc, out, calls = run('--json', vn=vn)
  m = json.loads(out)
  assert rc == 0 and (m['rx'], m['tx'], m['used']) == (5 * G, 1 * G, 6 * G) and m['limit'] is None, m
  assert 'connection' not in calls, calls

  # Settings need root (the state unwritable here), and bad values are refused either way.
  os.makedirs(d + '/state'); os.chmod(d + '/state', 0o500)
  rc, out, _ = run('--limit', '10G')
  assert rc == 1 and 'sudo' in out, out
  os.chmod(d + '/state', 0o700)
  for args in (('--limit', 'lots'), ('--cycle-day', '31'), ('--cycle-day', 'x'), ('--warn',)):
    rc, out, _ = run(*args)
    assert rc == 2, (args, out)

  # Under the warning and the limit: nothing happens.
  rc, out, calls = run('--warn', '8G')
  rc, out, calls = run('--limit', '10G')
  assert rc == 0 and 'mobile' not in calls and 'notify-send' not in calls, calls
  assert '6.00 GB of 10.00 GB (60%)' in out, out

  # Over the warning: one notification, once per cycle.
  vn = days((today.year, today.month, today.day, 8 * G, 1 * G))
  rc, out, calls = run('--check', vn=vn)
  assert calls.count('notify-send') == 1 and 'Mobile data: 9.00 GB used' in calls, calls
  assert 'connection down' not in calls
  rc, out, calls = run('--check')
  assert 'notify-send' not in calls, calls

  # At the limit: the mobile connection (and only it) down, autoconnect off; once.
  vn = days((today.year, today.month, today.day, 10 * G, 1 * G))
  rc, out, calls = run('--check', vn=vn)
  assert 'nmcli connection modify mobile connection.autoconnect no' in calls, calls
  assert 'nmcli connection down mobile' in calls and 'Wi:Fi' not in calls and 'Wi\\:Fi' not in calls
  assert 'data off' in out, out
  rc, out, calls = run('--check')
  assert 'connection' not in calls.replace('connection show', str()), calls
  rc, out, _ = run()
  assert 'reached: data off' in out, out

  # --resume: on again, and the limit leaves it on for the rest of this cycle.
  rc, out, calls = run('--resume')
  assert 'nmcli connection modify mobile connection.autoconnect yes' in calls and 'connection up mobile' in calls, calls
  rc, out, calls = run('--check')
  assert 'connection down' not in calls, calls

  # A higher limit brings data back; so does --limit off (both from a fresh stop).
  st = json.load(open(env['SOS_DATA_STATE']))
  st['resumed'] = None; json.dump(st, open(env['SOS_DATA_STATE'], 'w'))
  rc, out, calls = run('--check')
  assert 'connection down mobile' in calls, calls
  rc, out, calls = run('--limit', '20G')
  assert 'connection up mobile' in calls, calls
  rc, out, calls = run('--limit', '10G')
  assert 'connection down mobile' in calls, calls
  rc, out, calls = run('--limit', 'off')
  assert 'connection up mobile' in calls, calls

  # A new cycle brings data back (the stop recorded in the last one).
  rc, out, calls = run('--limit', '10G')
  st = json.load(open(env['SOS_DATA_STATE']))
  assert st['stopped'] == start.isoformat(), st
  st['stopped'] = (start - datetime.timedelta(days=40)).isoformat()
  json.dump(st, open(env['SOS_DATA_STATE'], 'w'))
  rc, out, calls = run('--check', vn=days())
  assert 'connection up mobile' in calls and 'on again' in out, (calls, out)

  # The cycle day moves the window: from the 28th, today's cycle may hold yesterday too.
  rc, out, calls = run('--cycle-day', '28')
  rc, out, _ = run('--json', vn=days((before.year, before.month, before.day, 1 * G, 0)))
  m = json.loads(out)
  assert m['cycle_start'] == cs(today, 28).isoformat(), m
  assert m['used'] == (1 * G if before >= cs(today, 28) else 0), m

  print('fp6-data-usage: counting, cycles, warning, limit, resume ok')
  EOF
  touch $out
''
