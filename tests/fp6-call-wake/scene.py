# tests/fp6-call-wake.nix's scenes: stand-ins for the compositor (Mutter's DisplayConfig, Phosh's),
# GNOME Calls, ModemManager and the notification server, on a session and a system bus; the
# phone's own sos-fp6-call-wake between them. Each scene: the screen's state, a call, what must
# follow.
#
#   scene.py <sos-fp6-call-wake>      exits non-zero on the first failure
import os, signal, subprocess, sys, time
from gi.repository import Gio, GLib

ctx = GLib.MainContext.default()
def pump(secs):
    end = time.time() + secs
    while time.time() < end:
        while ctx.iteration(False):
            pass
        time.sleep(0.02)

def until(cond, secs, what):
    end = time.time() + secs
    while time.time() < end:
        pump(0.05)
        if cond():
            return
    print(f"FAIL: {what}"); stop(); sys.exit(1)

session = Gio.bus_get_sync(Gio.BusType.SESSION)
system = Gio.bus_get_sync(Gio.BusType.SYSTEM)

def export(bus, path, xml, method=None, get=None, setp=None):
    iface = Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]
    return bus.register_object(path, iface, method, get, setp)

def own(bus, name):
    r = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                      'RequestName', GLib.Variant('(su)', (name, 4)), None, 0, -1, None)
    assert r.unpack()[0] == 1, name
def release(bus, name):
    bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                  'ReleaseName', GLib.Variant('(s)', (name,)), None, 0, -1, None)

# The compositor: PowerSaveMode (0 on, 3 off), every write counted.
screen = {'mode': 3, 'writes': 0}
def m_get(c, s, p, i, prop): return GLib.Variant('i', screen['mode'])
def m_set(c, s, p, i, prop, v):
    screen['mode'] = v.unpack(); screen['writes'] += 1; return True
export(session, '/org/gnome/Mutter/DisplayConfig', '''<node><interface name="org.gnome.Mutter.DisplayConfig">
  <property name="PowerSaveMode" type="i" access="readwrite"/></interface></node>''', None, m_get, m_set)
own(session, 'org.gnome.Mutter.DisplayConfig')

# The notification server.
notes = []
bodies = []   # (replaces_id, summary, body)
def n_call(c, s, p, i, method, args, inv):
    if method == 'Notify':
        a = args.unpack(); notes.append(a[3]); bodies.append((a[1], a[3], a[4]))
        inv.return_value(GLib.Variant('(u)', (a[1] or len(notes),)))
    elif method == 'GetServerInformation':
        inv.return_value(GLib.Variant('(ssss)', ('test', 'test', '1', '1.2')))
    else:
        inv.return_value(GLib.Variant('(as)', ([],)))
export(session, '/org/freedesktop/Notifications', '''<node><interface name="org.freedesktop.Notifications">
  <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
  <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
  <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
  <method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/>
  <arg type="s" direction="out"/><arg type="s" direction="out"/></method>
  <method name="GetCapabilities"><arg type="as" direction="out"/></method></interface></node>''', n_call)
own(session, 'org.freedesktop.Notifications')

# GNOME Calls: a call announced on its object manager.
own(session, 'org.gnome.Calls')
ncall = [0]
def calls_call(inbound):
    ncall[0] += 1
    session.emit_signal(None, '/org/gnome/Calls', 'org.freedesktop.DBus.ObjectManager', 'InterfacesAdded',
        GLib.Variant('(oa{sa{sv}})', (f'/org/gnome/Calls/Call/{ncall[0]}',
            {'org.gnome.Calls.Call': {'Inbound': GLib.Variant('b', inbound), 'Id': GLib.Variant('s', 'test')}})))

# ModemManager: a call on the modem's own line, its number on the call object.
own(system, 'org.freedesktop.ModemManager1')
def mm_get(c, s, p, i, prop): return GLib.Variant('s', '+15550100')
def mm_call():
    ncall[0] += 1
    path = f'/org/freedesktop/ModemManager1/Call/{ncall[0]}'
    export(system, path, '''<node><interface name="org.freedesktop.ModemManager1.Call">
      <property name="Number" type="s" access="read"/></interface></node>''', None, mm_get)
    system.emit_signal(None, '/org/freedesktop/ModemManager1/Modem/0', 'org.freedesktop.ModemManager1.Modem.Voice',
                       'CallAdded', GLib.Variant('(o)', (path,)))

wake = subprocess.Popen([sys.argv[1]], start_new_session=True)   # its own group: stopped whole (as systemd does)
pump(1.5)   # its monitors up

def stop():
    try: os.killpg(wake.pid, signal.SIGTERM)
    except Exception: pass

