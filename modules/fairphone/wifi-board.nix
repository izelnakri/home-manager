# The Fairphone 6's own Wi-Fi calibration (round 15). Its Wi-Fi (WCN6750, ath11k) asks for board
# data "variant=Fairphone_Gen_6"; linux-firmware has none, so it ran on generic RF data: weak on
# both bands and deaf on 5 GHz (every authentication timed out: "the password doesn't work").
# Measured side by side with the Pi, same spot: Moris_2.4GHz 59 -> 82 %, Moris_5GHz 19 -> 75 %,
# 5 GHz networks seen 1 -> 9; joined at 80 MHz, 585/468 Mbit/s (was 130 on 2.4 GHz).
#
# The data is Fairphone's (image/qca6750/bdwlan.elf on the modem partition, the same file Luma
# ships: github.com/SimplyLuma/luma/pull/326). Proprietary and per device: never in git or the
# Nix store. At boot, read-only from the phone's own modem_a, appended to a copy of
# linux-firmware's board-2.bin (pkgs/fairphone-fp6/ath11k-board-add.py), written where the
# kernel looks before the store (/lib/firmware/updates; an uncompressed file wins over the
# store's .zst). Wi-Fi is reloaded only when the file changed: from then on it's in place
# before the driver starts. Check: `make fp6-hwtest` (wifi-board, wifi-5ghz, wifi-link).
{ config, lib, pkgs, ... }:
let
  name = "bus=ahb,qmi-chip-id=1,qmi-board-id=255,variant=Fairphone_Gen_6";
  rel = "ath11k/WCN6750/hw1.0/board-2.bin";
  boardAdd = pkgs.writers.writePython3Bin "ath11k-board-add" { doCheck = false; }
    (builtins.readFile ../../pkgs/fairphone-fp6/ath11k-board-add.py);
in
{
  config = lib.mkIf (config.sos.fp6.enable && config.sos.fp6.hardware) {
    environment.systemPackages = [ boardAdd ];
    systemd.services.sos-fp6-wifi-board = {
      description = "The Fairphone 6's own Wi-Fi calibration (from its modem partition)";
      wantedBy = [ "multi-user.target" ];
      before = [ "NetworkManager.service" ];
      after = [ "local-fs.target" ];
      path = [ boardAdd pkgs.zstd pkgs.util-linux pkgs.kmod pkgs.coreutils pkgs.diffutils ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        PrivateTmp = true;
      };
      script = ''
        out=/lib/firmware/updates/${rel}
        src=$(readlink -f /run/current-system/firmware)/${rel}.zst
        part=$(readlink -f /dev/disk/by-partlabel/modem_a)
        [ -b "$part" ] || { echo "no modem_a partition: keeping the generic calibration"; exit 0; }
        w=$(mktemp -d); mkdir "$w/modem"
        # Read-only (never a write to the modem partition): one file out, unmounted at once.
        mount -o ro,noexec,nodev,nosuid "$part" "$w/modem"
        cp "$w/modem/image/qca6750/bdwlan.elf" "$w/" || true
        umount "$w/modem"
        [ -s "$w/bdwlan.elf" ] || { echo "no bdwlan.elf on modem_a: keeping the generic calibration"; exit 0; }
        zstd -dqf "$src" -o "$w/in.bin"
        ath11k-board-add add "$w/in.bin" "$w/board-2.bin" '${name}' "$w/bdwlan.elf"
        # The driver reads it when it starts. It must start again if the file is new, or if it
        # started before this system did: the phone reaches its main system by soft-reboot from
        # the unlock system, and the kernel's Wi-Fi driver carries over with the unlock phase's
        # generic data (round 15: "calibration in place", yet 5 GHz deaf after the restart). Once
        # per booted system (/run survives the soft-reboot; a deploy doesn't change it).
        mark=/run/sos-fp6-wifi-board; me=$(readlink -f /run/booted-system)
        reload=""
        if cmp -s "$w/board-2.bin" "$out"; then echo "calibration in place"
        else
          install -D -m644 "$w/board-2.bin" "$out"; reload=1
          echo "calibration written ($(ath11k-board-add list "$out" | grep -c Fairphone) Fairphone entry)"
        fi
        [ "$(cat "$mark" 2>/dev/null)" = "$me" ] || reload=1
        echo "$me" > "$mark"
        if [ -n "$reload" ] && lsmod | grep -q '^ath11k_ahb'; then
          modprobe -r ath11k_ahb && modprobe ath11k_ahb && echo "Wi-Fi reloaded with it"
        fi
      '';
    };
  };
}
