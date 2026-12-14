# The screen on for every incoming call (modules/fairphone/voice.nix, voice-scripts.nix): the
# phone's own sos-fp6-call-wake against stand-ins for the compositor, GNOME Calls, ModemManager
# and the notification server, on real D-Bus session and system buses. Seconds, no VM.
#
# Scenes (./fp6-call-wake/scene.py): an incoming call with the screen off, and on (unlocked, the
# Calls app open: the wake is harmless); an outgoing call leaves a dark screen alone; GNOME Calls
# restarted, then a call; a call on the modem's own line (it missed imsd: Calls doesn't show it):
# the screen on and a notification with the caller; ModemManager restarted, then such a call.
# And sos-fp6-volte-status: no notice while calls work or with no network at all; abroad with
# VoLTE not registering, one notice (the network, "roaming") after the grace period, replaced by
# "Calls available again" when it registers.
# Phosh's own part (the lock screen showing the call) needs the phone: MANUAL-TESTS.md.
#
#   nix build .#checks.aarch64-linux.fp6-call-wake
{ pkgs }:
let
  scripts = import ../modules/fairphone/voice-scripts.nix { inherit pkgs; };
  py = pkgs.python3.withPackages (p: [ p.pygobject3 ]);
  # A system bus anyone may own names on (the test's stand-in for ModemManager).
  systemConf = pkgs.writeText "system.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
     "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig><type>system</type><listen>unix:path=@SOCK@</listen>
      <auth>EXTERNAL</auth>
      <policy context="default"><allow user="*"/><allow own="*"/><allow send_type="method_call"/>
        <allow send_destination="*"/><allow receive_sender="*"/><allow eavesdrop="true"/></policy>
    </busconfig>
  '';
in
pkgs.runCommand "fp6-call-wake" {
  nativeBuildInputs = [ pkgs.dbus py pkgs.gobject-introspection ];
} ''
  export HOME=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR/run; mkdir -p -m 700 $XDG_RUNTIME_DIR
  sed "s|@SOCK@|$TMPDIR/system_bus|" ${systemConf} > system.conf
  dbus-daemon --config-file=system.conf --nofork --nopidfile &
  dbus-daemon --config-file=${pkgs.dbus}/share/dbus-1/session.conf --address=unix:path=$XDG_RUNTIME_DIR/bus --nofork --nopidfile &
  export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus DBUS_SYSTEM_BUS_ADDRESS=unix:path=$TMPDIR/system_bus
  for i in $(seq 1 50); do [ -S $TMPDIR/system_bus ] && [ -S $XDG_RUNTIME_DIR/bus ] && break; sleep 0.1; done
  python3 ${./fp6-call-wake/scene.py} ${pkgs.lib.getExe scripts.callWake} ${pkgs.lib.getExe scripts.volteStatus}
  # The check of the check: a watcher that never wakes the screen must fail the first scene.
  if python3 ${./fp6-call-wake/scene.py} ${pkgs.writeShellScript "no-wake" "exec sleep 600"} > none.log 2>&1; then
    cat none.log; echo "FAIL: a watcher that does nothing passed"; exit 1
  fi
  grep -q "FAIL: an incoming call, the screen off" none.log && echo "ok: a watcher that does nothing fails"
  touch $out
''