def scene(name, mode, act, want_mode, want_writes=None):
    screen['mode'], w0 = mode, screen['writes']
    act()
    if want_mode == mode and want_writes is None:
        pump(1.5)
        if not (screen['mode'] == mode and screen['writes'] == w0):
            print(f"FAIL: {name}: the screen was touched"); stop(); sys.exit(1)
    else:
        until(lambda: screen['mode'] == want_mode and screen['writes'] > w0, 3, f"{name}: the screen stayed {screen['mode']}")
    print(f"ok: {name}")

scene("an incoming call, the screen off (asleep, or locked and dark)", 3, lambda: calls_call(True), 0)
scene("an incoming call, the screen on (unlocked, or the Calls app open)", 0, lambda: calls_call(True), 0, True)
scene("an outgoing call, the screen off: left alone", 3, lambda: calls_call(False), 3)
release(session, 'org.gnome.Calls'); pump(0.5); own(session, 'org.gnome.Calls'); pump(1)
scene("an incoming call after GNOME Calls restarted", 3, lambda: calls_call(True), 0)
n0 = len(notes)
scene("a call on the modem's own line: the screen on", 3, mm_call, 0)
until(lambda: len(notes) > n0, 3, "no notification for the modem's call")
assert '+15550100' in notes[-1], f"FAIL: the notification without the caller: {notes[-1]!r}"
print(f"ok: its notification: {notes[-1]}")
release(system, 'org.freedesktop.ModemManager1'); pump(0.5); own(system, 'org.freedesktop.ModemManager1'); pump(1)
scene("a call on the modem's own line after ModemManager restarted", 3, mm_call, 0)
assert wake.poll() is None, "FAIL: sos-fp6-call-wake exited"
os.killpg(wake.pid, signal.SIGTERM)

# ---- sos-fp6-volte-status: says when calls can't reach the phone
if len(sys.argv) > 2:
    ims = {'registered': True}
    own(system, 'net.catcrafts.IMS1')
    def i_call(c, s_, p, i, method, args, inv):
        inv.return_value(GLib.Variant('(a{sv})', ({'registered': GLib.Variant('b', ims['registered']), 'expiry': GLib.Variant('u', 600)},)))
    export(system, '/net/catcrafts/IMS1', '''<node><interface name="net.catcrafts.IMS1">
      <method name="GetStatus"><arg type="a{sv}" direction="out"/></method></interface></node>''', i_call)
    net = {'state': 1, 'op': 'Vodafone TR'}
    def om_call(c, s_, p, i, method, args, inv):
        objs = {'/org/freedesktop/ModemManager1/Modem/0': {
            'org.freedesktop.ModemManager1.Modem.Modem3gpp': {
                'RegistrationState': GLib.Variant('u', net['state']), 'OperatorName': GLib.Variant('s', net['op'])}}}
        inv.return_value(GLib.Variant('(a{oa{sa{sv}}})', (objs,)))
    export(system, '/org/freedesktop/ModemManager1', '''<node><interface name="org.freedesktop.DBus.ObjectManager">
      <method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method></interface></node>''', om_call)
    env = dict(os.environ, VOLTE_POLL='1', VOLTE_GRACE='2')
    vs = subprocess.Popen([sys.argv[2]], start_new_session=True, env=env)
    def stopvs():
        try: os.killpg(vs.pid, signal.SIGTERM)
        except Exception: pass
    def fail(m): print("FAIL: " + m); stopvs(); sys.exit(1)
    n0 = len(bodies); pump(3.5)
    if len(bodies) != n0: fail(f"a notice while calls work: {bodies[-1]}")
    print("ok: calls registered: no notice")
    ims['registered'] = False; net.update(state=0); pump(4.5)
    if len(bodies) != n0: fail(f"a notice with no network at all: {bodies[-1]}")
    print("ok: no network at all: no notice (the status bar says it)")
    net.update(state=5, op='Movistar'); pump(1.0)
    if len(bodies) != n0: fail("a notice before the grace period")
    end = time.time() + 6
    while time.time() < end and len(bodies) == n0: pump(0.2)
    if len(bodies) == n0: fail("no notice: abroad, VoLTE not registering")
    rid, summ, body = bodies[-1]
    if summ != 'Calls unavailable' or 'Movistar (roaming)' not in body or 'Another network' not in body: fail(f"the notice: {summ!r} {body!r}")
    print(f"ok: roaming, VoLTE not registering: \"{summ}: {body}\"")
    n1 = len(bodies); pump(3.5)
    if len(bodies) != n1: fail("the notice repeated")
    print("ok: said once")
    ims['registered'] = True
    end = time.time() + 4
    while time.time() < end and len(bodies) == n1: pump(0.2)
    if len(bodies) == n1 or bodies[-1][1] != 'Calls available again': fail(f"no all-clear: {bodies[-1:]}")
    if bodies[-1][0] == 0: fail("the all-clear did not replace the notice")
    print("ok: registered again: the notice replaced by \"Calls available again\"")
    stopvs()
print("all scenes passed")
