# The scripts around imsd's calls (./voice.nix), on their own for the tests that run them
# (../../tests/fp6-call-wake.nix; ../../tests/fp6-voice.nix).
{ pkgs }:
{
  # The screen on for an incoming call, the user's (their session bus: the compositor):
  #  - a call GNOME Calls announces (imsd's, through imsd-ofonod): Phosh 0.54 rang on a black
  #    screen until a button was pressed (2026-12-14); the lock screen then shows the call;
  #  - a call that came over the modem's own line (ModemManager) while imsd wasn't reachable on
  #    the network (a stale registration: two calls rang only there, unseen, 2026-12-14): Calls
  #    doesn't show those (it listens to imsd), and they carry no audio on this phone. The screen
  #    on and a notification with the caller, so no call is missed without a trace.
  callWake = pkgs.writeShellApplication {
    name = "sos-fp6-call-wake";
    runtimeInputs = [ pkgs.glib pkgs.systemd pkgs.gnugrep pkgs.libnotify pkgs.coreutils ];
    text = ''
      wake() {
        busctl --user set-property org.gnome.Mutter.DisplayConfig /org/gnome/Mutter/DisplayConfig \
          org.gnome.Mutter.DisplayConfig PowerSaveMode i 0 || true
      }
      gdbus monitor --session --dest org.gnome.Calls --object-path /org/gnome/Calls |
        grep --line-buffered -E "InterfacesAdded.*org.gnome.Calls.Call.*'Inbound': <true>" |
        while read -r _; do echo "incoming call: screen on"; wake; done &
      gdbus monitor --system --dest org.freedesktop.ModemManager1 |
        grep --line-buffered -E "org.freedesktop.ModemManager1.Modem.Voice.CallAdded" |
        while read -r line; do
          path=$(echo "$line" | grep -oE "/org/freedesktop/ModemManager1/Call/[0-9]+" || true)
          num=$(gdbus call --system --dest org.freedesktop.ModemManager1 --object-path "$path" \
            --method org.freedesktop.DBus.Properties.Get org.freedesktop.ModemManager1.Call Number 2>/dev/null |
            grep -oE "'[^']*'" | tr -d "'" || true)
          echo "a call on the modem's own line: screen on, a notification"
          wake
          notify-send -u critical -a Calls -i call-missed-symbolic "Missed call from ''${num:-an unknown number}" \
            "It came over the modem's own line while calls were reconnecting: it couldn't ring here. Call back." || true
        done &
      wait -n
      exit 1   # either watcher gone: systemd starts it again
    '';
  };

  # imsd registered again when what it registered over changed. Its own re-registration (every 30
  # min) only logged its failure (2026-12-14: after ModemManager restarted, the IMS PDN's address
  # changed, "keepalive re-REGISTER failed: ... cannot bind", and imsd stayed unreachable: calls
  # went to the modem's own line). Restarts imsd (a fresh PDN and registration, ~20 s) on:
  #  - imsd's own word that a registration failed;
  #  - an address gone from a mobile interface (qmapmux*: the PDN went away);
  #  - the modem's network registration changing, or a call coming over the modem's own line (the
  #    network no longer reaching imsd).
  # Once things settle (5 s quiet), and not within 30 s of imsd's last start (its own start
  # changes the addresses).
  imsWatch = pkgs.writeShellApplication {
    name = "sos-fp6-ims-watch";
    runtimeInputs = [ pkgs.glib pkgs.systemd pkgs.gnugrep pkgs.gnused pkgs.iproute2 pkgs.coreutils ];
    text = ''
      events() {
        journalctl -f -n0 -o cat -t imsd |
          grep --line-buffered -E "re-REGISTER failed|REGISTER failed|registration failed|deregistered" |
          sed -u 's/^/imsd: /' &
        ip -o monitor address | grep --line-buffered -E "^Deleted.* qmapmux" | sed -u 's/^/address: /' &
        gdbus monitor --system --dest org.freedesktop.ModemManager1 |
          grep --line-buffered -E "Modem.Voice.CallAdded|'RegistrationState'" | sed -u 's/^/modem: /' &
        wait -n
      }
      since_start() {  # (wall clock: /proc/uptime counts sleep, systemd's monotonic stamps don't)
        local t; t=$(systemctl show -P ActiveEnterTimestamp --timestamp=unix imsd | tr -d @)
        echo $(( $(date +%s) - ''${t:-0} ))
      }
      pending=""
      events | while true; do
        if read -r -t 5 ev; then pending="$ev"; continue; else rc=$?; fi   # (read's status: after `fi`, $? is the if's)
        [ "$rc" -gt 128 ] || exit 1          # not a timeout: EOF, a watcher gone (systemd starts it again)
        [ -n "$pending" ] || continue
        if [ "$(since_start)" -ge 30 ]; then
          echo "re-registering imsd: $pending"
          systemctl restart --no-block imsd
        fi
        pending=""
      done
    '';
  };
}
