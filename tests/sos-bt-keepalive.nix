# Fast tier (seconds, no VM, no Bluetooth hardware): bt-keepalive against a fake adapter.
# Faked, only what the script uses: bluetoothctl (show / power on), rfkill, modprobe (reloading
# hci_uart "restarts the chip": un-hangs it), systemctl (restarts logged), sleep (instant).
# Scenarios: powered -> nothing; off -> powered on, no chip restart; hung (power on fails) ->
# exactly one chip restart, powered again, routing + pairing services restarted; hung for good
# -> no restart storm (one per RELOAD_EVERY); no adapter (VM) -> nothing.
#
#   nix build .#checks.<system>.sos-bt-keepalive -L      (runs on the Pi too: aarch64-linux)
{ pkgs }:
let
  fake = name: body: pkgs.writeShellScript name ''
    set -u
    echo "${name} $*" >> "$STATE/calls"
    ${body}
  '';
  fakes = pkgs.runCommand "fake-bluetooth-adapter" { } ''
    mkdir -p $out/bin
    ln -s ${fake "bluetoothctl" ''
      case "$1" in
        show) echo "Controller D8:3A:DD:38:54:3A"
              if [ -e "$STATE/powered" ]; then echo "	Powered: yes"; else echo "	Powered: no"; fi ;;
        power) [ "$2" = on ] || exit 0
               if [ -e "$STATE/hung" ]; then echo "Failed to set power on: org.bluez.Error.Failed"; exit 1; fi
               touch "$STATE/powered"; echo "Changing power on succeeded" ;;
      esac
    ''} $out/bin/bluetoothctl
    ln -s ${fake "btmgmt" ''
      case "$1" in
        info) s="powered ssp br/edr le"; [ -e "$STATE/connectable" ] && s="powered connectable ssp br/edr le"
              echo "	current settings: $s" ;;
        connectable) [ "$2" = on ] && touch "$STATE/connectable" ;;
      esac
    ''} $out/bin/btmgmt
    ln -s ${fake "rfkill" ''
      # Blocking powers the chip off (the Fairphone's WCN: its driver cuts its power): not hung after.
      if [ "$1" = block ] && [ ! -e "$STATE/broken" ]; then rm -f "$STATE/hung" "$STATE/powered"; fi
    ''} $out/bin/rfkill
    ln -s ${fake "modprobe" ''
      # Reloading the UART driver power-cycles the chip: fresh firmware, not hung, not powered.
      if [ "$1" = hci_uart ] && [ ! -e "$STATE/broken" ]; then rm -f "$STATE/hung" "$STATE/powered"; fi
    ''} $out/bin/modprobe
    ln -s ${fake "systemctl" "true"} $out/bin/systemctl
    ln -s ${fake "sleep" "true"} $out/bin/sleep
  '';
  script = ../modules/raspberry-pi/bt-keepalive.sh;
in
pkgs.runCommand "sos-bt-keepalive-check" { } ''
  export PATH=${fakes}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin
  run() { # state files..., then: rounds
    export STATE=$(mktemp -d)
    export SYSFS_HCI=$STATE/hci0
    touch $SYSFS_HCI
    for f in "$@"; do touch "$STATE/$f"; done
  }
  calls() { cat $STATE/calls 2>/dev/null; }

  echo "== powered + connectable: nothing to do"
  run powered connectable; ROUNDS=3 ${pkgs.bash}/bin/bash ${script}
  ! calls | grep -q -E "power on|modprobe|connectable on"

  echo "== powered but not connectable (after a chip restart): connectable again"
  run powered; ROUNDS=2 ${pkgs.bash}/bin/bash ${script}
  calls | grep -q "btmgmt connectable on"; [ -e $STATE/connectable ]
  ! calls | grep -q -E "power on|modprobe"

  echo "== off: powered on, no chip restart"
  run; ROUNDS=2 ${pkgs.bash}/bin/bash ${script}
  calls | grep -q "bluetoothctl power on"; [ -e $STATE/powered ]
  ! calls | grep -q modprobe

  echo "== hung: one chip restart, on again, mic routing + pairing restarted"
  run hung; ROUNDS=3 ${pkgs.bash}/bin/bash ${script}
  [ -e $STATE/powered ]
  [ "$(calls | grep -c 'modprobe -r hci_uart')" = 1 ]
  calls | grep -q "systemctl restart bt-sco-route.service bt-access.service"

  echo "== hung for good: no restart storm"
  run hung broken; ROUNDS=5 ${pkgs.bash}/bin/bash ${script}
  [ "$(calls | grep -c 'modprobe -r hci_uart')" = 1 ]
  ! calls | grep -q "systemctl restart"

  echo "== hung, CHIP_RESTART=rfkill (the Fairphone): a power cycle, never a driver reload"
  run hung; CHIP_RESTART=rfkill ROUNDS=3 ${pkgs.bash}/bin/bash ${script} > $STATE/log
  [ -e $STATE/powered ]
  [ "$(calls | grep -c 'rfkill block bluetooth')" = 1 ]
  ! calls | grep -q modprobe
  grep -q "power-cycling it through rfkill" $STATE/log
  calls | grep -q "systemctl restart bt-sco-route.service bt-access.service"

  echo "== check of the check: the rfkill scene fails if the script reloads instead"
  run hung; CHIP_RESTART=reload ROUNDS=3 ${pkgs.bash}/bin/bash ${script} > /dev/null
  calls | grep -q modprobe  # (the assertion above would have caught it)

  echo "== off on purpose (HOLD_FILE there, the Fairphone's sleep): left off; gone: powered on"
  run; HOLD_FILE=$STATE/held; touch $HOLD_FILE; HOLD_FILE=$HOLD_FILE ROUNDS=3 ${pkgs.bash}/bin/bash ${script}
  ! calls | grep -q -E "power on|rfkill|modprobe"
  [ ! -e $STATE/powered ]
  rm $HOLD_FILE; HOLD_FILE=$HOLD_FILE ROUNDS=1 ${pkgs.bash}/bin/bash ${script}
  [ -e $STATE/powered ]

  echo "== no adapter (VM): nothing"
  run; rm $SYSFS_HCI; ROUNDS=3 ${pkgs.bash}/bin/bash ${script}
  ! calls | grep -q -E "power on|modprobe"

  touch $out
''
