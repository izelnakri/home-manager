# Bluetooth keyboards and mice pair by themselves:
#
# - During the pairing window (5 min after boot, or after `bt-visible`; the same window phones
#   pair in, see bt-access.nix): ANY keyboard or mouse in pairing mode is paired, trusted and
#   connected. Multi-device keyboards ("Bluetooth 5.1 Keyboard" & co.) use a different address
#   per channel (Fn+1/2/3), so whichever channel you put in pairing mode works. Phones,
#   headphones and other devices are never auto-paired. Outside the window nothing new pairs.
# - Listed addresses pair whenever they're in pairing mode, window or not:
#     pi4.bluetooth.autoPair = [ "E6:7A:00:00:2C:8E" ]; # "Bluetooth 5.1 Keyboard" (Quest's channel)
# - Paired keyboards/mice (and listed devices) are kept trusted and reconnected when in range.
#
# A Bluetooth bond is a secret link key between the device and ONE host per channel, so a
# channel bonded to another host (the Quest) must be put in pairing mode again (or use another
# channel). Classic and BLE keyboards pair "Just Works" (no passkey) with the NoInputNoOutput
# agent. Log: `journalctl -u bt-autopair -f`.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.bluetooth;
  btctl = "${pkgs.bluez}/bin/bluetoothctl";
in
{
  options.pi4.bluetooth.autoPair = lib.mkOption {
    type = lib.types.listOf (lib.types.strMatching "([0-9A-F]{2}:){5}[0-9A-F]{2}");
    default = [ ];
    description = "Bluetooth addresses (upper case) to pair, trust and keep connected.";
  };

  config = lib.mkIf (cfg.autoPair != [ ]) {
    hardware.bluetooth.enable = true;
    hardware.bluetooth.settings.Policy.AutoEnable = true;
    boot.kernelModules = [ "uhid" ]; # BlueZ HID devices (keyboards) go through /dev/uhid

    systemd.services.bt-autopair = {
      description = "Pair, trust and connect configured Bluetooth devices";
      after = [ "bluetooth.service" ];
      requires = [ "bluetooth.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.bluez pkgs.gnugrep pkgs.coreutils pkgs.gawk pkgs.gnused ];
      serviceConfig = {
        Restart = "always";
        RestartSec = 10;
      };
      script = ''
        set +e
        devices="${lib.concatStringsSep " " cfg.autoPair}"
        window_open() { ${btctl} show 2>/dev/null | grep -q "Pairable: yes"; }
        is_input() { grep -qE "Icon: input-(keyboard|mouse)" <<<"$1"; }
        listed() { [[ " $devices " == *" $1 "* ]]; }
        pair_up() { # mac reason
          if ${btctl} --agent NoInputNoOutput --timeout 30 pair "$1" 2>&1 | grep -q "Pairing successful"; then
            echo "paired $1 ($2)"
            ${btctl} trust "$1"
            ${btctl} --timeout 15 connect "$1"
          fi
        }
        while true; do
          scanned=0
          scan() { [ "$scanned" = 1 ] || { ${btctl} --timeout 15 scan on >/dev/null 2>&1; scanned=1; }; }
          # 1. Listed devices: pair whenever they're in pairing mode.
          for mac in $devices; do
            if ! ${btctl} info "$mac" 2>&1 | grep -q "Paired: yes"; then
              scan
              pair_up "$mac" listed
            fi
          done
          # 2. Pairing window open: any keyboard or mouse in pairing mode.
          if window_open; then
            scan
            for mac in $(${btctl} devices | awk '$1 == "Device" { print $2 }'); do
              info=$(${btctl} info "$mac" 2>&1)
              if is_input "$info" && ! grep -q "Paired: yes" <<<"$info"; then
                pair_up "$mac" "$(sed -n 's/^\s*Name: //p' <<<"$info" | head -1), pairing window"
              fi
            done
          fi
          # 3. Paired keyboards/mice and listed devices: trusted, and connected when in range.
          for mac in $(${btctl} devices Paired | awk '$1 == "Device" { print $2 }'); do
            info=$(${btctl} info "$mac" 2>&1)
            is_input "$info" || listed "$mac" || continue
            grep -q "Trusted: yes" <<<"$info" || ${btctl} trust "$mac"
            if ! grep -q "Connected: yes" <<<"$info"; then
              ${btctl} --timeout 10 connect "$mac" >/dev/null 2>&1 && echo "connected $mac"
            fi
          done
          sleep 10
        done
      '';
    };
  };
}
