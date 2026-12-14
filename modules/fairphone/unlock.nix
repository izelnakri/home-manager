# The Fairphone's unlock system, as the Pi's (modules/raspberry-pi/encryption.nix): a small NixOS
# of its own, unencrypted, on Android's old `super` partition (9 GiB; Android can't start any
# more anyway, and Fairphone's factory image restores it). The bootloader starts it (boot_a); it
# asks for the disk password on the screen (a touch keypad drawn in the terminal, any keyboard
# too) or over SSH (`ssh -p 2222 unlock@172.16.42.1`, the USB cable; on Wi-Fi, its address), then
# shows the boot menu: every generation of the phone's system (UFS) and of the card's, with date
# and city, newest first, the one that starts by default marked, power off. The pick is handed
# over with systemd's soft-reboot (same kernel, no restart): the disk stays open in the kernel,
# so no key goes anywhere, and the main system starts within seconds.
#
#   sos.fp6.unlock.role = "unlock"   this system (flake: fairphone-6-plus-unlock)
#   sos.fp6.unlock.role = "main"     the phone's and the card's systems: the hand-over's other side
#                                    (modules/sos-unlock-main.nix); with `system` set (UFS), each
#                                    rebuild installs the unlock system built with it onto `super`
#                                    and flashes its boot image (the main system's own stays in
#                                    /boot/fp6/boot.img: unl0kr's prompt, the way back: sos-boot ufs)
#
# Automatic rollback, as on the Pi: a generation that twice didn't come up with its desktop (Phosh
# or Hyprland) within minutes is replaced by the last good one.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6.unlock;
  part = "/dev/disk/by-partlabel/super";
  # (flash = false: the main image only into /boot/fp6; the unlock image is flashed explicitly, SOS_FP6_FLASH=1)
  inherit (import ../../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = false; }) sos-fp6-install;

  sos-fp6-unlock = pkgs.writeShellApplication {
    name = "sos-fp6-unlock";
    runtimeInputs = with pkgs; [ coreutils util-linux cryptsetup gawk gnused gnugrep systemd findutils iproute2 networkmanager diffutils ];
    text = ''
      ufs=''${SOS_UNLOCK_UFS:-/dev/disk/by-partlabel/userdata}
      sd=''${SOS_UNLOCK_SD:-/dev/disk/by-partlabel/CRYPT_FP6_SD}
      mnt=/run/nextroot # what systemd's soft-reboot switches into
      peek=/run/sos-unlock-peek
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      # The keypad and the menu (shared with the Pi: modules/raspberry-pi/).
${builtins.readFile ../raspberry-pi/sos-keypad.bash}
${builtins.readFile ../raspberry-pi/sos-menu.bash}
      # What the Pi's prompt says too: the battery and time, where else the password can be typed
      # (the cable; Wi-Fi with its network's name and the address there), and whether it's online.
      # (Was: one line, the cable's command.)
      # (The Fairphone's battery is qcom-battmgr-bat, once the ADSP is up. Was: .../battery/, a
      # name it doesn't have: the battery never showed.)
      # bat=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null || true)
      # chg=$(cat /sys/class/power_supply/battery/status 2>/dev/null || true)
      psy=""; for p in /sys/class/power_supply/*bat*; do [ -e "$p" ] && { psy=$p; break; }; done
      bat=$(cat "$psy/capacity" 2>/dev/null || true)
      chg=$(cat "$psy/status" 2>/dev/null || true)
      notes=("$(date '+%a %d %b %H:%M')''${bat:+ · battery $bat%}''${chg:+ ($chg)}")
      # By name first: it works everywhere (Tailscale, its hotspot and Bluetooth answer it, the Pi
      # maps it over the cable); the addresses below, should a name not resolve (round 15).
      notes+=("Anywhere: ssh -p 2222 unlock@${config.networking.hostName}")
      notes+=("USB cable: ssh -p 2222 unlock@172.16.42.1")
      # Its own Wi-Fi network and Bluetooth (modules/fairphone/net.nix), as the Pi's prompt says.
      notes+=("Hotspot ${config.sos.hotspot.ssid or "izels-fp6-plus"} (password ${config.sos.hotspot.password or "izelnakri"}): ssh -p 2222 unlock@${lib.head (lib.splitString "/" (config.sos.hotspot.address or "10.42.6.1/24"))}")
      notes+=("Bluetooth ${config.sos.bluetooth.access.name or "izels-fp6-plus"} (pair, then): ssh -p 2222 unlock@${config.sos.bluetooth.access.network.address or "10.44.6.1"}")
      # (The Wi-Fi interface's own address: the first global one was the Bluetooth network's,
      # "Wi-Fi Moris_2.4GHz: unlock@10.44.6.1", round 15.)
      # addr=$(ip -4 -o addr show scope global 2>/dev/null | awk '{ split($4, a, "/"); if (a[1] != "172.16.42.1") { print a[1]; exit } }' || true)
      addr=$(ip -4 -o addr show dev wlan0 scope global 2>/dev/null | awk '{ split($4, a, "/"); print a[1]; exit }' || true)
      ssid=$(nmcli -t -f active,ssid dev wifi 2>/dev/null | awk -F: '$1 == "yes" { print $2; exit }' || true)
      if [ -n "$addr" ]; then notes+=("Wi-Fi''${ssid:+ $ssid}: ssh -p 2222 unlock@$addr")
      else notes+=("Wi-Fi: not connected (the networks saved on the phone come here after its first start)"); fi
      if ip route show default 2>/dev/null | grep -q .; then notes+=("Online"); else notes+=("Offline"); fi
      # The password is checked against the first of them that is encrypted: after a factory image
      # userdata exists but holds Android's data (or nothing), and the card's system starts.
      # (Was: first=$ufs; [ -b "$first" ] || first=$sd: every password "wrong" with UFS wiped.)
      first=$ufs; cryptsetup isLuks "$first" 2>/dev/null || first=$sd
      cryptsetup isLuks "$first" 2>/dev/null || { echo "  No encrypted system on this phone ($ufs, $sd)."; sleep 30; exit 1; }
      keypad_status="" pw=""
      for try in 1 2 3 4 5 6; do
        if [ -t 0 ] && [ -t 1 ]; then
          sos_keypad "izels-fp6-plus is encrypted" "''${notes[@]}"; pw=$keypad_value
        else
          IFS= read -r pw || exit 1
        fi
        printf '%s' "$pw" | cryptsetup open --test-passphrase --key-file=- "$first" && break
        keypad_status="Wrong password ($try of 6)"; [ -t 1 ] || echo "  $keypad_status"
        pw=""
        [ "$try" -lt 6 ] || { echo "  Too many tries; wait a minute."; sleep 60; exit 1; }
      done
      clear 2>/dev/null || true
      echo "  Unlocking..."
      # Every prompt waits for a password on its own; the first right one starts the system.
      mkdir -p /run/sos-unlock
      exec 9>/run/sos-unlock/lock
      flock -n 9 || { echo "  Another prompt is already starting the system."; flock 9; }

      opts=compress=zstd:1,noatime
      open() { # DEV MAPPER [--readonly]
        local ro=(); [ -z "''${3:-}" ] || ro=("$3")
        [ -e "/dev/mapper/$2" ] || printf '%s' "$pw" | cryptsetup open "''${ro[@]}" --allow-discards \
          --perf-no_read_workqueue --perf-no_write_workqueue --key-file=- "$1" "$2"
      }
      mountroot() { # MAPPER WHERE [ro]: its subvolumes as its fstab mounts them
        local o=$opts; [ -z "''${3:-}" ] || o="ro,$opts"
        mkdir -p "$2"; mount -o "subvol=@,$o" "/dev/mapper/$1" "$2"
        for s in nix:@nix home:@home .snapshots:@snapshots; do
          mkdir -p "$2/''${s%%:*}"; mount -o "subvol=''${s#*:},$o" "/dev/mapper/$1" "$2/''${s%%:*}"
        done
      }
      cleanup() { sync; umount -R "$mnt" 2>/dev/null || true; umount -R "$peek" 2>/dev/null || true
        for m in fp6-ufs fp6-sd fp6-sd-peek; do cryptsetup close "$m" 2>/dev/null || true; done; }
      # "<system>\t<number>\t<date>" per generation on the root at $1, newest first.
      gens() {
        local l n
        for l in "$1"/nix/var/nix/profiles/system-*-link; do
          [ -L "$l" ] || continue
          n=''${l##*/system-}; n=''${n%-link}
          printf '%s\t%s\t%s\n' "$(readlink "$l")" "$n" "$(date -d "@$(stat -c %Y "$l")" '+%Y-%m-%d %H:%M')"
        done | sort -t "$(printf '\t')" -k2,2nr
      }
      # Where generation $2 was made (the root at $1): its time zone's city.
      city() { local z; z=$(awk -F'\t' -v s="$2" '$1 == s { z = $2 } END { print z }' "$1/var/lib/sos-boot/places" 2>/dev/null || true); z=''${z##*/}; printf '%s' "''${z//_/ }"; }
      kver() { basename "$(dirname "$(readlink "$1/kernel" 2>/dev/null)")" | sed -E 's/^[0-9a-z]{32}-//'; }
      default_of() { local l; l=$(readlink "$1/nix/var/nix/profiles/system") || return 0; readlink "$1/nix/var/nix/profiles/$l"; }

      # The phone's system (UFS), open; the card's, peeked at (read-only) for its generations.
      have_ufs=""; have_sd=""
      if cryptsetup isLuks "$ufs" 2>/dev/null && open "$ufs" fp6-ufs; then mountroot fp6-ufs "$mnt"; have_ufs=1; fi
      if [ -b "$sd" ] && open "$sd" fp6-sd-peek --readonly 2>/dev/null; then
        if mountroot fp6-sd-peek "$peek" ro 2>/dev/null; then have_sd=1; else umount -R "$peek" 2>/dev/null || true; fi
      fi
      running=$(readlink /run/booted-system/kernel)

      # The rollback (as the Pi's): the default generation failed to come up twice → the last good one.
      decide() { # ROOT → system, count_try
        local root=$1 st=$1/var/lib/sos-boot good tries
        system=$(default_of "$root"); count_try=""
        good=$(cat "$st/good" 2>/dev/null || true)
        if [ -n "$system" ] && [ "$system" != "$good" ]; then
          tries=$(( $(awk -v s="$system" '$1 == s { print $2 }' "$st/tries" 2>/dev/null || echo 0) + 0 ))
          if [ "$tries" -ge 2 ] && [ -n "$good" ] && [ -x "$root$good/prepare-root" ]; then
            echo "  $(basename "$system") failed to start twice: back to the last good one."
            mkdir -p "$st"; echo "$system" > "$st/rolled-back"
            for l in "$root"/nix/var/nix/profiles/system-*-link; do
              [ "$(readlink "$l")" = "$good" ] && ln -sfn "''${l##*/}" "$root/nix/var/nix/profiles/system" && break
            done
            system=$good
          else
            count_try="$system $((tries + 1))"
          fi
        fi
      }
      where=ufs root=$mnt
      if [ -n "$have_ufs" ]; then decide "$mnt"; elif [ -n "$have_sd" ]; then where=sd root=$peek; decide "$peek"; fi
      marked_sys=''${system:-}

      # The menu: the phone's generations, the card's, power off.
      menu_timeout=''${SOS_UNLOCK_MENU_TIMEOUT:-${toString cfg.menuTimeout}}
      r_where=() r_sys=() items=() menu_info=() marked=0
      add() { # WHERE ROOT WHAT
        local s n d c info
        while IFS=$'\t' read -r s n d; do
          [ -n "$s" ] || continue
          c=$(city "$2" "$s")
          info="$3''${c:+ · $c} · $(kver "$2$s")"
          [ "$(readlink "$2$s/kernel" 2>/dev/null)" = "$running" ] || info="$info · another kernel"
          if [ "$1" = "$where" ] && [ "$s" = "$marked_sys" ]; then marked=''${#items[@]}; info="$info · starts by default"; fi
          [ "$s" != "$(cat "$2/var/lib/sos-boot/good" 2>/dev/null)" ] || info="$info · last good"
          r_where+=("$1") r_sys+=("$s") items+=("$4 $n · $d") menu_info+=("$info")
        done < <(gens "$2")
      }
      [ -z "$have_ufs" ] || add ufs "$mnt" "UFS (internal)" "UFS"
      [ -z "$have_sd" ] || add sd "$peek" "microSD card" "microSD"
      r_where+=(off) r_sys+=("") items+=("Power off") menu_info+=("the phone turns off; hold power to start it again")
      menu_back=0 menu_ctrl_c=$(( ''${#items[@]} - 1 ))
      [ -n "''${SSH_CONNECTION:-}''${1:-}" ] || menu_keypad=1 # (the screen: a touch screen; over SSH, a keyboard)
      if [ -t 0 ] && [ -t 1 ] && [ "$menu_timeout" -gt 0 ] && [ "''${#items[@]}" -gt 2 ]; then
        while :; do
          rc=0; sos_menu "izels-fp6-plus unlocked: start which one?" "$menu_timeout" "$marked" "''${items[@]}" || rc=$?
          [ "$rc" = 0 ] && break
          menu_timeout=0
        done
        i=$menu_picked
        case ''${r_where[$i]} in
          off) cleanup; echo "  Powering off."; [ -n "''${SOS_UNLOCK_DRY:-}" ] && exit 0; exec systemctl poweroff ;;
          *) [ "''${r_where[$i]}" = "$where" ] && [ "''${r_sys[$i]}" = "$marked_sys" ] || count_try=""
             where=''${r_where[$i]} system=''${r_sys[$i]} ;;
        esac
      fi
      [ -n "''${system:-}" ] || { echo "  No system on the disks."; cleanup; sleep 30; exit 1; }

      # The card's system picked: the phone's closed, the card's opened for real.
      umount -R "$peek" 2>/dev/null || true; cryptsetup close fp6-sd-peek 2>/dev/null || true
      if [ "$where" = sd ]; then
        umount -R "$mnt" 2>/dev/null || true; cryptsetup close fp6-ufs 2>/dev/null || true
        open "$sd" fp6-sd; mountroot fp6-sd "$mnt"
      fi
      st=$mnt/var/lib/sos-boot; mkdir -p "$st"
      [ -z "''${count_try:-}" ] || [ "''${count_try% *}" != "$system" ] || echo "$count_try" > "$st/tries"
      pw=""

      [ -x "$mnt$system/prepare-root" ] || { echo "  $(basename "$system") is not on the disk."; cleanup; sleep 10; exit 1; }
      # Built for another kernel: its drivers from this one (any generation on the disk built for it).
      mods=""
      if [ "$(readlink "$mnt$system/kernel")" != "$running" ]; then
        rel=$(uname -r)
        while IFS=$'\t' read -r s _ _; do
          [ "$(readlink "$mnt$s/kernel" 2>/dev/null)" = "$running" ] || continue
          m=$(readlink "$mnt$s/kernel-modules"); [ -d "$mnt$m/lib/modules/$rel" ] && { mods=$m; break; }
        done < <(gens "$mnt")
        if [ -n "$mods" ]; then echo "  Built for another kernel: on this one ($rel), its drivers from $mods."
        else echo "  $(basename "$system") is built for another kernel, and no generation on the disk has this one's drivers: starting it anyway."; fi
      fi
      echo "  Starting $(basename "$system")$( [ "$where" = sd ] && echo " · microSD card" || echo " · UFS (internal)" )$(c=$(city "$mnt" "$system"); [ -z "$c" ] || echo " · $c") · $(kver "$mnt$system")..."
      if [ -n "''${SOS_UNLOCK_DRY:-}" ]; then cleanup; exit 0; fi # (tests: up to here)

      # The hand-over (as the Pi's): its activation in a chroot of its root, then soft-reboot.
      chmod go+rx "$mnt/nix"
      if ! chroot --userspec=65534:65534 "$mnt" "$system/sw/bin/true"; then
        echo "  $(basename "$system") can't run as a normal user (permissions on the disk): not starting it."
        cleanup; sleep 10; exit 1
      fi
      mkdir -p "$mnt/run" && mount --bind /run "$mnt/run"
      IN_NIXOS_SYSTEMD_STAGE1=true chroot "$mnt" "$system/prepare-root" \
        || echo "  (Some of its activation failed, above; starting it anyway, as a normal boot does.)"
      if [ "$(readlink /run/current-system)" != "$system" ]; then
        echo "  Its activation didn't get far: restarting."; umount "$mnt/run" || true; cleanup
        exec systemctl reboot
      fi
      if [ -n "$mods" ]; then
        own="$mnt$(readlink "$mnt$system/kernel-modules")/lib/modules"
        [ "$own" = "$mnt$mods/lib/modules" ] || mount --bind "$mnt$mods/lib/modules" "$own"
      fi
      for m in dev sys proc; do umount -R "$mnt/$m" 2>/dev/null || true; done
      touch /run/sos-unlock/handed-over /run/sos-unlock/devices
      # Tailscale (modules/sos-unlock-tailscale.nix): one machine on the tailnet at a time, and a
      # key the unlock system renewed goes back to the main system.
      systemctl stop tailscaled.service 2>/dev/null || true
      tsf=/var/lib/tailscale/tailscaled.state
      if [ -s "$tsf" ] && [ "$tsf" -nt "$mnt$tsf" ] && ! cmp -s "$tsf" "$mnt$tsf"; then install -D -m 600 "$tsf" "$mnt$tsf"; fi
      # Unlocked here, on the phone's own screen: Phosh starts unlocked this once (the password was
      # just typed; a second one at Phosh's lock screen asked for nothing new). From SSH, or Phosh
      # starting again later (a crash, sos-session): locked as always. (sessions.nix reads it.)
      if [ -z "''${SSH_CONNECTION:-}" ]; then echo GDMSESSION=phosh > /run/sos-unlock/phosh-unlocked.env; fi
      # This start's log onto the disk (the unlock system's journal is in RAM): the last 10.
      ( umask 077; d="$mnt/var/log/sos-unlock"; mkdir -p "$d" &&
        journalctl -b -o short-monotonic --no-pager > "$d/$(date +%Y-%m-%d_%H%M%S).log" 2>&1 &&
        find "$d" -maxdepth 1 -name "*.log" -printf "%T@ %p\n" | sort -rn | tail -n +11 | cut -d" " -f2- | xargs -r rm -f; sync ) || true
      if [ -n "''${1:-}" ]; then
        read -r _ _ a _ <<<"$1"
        echo "  The connection ends now. In about a minute: ssh izelnakri@''${a:-172.16.42.1}"
      fi
      # (--check-inhibitors=no: from a terminal (the screen's) systemctl refuses while other
      # sessions are logged in, and exited 1: the first hand-over on the phone stopped right here,
      # half done, and the screen's prompt restarted every 2 s (round 13b). Failing anyway: a full
      # restart, never a half-handed-over system.)
      # Straight to systemd itself (PID 1), not through logind: with systemd 262, logind refuses
      # root's --check-inhibitors=no without polkit, which the unlock system doesn't run ("Call to
      # Reboot failed: Access denied", the sos-unlock VM test, round 14): the full restart below
      # every time, likely generation 10's hang too. Units still stop in order; no inhibitors asked.
      # (Was: systemctl soft-reboot --check-inhibitors=no || { echo "  The hand-over failed: restarting."; sleep 2; exec systemctl reboot --check-inhibitors=no --force; })
      systemctl start soft-reboot.target --job-mode=replace-irreversibly --no-block || { echo "  The hand-over failed: restarting."; sleep 2; exec systemctl reboot --check-inhibitors=no --force; }
    '';
  };

  # The login shell of `unlock` (SSH, the screen's kiosk): the prompt.
  unlock-shell = pkgs.writeShellScriptBin "sos-unlock-shell" ''
    case "''${SSH_ORIGINAL_COMMAND:-}" in
      mosh-server*)
        exec ${pkgs.mosh}/bin/mosh-server new -s -l LANG=en_US.UTF-8 -- \
          /run/wrappers/bin/sudo ${lib.getExe sos-fp6-unlock} "''${SSH_CONNECTION:-}" ;;
    esac
    exec /run/wrappers/bin/sudo ${lib.getExe sos-fp6-unlock} "''${SSH_CONNECTION:-}"
  '' // { shellPath = "/bin/sos-unlock-shell"; };

  # Main (UFS) role: the unlock system built with it onto `super`, and its boot image into boot_a.
  sos-fp6-unlock-install = pkgs.writeShellApplication {
    name = "sos-fp6-unlock-install";
    runtimeInputs = with pkgs; [ coreutils gawk util-linux e2fsprogs config.system.build.nixos-install nixos-enter config.nix.package sos-fp6-install ];
    text = ''
      unlock=$1
      # (In nixos-install's chroot: it installs this one itself; nothing to do from there.)
      if [ "$(stat -c %d:%i /)" != "$(stat -c %d:%i /proc/1/root/.)" ]; then exit 0; fi
      [ -b ${part} ] || { echo "sos-fp6-unlock-install: no ${part}" >&2; exit 0; }
      if [ "$(blkid -o value -s LABEL ${part} 2>/dev/null)" != FP6_UNLOCK ]; then
        echo "sos-fp6-unlock-install: ${part} isn't the unlock system's yet (sos-fp6-storage unlock-format): skipped" >&2; exit 0
      fi
      mnt=/run/sos-fp6-unlock-install
      mkdir -p "$mnt"; mount ${part} "$mnt"
      trap 'umount -R "$mnt" 2>/dev/null || true' EXIT
      if [ "$(readlink -f "$mnt/nix/var/nix/profiles/system")" != "$unlock" ]; then
        echo "The unlock system, the same build ($(basename "$unlock"))..."
        nixos-enter --root "$mnt" -c 'nix-env -p /nix/var/nix/profiles/system --delete-generations +2 >/dev/null; nix-store --gc >/dev/null' 2>&1 | tail -2 || true
        nixos-install --root "$mnt" --system "$unlock" --no-root-passwd --no-channel-copy
      else
        echo "The unlock system is up to date ($(basename "$unlock"))."
      fi
      # Its boot image (written by its own install, in its root) into the running slot.
      img=$mnt/boot/fp6/boot.img
      [ -s "$img" ] || { echo "sos-fp6-unlock-install: no $img" >&2; exit 1; }
      SOS_FP6_DIR=/run/sos-fp6-unlock-img SOS_FP6_FLASH=1 sos-fp6-install --image "$img"
      df -h "$mnt" | awk 'NR == 2 { print "  unlock partition: " $3 " of " $2 " used" }'
    '';
  };
in
{
  imports = [ ../sos-unlock-main.nix ../sos-unlock-tailscale.nix ];
  options.sos.fp6.unlock = {
    role = lib.mkOption {
      type = lib.types.enum [ "none" "main" "unlock" ];
      default = "none";
      description = "none: unl0kr in the initrd asks (the main system alone). main/unlock: see above.";
    };
    system = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "main: the unlock system built with it (flake.nix); installed and flashed at each rebuild.";
    };
    kernel = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "main: the unlock system's kernel, which must be this one (the hand-over keeps it).";
    };
    menuTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 40;
      description = "Seconds the boot menu counts before the marked generation starts (any touch stops it). 0: no menu.";
    };
  };

  config = lib.mkMerge [
    { system.build.sosFp6Unlock = sos-fp6-unlock; } # (tests/fp6-storage.nix runs it on virtual disks)
    # Tailscale in the unlock phase, as izels-fp6-plus itself (modules/sos-unlock-tailscale.nix):
    # the main system keeps its identity copied onto super, the unlock system runs it.
    (lib.mkIf (cfg.role != "none") {
      sos.unlockTailscale = {
        enable = true;
        isUnlock = cfg.role == "unlock";
        partition = lib.mkIf (cfg.role == "main") "/dev/disk/by-partlabel/super";
      };
    })
    (lib.mkIf (cfg.role == "main") {
      sos.unlockMain = {
        enable = true;
        desktop = "phosh|Hyprland";
        unlockPartition = part;
      };
      assertions = [{
        assertion = cfg.kernel == null || cfg.kernel == config.boot.kernelPackages.kernel;
        message = "sos.fp6.unlock: the unlock system's kernel differs from this one; the hand-over keeps the unlock system's.";
      }];
    })
    (lib.mkIf (cfg.role == "main" && cfg.system != null) {
      # Its own image still into /boot/fp6 (unl0kr's prompt: sos-boot ufs makes it the one again),
      # not into boot_a: the unlock system's goes there.
      sos.fp6.flashOnRebuild = lib.mkForce false;
      system.build.installBootLoader = lib.mkForce (pkgs.writeShellScript "install-fp6-and-unlock" ''
        set -e
        ${lib.getExe sos-fp6-install} "$@"
        ${lib.getExe sos-fp6-unlock-install} ${cfg.system}
      '');
    })

    (lib.mkIf (cfg.role == "unlock") {
      sos.fp6.flashOnRebuild = false; # (main's install flashes this one's image)
      fileSystems."/" = { device = part; fsType = "ext4"; options = [ "noatime" ]; };
      environment.systemPackages = [ sos-fp6-unlock ];
      # Who asks: user `unlock`, whose shell is the prompt; over SSH (port 2222) without a login
      # password (the disk password is the check). Everyone else with a key only.
      users.users.unlock = { isNormalUser = true; shell = unlock-shell; hashedPassword = ""; extraGroups = [ "video" "input" ]; };
      security.sudo.extraRules = [ { users = [ "unlock" ]; commands = [ { command = lib.getExe sos-fp6-unlock; options = [ "NOPASSWD" ]; } ]; } ];
      services.openssh = {
        enable = true;
        ports = [ 2222 ];
        hostKeys = [ { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; } ];
        settings.PermitRootLogin = "no";
        extraConfig = ''
          Match User unlock
            PasswordAuthentication yes
            PermitEmptyPasswords yes
            ForceCommand ${lib.getExe unlock-shell}
          Match User *,!unlock
            AuthenticationMethods publickey
        '';
      };
      security.pam.services.sshd.allowNullPassword = true;
      networking.firewall.allowedTCPPorts = [ 2222 ];
      # The screen: the prompt full-screen (cage + foot, as on the Pi: modules/raspberry-pi/kiosk.nix).
      systemd.services.sos-unlock-screen = {
        description = "Disk password prompt on the screen";
        unitConfig.StartLimitIntervalSec = 0;
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-user-sessions.service" "systemd-logind.service" ];
        wants = [ "systemd-logind.service" ];
        environment = { XDG_SESSION_CLASS = "greeter"; XDG_SESSION_TYPE = "wayland"; };
        serviceConfig = {
          Restart = "always";
          RestartSec = 2;
          User = "unlock";
          # fitColumns 39: the width the keypad's grid fills edge to edge with every label centred
          # (sos-keypad.bash); the font size follows the screen (the Fairphone: 35; 30 gave 46
          # columns, 7 cells of margin). fontSize: a screen not phone-shaped. Was: fontSize = 30.
          ExecStart = "${import ../raspberry-pi/kiosk.nix { inherit pkgs; } { name = "sos-unlock-screen"; fontSize = 30; fitColumns = 39; displayLinkWait = 0; acceptUnknown = true; phonePad = true; }}/bin/sos-unlock-screen ${lib.getExe unlock-shell}";
          PAMName = "login";
          TTYPath = "/dev/tty1";
          TTYReset = "yes";
          TTYVHangup = "yes";
        };
      };
      systemd.services."getty@tty1".enable = false;
      systemd.services."autovt@tty1".enable = false;
      # The kernel panics → restart (the rollback counts it), as on the Pi.
      boot.kernelParams = [ "panic=10" ];
    })
  ];
}
