# Bluetooth keyboards and mice pair by themselves:
#
# - During the pairing window (2 min after `bt-visible`, none after boot; the same window phones
#   pair in, see bt-access.nix): ANY keyboard or mouse in pairing mode is paired, trusted and
#   connected. Multi-device keyboards ("Bluetooth 5.1 Keyboard" & co.) use a different address
#   per channel (Fn+1/2/3), so whichever channel you put in pairing mode works. Phones,
#   headphones and other devices are never auto-paired. Outside the window nothing new pairs.
# - Listed addresses pair whenever they're in pairing mode, window or not:
#     sos.bluetooth.autoPair = [ "E6:7A:00:00:2C:8E" ]; # "Bluetooth 5.1 Keyboard" (Quest's channel)
# - Paired keyboards/mice (and listed devices) are kept trusted and reconnected when in range.
#
# A Bluetooth bond is a secret link key between the device and ONE host per channel, so a
# channel bonded to another host (the Quest) must be put in pairing mode again (or use another
# channel). Classic and BLE keyboards pair "Just Works" (no passkey) with the NoInputNoOutput
# agent. Log: `journalctl -u bt-autopair -f`.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.bluetooth;
  btctl = "${pkgs.bluez}/bin/bluetoothctl";
in
{
  options.sos.bluetooth.autoPair = lib.mkOption {
    type = lib.types.listOf (lib.types.strMatching "([0-9A-F]{2}:){5}[0-9A-F]{2}");
    default = [ ];
    description = "Bluetooth addresses (upper case) to pair, trust and keep connected.";
  };

  # Also with bt-access's open pairing (the unlock system), list or not: any keyboard in pairing
  # mode pairs there.
  config = lib.mkIf (cfg.autoPair != [ ] || lib.attrByPath [ "access" "openPairing" ] false cfg) {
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
        # The no-code window: bt-access keeps this file while it's open. (Not "Pairable: yes":
        # the adapter is pairable all the time now, with bt-access asking a human to accept;
        # auto-pairing any nearby keyboard at any time would let a stranger's keyboard type.)
        window_open() { [ -e "''${BT_WINDOW_FILE:-/run/bt-access/window}" ]; }
        adapter_pairable() { ${btctl} show 2>/dev/null | grep -q "Pairable: yes"; }
        is_input() { grep -qE "Icon: input-(keyboard|mouse)" <<<"$1"; }
        listed() { [[ " $devices " == *" $1 "* ]]; }
        pair_up() { # mac reason
          stop_background_scan # pairing is more reliable without discovery running (it resumes next round)
          # Bonding (saving the key, so it reconnects later without pairing mode) needs the
          # adapter pairable; outside the window it isn't (bt-access): open it just for this.
          local was_open=0; adapter_pairable && was_open=1
          [ $was_open = 1 ] || ${btctl} pairable on >/dev/null
          if ${btctl} --agent NoInputNoOutput --timeout 30 pair "$1" 2>&1 | grep -q "Pairing successful"; then
            echo "paired $1 ($2)"
            ${btctl} trust "$1"
            ${btctl} --timeout 15 connect "$1"
          fi
          [ $was_open = 1 ] || ${btctl} pairable off >/dev/null
        }
        # Paired *with a saved key*. A pairing made while the adapter wasn't pairable has none
        # ("Bonded: no"): it lasts only until the device disconnects. (Older BlueZ without the
        # Bonded property: Paired is all there is.)
        bonded() { if grep -q "Bonded:" <<<"$1"; then grep -q "Bonded: yes" <<<"$1"; else grep -q "Paired: yes" <<<"$1"; fi; }
        scanner=""
        declare -A last_try # mac -> $SECONDS of the last reconnect attempt
        declare -A wait_for # mac -> seconds until the next one (60, doubling while it stays down, 600 at most)
        # Pairing window: discovery runs all the time in the background and the loop below
        # checks every 3 s, so a keyboard in pairing mode is picked up within seconds.
        background_scan() {
          if [ -z "$scanner" ] || ! kill -0 "$scanner" 2>/dev/null; then
            ${btctl} --timeout 600 scan on >/dev/null 2>&1 &
            scanner=$!
          fi
        }
        stop_background_scan() { [ -n "$scanner" ] && kill "$scanner" 2>/dev/null; scanner=""; }
        while true; do
          scanned=0
          scan() {
            if [ -n "$scanner" ]; then return; fi # the background one already discovers
            [ "$scanned" = 1 ] || { ${btctl} --timeout 10 scan on >/dev/null 2>&1; scanned=1; }
          }
          if window_open; then background_scan; else stop_background_scan; fi
          # 1. Listed devices: pair (with a saved key) whenever they're in pairing mode.
          for mac in $devices; do
            info=$(${btctl} info "$mac" 2>&1)
            bonded "$info" && continue
            # Key-less pairing still connected: leave it working; re-bond once it's gone.
            grep -q "Connected: yes" <<<"$info" && continue
            grep -q "Paired: yes" <<<"$info" && ${btctl} remove "$mac" >/dev/null # stale, key-less
            scan
            pair_up "$mac" listed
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
          # A phone on the Pi's Bluetooth network (a bnep port on pan0): no paging meanwhile. The
          # Pi 4's one radio serves Wi-Fi and Bluetooth; each attempt to reach a device that's off
          # takes it for seconds, and the phone's link dropped during them (round 8).
          phone_on=""
          if [ -n "$(ls /sys/class/net/pan0/brif 2>/dev/null)" ]; then phone_on=1; fi
          for mac in $(${btctl} devices Paired | awk '$1 == "Device" { print $2 }'); do
            info=$(${btctl} info "$mac" 2>&1)
            ${if config.services.pipewire.enable then ''
            is_input "$info" || listed "$mac" || continue
            '' else ''
            # No audio here (the unlock system): headphones would only fail ("Protocol not
            # available"); keyboards and mice only.
            is_input "$info" || continue
            ''}
            grep -q "Trusted: yes" <<<"$info" || ${btctl} trust "$mac"
            # Asleep/out of range: keyboards and mice reconnect by themselves when they wake;
            # nudge after a minute, then less and less often while it stays down (2, 4, ... 10 min),
            # and log only a real connection (bluetoothctl exits 0 even when the device is down,
            # which used to log "connected" every 20 s). (Was: every minute, forever.)
            if grep -q "Connected: yes" <<<"$info"; then wait_for[$mac]=60; continue; fi
            [ -z "$phone_on" ] || continue
            w=''${wait_for[$mac]:-60}
            if [ $(( SECONDS - ''${last_try[$mac]:--600} )) -ge "$w" ]; then
              last_try[$mac]=$SECONDS
              if ${btctl} --timeout 10 connect "$mac" 2>&1 | grep "Connection successful" >/dev/null; then
                echo "connected $mac"; wait_for[$mac]=60
              else
                w=$((w * 2)); [ "$w" -le 600 ] || w=600; wait_for[$mac]=$w
              fi
            fi
          done
          if [ -n "$scanner" ]; then sleep 3; else sleep 10; fi
        done
      '';
    };
  };
}
