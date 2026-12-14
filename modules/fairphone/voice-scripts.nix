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
  #  - an address gone from the ims PDN's interface (DEV in /run/imsd.env: the PDN went away);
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
        # The ims PDN's own interface only (ims-pdn-up.sh's DEV, read at each event: it changes):
        # the internet one reconnects on its own (was: any qmapmux*: a data reconnect cost a
        # minute of VoLTE, 2026-12-14).
        ip -o monitor address | while read -r line; do
          dev=$(sed -n 's/^DEV=//p' "''${IMSD_ENV:-/run/imsd.env}" 2>/dev/null || true)   # (set -e: no file yet)
          case "$line" in "Deleted"*" ''${dev:-qmapmux-none} "*) echo "address: $line" ;; esac
        done &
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

  # A headset that connects becomes the default (its speaker and microphone): a call then starts
  # in it, and one under way moves to it. WirePlumber kept the default callaudiod had stored (the
  # phone's speaker) and a connected JBL never played a call; it took the call only for the second
  # the phone's devices were gone in a profile switch (2026-12-14). Each headset once per
  # connection: chosen back to the phone (the top panel's sound menu), it stays there. Gone, the
  # phone's devices are the defaults again (WirePlumber's own fallback). Headsets: Bluetooth
  # (bluez_output.*) and USB (alsa_output.usb-*) speakers, HEADSET_RE overrides; the microphone:
  # the source whose name carries the speaker's device name (bluez_input.<address>,
  # alsa_input.usb-<id>.*).
  headsetRoute = pkgs.writeShellApplication {
    name = "sos-fp6-headset-route";
    runtimeInputs = [ pkgs.pipewire pkgs.wireplumber pkgs.jq pkgs.coreutils pkgs.gnugrep pkgs.gnused ];
    text = ''
      re=''${HEADSET_RE:-^(bluez_output[.]|alsa_output[.]usb-)}
      known=" "
      nodes() { pw-dump 2>/dev/null | jq -r '.[] | select(.type == "PipeWire:Interface:Node") | [.id, .info.props["node.name"] // "", .info.props["media.class"] // ""] | @tsv'; }
      check() {
        local all now="" id name class dev src
        all=$(nodes)
        while IFS=$'\t' read -r id name class; do
          if [ "$class" != Audio/Sink ] || ! echo "$name" | grep -qE "$re"; then continue; fi
          now="$now$name "
          case "$known" in *" $name "*) continue ;; esac
          dev=$(echo "$name" | sed -E 's/^(bluez_output|alsa_output)[.]//; s/[.][^.]*$//; s/^usb-//')
          src=$(echo "$all" | awk -F'\t' -v d="$dev" '$3 ~ /^Audio\/Source/ && index($2, d) && $2 !~ /monitor/ {print $1; exit}')
          echo "headset: $name -> the default speaker''${src:+ and microphone}"
          wpctl set-default "$id" || true
          [ -z "$src" ] || wpctl set-default "$src" || true
        done <<< "$all"
        known=" $now"
      }
      check
      pw-dump --monitor --no-colors 2>/dev/null | grep --line-buffered -E '"type": "PipeWire:Interface:Node"|"info": null' | while true; do
        if read -r -t 1 _; then
          while read -r -t 0.5 _; do :; done   # (a burst: a device's nodes come together)
          check
        else
          rc=$?; [ "$rc" -gt 128 ] || exit 1    # EOF: PipeWire gone (systemd starts it again)
        fi
      done
    '';
  };

  # Whether calls can reach the phone, said when they can't: imsd not registered for 3 minutes
  # while the modem is on a network (abroad: a network without VoLTE roaming for the SIM; 2G/3G
  # calls have no sound on this phone, so it stays on 4G/5G: modem.nix, fp6-carrier.py). A
  # notification that stays, with the network and whether it's roaming; replaced by "available
  # again" when imsd registers. SMS and data don't depend on it. VOLTE_POLL / VOLTE_GRACE (s):
  # the tests' timings.
  volteStatus = pkgs.writeShellApplication {
    name = "sos-fp6-volte-status";
    runtimeInputs = [ pkgs.glib pkgs.systemd pkgs.gnugrep pkgs.gnused pkgs.libnotify pkgs.coreutils ];
    text = ''
      poll=''${VOLTE_POLL:-30} grace=''${VOLTE_GRACE:-180}
      registered() {
        busctl --system call net.catcrafts.IMS1 /net/catcrafts/IMS1 net.catcrafts.IMS1 GetStatus 2>/dev/null \
          | grep -q '"registered" b true'
      }
      # The modem's 3GPP registration (1 home, 5 roaming) and operator, from ModemManager's objects.
      modem() {
        gdbus call --system --dest org.freedesktop.ModemManager1 --object-path /org/freedesktop/ModemManager1 \
          --method org.freedesktop.DBus.ObjectManager.GetManagedObjects 2>/dev/null || true
      }
      down=0 id="" said=""
      while true; do
        if registered; then
          if [ -n "$said" ]; then
            notify-send -a Calls -i call-start-symbolic -r "$id" -t 10000 "Calls available again" \
              "VoLTE is registered: calls reach this phone." || true
            echo "calls available again"; said=""
          fi
          down=0
        else
          m=$(modem)
          state=$(echo "$m" | grep -oE "'RegistrationState': <uint32 [0-9]+>" | grep -oE "[0-9]+>" | tr -d '>' | head -1)
          op=$(echo "$m" | grep -oE "'OperatorName': <'[^']*'>" | sed -E "s/.*<'(.*)'>/\1/" | head -1)
          if [ "''${state:-0}" = 1 ] || [ "''${state:-0}" = 5 ]; then
            down=$(( down + poll ))
            if [ "$down" -ge "$grace" ] && [ -z "$said" ]; then
              where=''${op:-this network}; hint=""
              # Abroad, VoLTE roaming depends on the network the phone roams on: another may have it.
              if [ "$state" = 5 ]; then where="$where (roaming)"; hint=" Another network may have VoLTE roaming: Settings, Mobile Network, Network."; fi
              id=$(notify-send -a Calls -i call-missed-symbolic -u critical -t 0 -p "Calls unavailable" \
                "VoLTE isn't registering on $where: calls can't reach this phone. SMS and mobile data still work.$hint" || true)
              echo "calls unavailable on $where"; said=1
            fi
          else
            down=0   # no network at all: the status bar says so already
          fi
        fi
        sleep "$poll"
      done
    '';
  };
}
