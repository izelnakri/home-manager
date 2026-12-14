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
def n_call(c, s, p, i, method, args, inv):
    if method == 'Notify':
        notes.append(args.unpack()[3]); inv.return_value(GLib.Variant('(u)', (len(notes),)))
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
print("all scenes passed")
