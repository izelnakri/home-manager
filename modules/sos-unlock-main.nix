# The main system's side of an unlock system's hand-over (systemd's soft-reboot from a small
# system that asked for the disk password, on the same kernel): what the main system does after
# it, on any machine. The Fairphone's (modules/fairphone/unlock.nix) uses it; the Pi's is the
# same code in modules/raspberry-pi/encryption.nix, which moves here next (round 13b: the phone
# first, so the Pi's slow boot tests run once, for the move itself).
#
#   - what the unlock system's accounts left in RAM goes (sos-unlock-leftovers)
#   - every device added again, as at a cold boot, and the services they want (sos-unlock-devices)
#   - 2 minutes after the desktop came up, this generation is good (sos-boot-good): the unlock
#     system goes back to the last good one after two starts that weren't
#   - where each generation was made (its time zone's city, for the menu): STATE/places
#   - the saved Wi-Fi networks onto the unlock system's partition (sos-unlock-wifi), so it's
#     online (SSH unlock) before the disk is open
#   - `sos-unlock-log`: the unlock system's log of a start (it saves it just before the hand-over)
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.unlockMain;
in
{
  options.sos.unlockMain = {
    enable = lib.mkEnableOption "the main system's side of the unlock system's hand-over";
    state = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sos-boot";
      description = "good / tries / rolled-back / places: what the unlock system reads.";
    };
    desktop = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "phosh|Hyprland";
      description = ''
        Process names (an extended regex alternation): "good" also means one of them ran within
        5 minutes (with a GPU: /dev/dri/renderD128). null: up is good.
      '';
    };
    unlockPartition = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The unlock system's partition (its saved Wi-Fi networks are kept up to date). null: none.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "sos-unlock-log" ''
        # The unlock system's log of the newest start (or of `sos-unlock-log N`: N starts ago).
        f=$(sudo ls -1t /var/log/sos-unlock/*.log 2>/dev/null | sed -n "$(( ''${1:-0} + 1 ))p")
        [ -n "$f" ] || { echo "no saved unlock logs yet (/var/log/sos-unlock)"; exit 1; }
        echo "== $f"; sudo cat "$f"
      '')
    ];
    # /nix readable by all (the unlock system checks it too).
    system.activationScripts.sos-nix-mode = lib.stringAfter [ "specialfs" ] ''
      chmod go+rx /nix 2>/dev/null || true
    '';
    # Where this generation was made: "<system>\t<time zone>", once (the zone is set at runtime by
    # tzupdate, so a generation keeps the city it was installed in). Generations no longer on the
    # disk go.
    system.activationScripts.sos-places = lib.stringAfter [ "etc" ] ''
      mkdir -p ${cfg.state}; f=${cfg.state}/places; touch "$f"
      zone=$(readlink /etc/localtime 2>/dev/null | ${pkgs.gnused}/bin/sed 's|.*/zoneinfo/||' || true); [ -n "$zone" ] || zone=UTC
      ${pkgs.gawk}/bin/awk -F'\t' -v s="$systemConfig" '$1 == s { f = 1 } END { exit !f }' "$f" || printf '%s\t%s\n' "$systemConfig" "$zone" >> "$f"
      ${pkgs.gawk}/bin/awk -F'\t' '{ if (system("test -e " $1) == 0) print }' "$f" > "$f.new" && mv "$f.new" "$f"
    '';

    systemd.services.sos-unlock-leftovers = {
      description = "Remove what the unlock system's accounts left in RAM";
      wantedBy = [ "sysinit.target" ];
      before = [ "sysinit.target" "systemd-tmpfiles-setup.service" "systemd-journald.service" ];
      unitConfig = { DefaultDependencies = false; ConditionPathExists = "/run/sos-unlock/handed-over"; };
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ pkgs.coreutils pkgs.findutils ];
      script = ''
        find /dev/shm /dev/mqueue -mindepth 1 -delete 2>/dev/null || true
        rm -rf /run/user/*
        find /run -xdev -mindepth 1 \( -path /run/systemd -o -path /run/credentials -o -path /run/udev \) -prune \
          -o ! -uid 0 -prune -exec rm -rf {} + 2>/dev/null || true
        rm -f /run/sos-unlock/handed-over
        echo "the unlock system's leftovers in RAM removed"
      '';
    };

    systemd.services.sos-unlock-devices = {
      description = "Devices as at a cold boot: udev's coldplug and their services (after the hand-over)";
      wantedBy = [ "sysinit.target" ];
      after = [ "systemd-udevd.service" "systemd-udev-trigger.service" "sos-unlock-leftovers.service" ];
      before = [ "sysinit.target" "display-manager.service" "systemd-user-sessions.service" ];
      unitConfig = { DefaultDependencies = false; ConditionPathExists = "/run/sos-unlock/devices"; };
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ config.systemd.package pkgs.gawk pkgs.coreutils ];
      script = ''
        rm -f /run/sos-unlock/devices
        udevadm trigger --type=subsystems --action=add
        udevadm trigger --type=devices --action=add
        udevadm settle --timeout=60 || true
        echo "devices added again (this system's rules, owners and groups)"
        udevadm info --export-db | awk '
          function out() { if (p != "" && tagged && ready && wants != "") print p "\t" wants }
          /^P: / { out(); p = substr($0, 4); wants = ""; tagged = 0; ready = 1; next }
          /^[GQ]: systemd$/ || /^E: (CURRENT_)?TAGS=.*:systemd:/ { tagged = 1 }
          /^E: SYSTEMD_READY=0$/ { ready = 0 }
          /^E: SYSTEMD_WANTS=/ { wants = substr($0, length("E: SYSTEMD_WANTS=") + 1) }
          END { out() }' |
          while IFS=$'\t' read -r path wants; do
            for unit in $wants; do
              case "$unit" in *@.*) unit=$(systemd-escape --template="$unit" --path "/sys$path") ;; esac
              echo "$unit"
            done
          done | sort -u | while read -r unit; do
            if systemctl start --no-block -- "$unit"; then echo "started $unit"; else echo "could not start $unit"; fi
          done
      '';
    };

    systemd.timers.sos-boot-good = {
      wantedBy = [ "multi-user.target" ];
      timerConfig.OnActiveSec = "2min";
    };
    systemd.services.sos-boot-good = {
      description = "Mark this generation as booting fine (automatic rollback)";
      serviceConfig.Type = "oneshot";
      path = [ pkgs.coreutils pkgs.procps ];
      script = ''
        mkdir -p ${cfg.state}
        ${lib.optionalString (cfg.desktop != null) ''
          if [ -e /dev/dri/renderD128 ]; then
            up=""
            for _ in $(seq 1 10); do
              if pgrep -f '(^|/)\.?(${cfg.desktop})(-wrapped)?( |$)' >/dev/null; then up=1; break; fi
              sleep 30
            done
            if [ -z "$up" ]; then
              echo "$(basename "$(readlink -f /run/booted-system)") started without its desktop: not marked good"
              exit 0
            fi
          fi
        ''}
        readlink -f /run/booted-system > ${cfg.state}/good
        rm -f ${cfg.state}/tries
        if [ -e ${cfg.state}/rolled-back ]; then
          echo "rolled back from $(basename "$(cat ${cfg.state}/rolled-back)")"
          rm -f ${cfg.state}/rolled-back
        fi
      '';
    };

    systemd.services.sos-unlock-wifi = lib.mkIf (cfg.unlockPartition != null) {
      description = "Saved Wi-Fi networks for the unlock system";
      wantedBy = [ "multi-user.target" ];
      after = [ "NetworkManager.service" ];
      path = with pkgs; [ coreutils util-linux gnugrep diffutils ];
      serviceConfig.Type = "oneshot";
      script = ''
        part=${cfg.unlockPartition}
        [ -b "$part" ] || { echo "no $part: nothing to do"; exit 0; }
        blkid -o value -s TYPE "$part" | grep -qx ext4 || { echo "$part isn't the unlock system's (no ext4): nothing to do"; exit 0; }
        src=/etc/NetworkManager/system-connections
        mnt=/run/sos-unlock-wifi
        mkdir -p "$mnt"
        mount -o noatime "$part" "$mnt"
        trap 'umount "$mnt"; rmdir "$mnt"' EXIT
        dst=$mnt$src
        mkdir -p "$dst"; chmod 700 "$dst"
        client() { grep -qx 'type=wifi' "$1" && ! grep -qx 'mode=ap' "$1"; }
        n=0
        for f in "$src"/*.nmconnection; do
          [ -e "$f" ] && client "$f" || continue
          cmp -s "$f" "$dst/''${f##*/}" || { install -m 600 "$f" "$dst/"; n=$((n + 1)); }
        done
        for f in "$dst"/*.nmconnection; do
          [ -e "$f" ] && client "$f" && [ ! -e "$src/''${f##*/}" ] || continue
          rm -f "$f"; echo "removed ''${f##*/} (forgotten here)"
        done
        echo "Wi-Fi networks for the unlock system: $n updated, $(ls "$dst" | wc -l) there"
      '';
    };
    systemd.paths.sos-unlock-wifi = lib.mkIf (cfg.unlockPartition != null) {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/etc/NetworkManager/system-connections";
    };
  };
}
