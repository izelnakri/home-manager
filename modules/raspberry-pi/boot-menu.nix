# The boot menu on every screen, DisplayLink too: which generation, Hyprland or GNOME, or
# another disk (the encrypted USB drive while the SD card is in, and the other way round).
#
#   pi4.bootMenu.enable = true;   (on in the default image)
#
# U-Boot's own menu (HDMI + serial only: DisplayLink is a USB screen that works once Linux's
# driver runs) stays. This one comes up right after, before the desktop, on the DisplayLink screen
# when one is connected, else on HDMI:
#
#   > 7  Hyprland   2026-12-04 10:12   running
#     7  GNOME      2026-12-04 10:12
#     6  Hyprland   2026-12-02 18:40
#     ...
#   sda  USB drive (encrypted)
#
# Up/Down + Enter, its number, or a tap (sos-menu.bash: the unlock prompt's menu too), or after 15 s (any
# key stops the count) the running one starts as usual.
# (Was 5 s: a DisplayLink screen lights up a few seconds after the menu starts, which left 2-3 s
#  to read it, and none to reach it over SSH. Then 60 s: the desktop waited a minute at every
#  boot. The count starts once the menu is on the screen, so 15 s are all for reading it; SSH is
#  up by then, and a choice for the next boot works any time: `pi4-boot use`, `pi4-boot gnome`.)
# Picking another reboots into it:
#   - an older generation stays the default until the next nixos-rebuild (a bad one is left
#     behind for good: what `nixos-rebuild --rollback` does);
#   - GNOME (with Breezy, the XR desktop) is for that boot only; the next one is Hyprland again;
#   - a disk: its own system starts right away (kexec, no firmware reboot), its U-Boot menu's
#     default entry. An encrypted one asks for its password (encryption.nix). This once only: the
#     Pi's firmware still starts the SD card first (EEPROM BOOT_ORDER=0xf41) at the next power-on.
#     Only where Linux can stop its CPUs for kexec (PSCI): the Pi 4's firmware starts them with
#     spin-table, so on it the disk is listed with how to start it instead ("power off, SD card
#     out, power on"), not picked. (TF-A as the firmware's armstub would give PSCI.)
# No screen: no menu, no delay. The same menu over SSH (hotspot, Bluetooth, anywhere):
# `pi4-boot menu`; while it's open the screen's count waits, and what's picked there ends the
# screen's menu too. `pi4-boot` lists it all; `pi4-boot disk /dev/sda` starts a disk.
#
# Writes the DEFAULT line of /boot/extlinux/extlinux.conf (which its own header suggests for
# this), the one U-Boot boots. The menu itself runs unprivileged (its own user, a kiosk: cage +
# foot); only `pi4-boot` (root) touches /boot.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.bootMenu;

  pi4-boot = pkgs.writeShellApplication {
    name = "pi4-boot";
    runtimeInputs = with pkgs; [ coreutils gawk gnused gnugrep systemd util-linux kexec-tools (pkgs.callPackage ./sos-boot-disk.nix { }) ];
    text = ''
      # pi4-boot                       the boot entries and what boots next
      # pi4-boot menu                  the boot menu here (over SSH: the screen's count waits)
      # pi4-boot use N [gnome]         generation N from now on (and reboot)
      # pi4-boot gnome | hyprland      the running generation as GNOME / Hyprland (reboot)
      # pi4-boot disk /dev/sda         another disk's system, now (kexec)
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      conf=${cfg.extlinuxConf}
      if [ ! -e "$conf" ]; then echo "no $conf (not booted by U-Boot's extlinux menu)" >&2; exit 0; fi

      # One line per entry, newest first: label, generation, desktop, date, marks (running/next);
      # then the other disks: disk:/dev/X, X, what it is, " " (no date: tabs are IFS whitespace,
      # an empty field would vanish in `read`), info when it can only be started by hand.
      entries() {
        # (the date with where it was made: its city, from sos-places next to the menu, if any)
        awk -v booted="$(readlink -f /run/booted-system)" -v places="$(dirname "$(dirname "$conf")")/sos-places" '
          BEGIN { while ((getline line < places) > 0) { split(line, a, "\t"); z = a[2]; sub(/.*\//, "", z); gsub(/_/, " ", z); city[a[1]] = z } }
          /^DEFAULT / { def = $2 }
          /^LABEL / { label = $2 }
          /^  MENU LABEL / && match($0, /\(([0-9-]+ [0-9:]+)/) { date[label] = substr($0, RSTART + 1, 16) }
          /^  APPEND / {
            for (i = 2; i <= NF; i++) if ($i ~ /^init=/) { p = substr($i, 6); sub(/\/init$/, "", p); path[label] = p }
            if (label != "nixos-default") order[n++] = label
          }
          END {
            if (def == "nixos-default") for (i = 0; i < n; i++) if (path[order[i]] == path[def]) { def = order[i]; break }
            for (i = 0; i < n; i++) if (path[order[i]] == booted) { run = order[i]; break }
            for (i = 0; i < n; i++) {
              l = order[i]; split(l, part, "-")  # nixos-7-default, nixos-7-gnome
              desktop = part[3] == "default" ? "Hyprland" : part[3] == "gnome" ? "GNOME" : part[3]
              marks = (l == run ? "running" : "") (l == def ? (l == run ? ",next" : "next") : "")
              printf "%s\t%s\t%s\t%s\t%s\n", l, part[2], desktop, date[l] (city[path[l]] != "" ? " · " city[path[l]] : ""), marks
            }
          }' "$conf"
        disks | while IFS=$'\t' read -r disk what; do
          if can_kexec; then
            printf 'disk:%s\t%s\t%s\t \t\n' "$disk" "''${disk##*/}" "$what"
          else # (no kexec: a restart from it, once, if U-Boot can: sos-boot-disk; else how instead)
            how=$(sos-boot-disk list | awk -F'\t' -v d="$disk" '$1 == d { print $3 }')
            # (Was, before sos-boot-disk:
            #    case $what in USB*) how="power off, SD card out, power on" ;; *) how="reboot: the Pi starts the SD card first" ;; esac)
            if [ "$how" = ok ]; then
              printf 'disk:%s\t%s\t%s: restart from it\t \t\n' "$disk" "''${disk##*/}" "$what"
            else
              printf 'disk:%s\t%s\t%s\t \tinfo\n' "$disk" "''${disk##*/}" "$what: ''${how:-power off, take this disk out, power on}"
            fi
          fi
        done
      }

      # kexec needs CPUs Linux can stop: PSCI, or only one started. The Pi's firmware starts them
      # with spin-table, so a 4-CPU system here can't (the unlock system runs on one, encryption.nix).
      can_kexec() {
        [ "$(nproc --all)" -le 1 ] || ! grep -qs spin-table /proc/device-tree/cpus/cpu@*/enable-method
      }

      # The other disks this Pi can start: any with a FIRMWARE* FAT (sos.disk, the images), but the
      # one this system booted from. One line each: device, what it is.
      disks() {
        local src here
        src=$(findmnt -nvo SOURCE -T "$(dirname "$conf")" | head -1)
        here=$(lsblk -dnpo PKNAME "$src" 2>/dev/null || true)
        [ -n "$here" ] || here=$src
        lsblk -Pnpo NAME,LABEL,PKNAME \
          | sed -n -E 's/^NAME="([^"]*)" LABEL="FIRMWARE[^"]*" PKNAME="([^"]*)"$/\1 \2/p' \
          | while read -r part parent; do
              disk=''${parent:-$part}
              [ "$disk" != "$here" ] || continue
              case $(lsblk -dno TRAN "$disk") in
                usb) what="USB drive" ;;
                mmc) what="SD card" ;;
                *) what="disk" ;;
              esac
              ! lsblk -lno LABEL "$disk" | grep -q '^CRYPT_' || what="$what (encrypted)"
              printf '%s\t%s\n' "$disk" "$what"
            done
      }

      # Another disk's system, now: its U-Boot menu's default entry, with kexec (as the unlock
      # system starts the main one, encryption.nix).
      boot_disk() {
        local disk=$1 part m c def="" kernel initrd append
        disks | cut -f1 | grep -qxF "$disk" || { echo "$disk: not another disk to start (pi4-boot lists them)" >&2; exit 1; }
        if ! can_kexec; then
          # No kexec here (spin-table CPUs): the next start from it, once (U-Boot), and a restart.
          sos-boot-disk next "$disk" || exit 1
          [ -z "''${PI4_BOOT_NO_KEXEC:-}" ] || exit 0 # (tests)
          systemctl reboot; exit 0
        fi
        # (Was: refused, with how to start it by hand instead.)
        # can_kexec || { echo "$disk: this system can't hand over (its CPUs were started with spin-table: no kexec). $(entries | awk -F'\t' -v d="disk:$disk" '$1 == d { sub(/^[^:]*: /, "", $3); print "Instead: " $3 "." }')" >&2; exit 1; }
        part=$(lsblk -Pnpo NAME,LABEL "$disk" | sed -n -E 's/^NAME="([^"]*)" LABEL="FIRMWARE.*/\1/p' | head -1)
        m=$(mktemp -d /run/pi4-boot-disk.XXXXXX)
        mount -o ro "$part" "$m"
        c=$m/extlinux/extlinux.conf
        field() { awk -v l="$1" -v k="$2" '/^LABEL / { cur = $2 } cur == l && $1 == k { $1 = ""; sub(/^ /, ""); print; exit }' "$c"; }
        if [ -s "$c" ]; then
          def=$(awk '/^DEFAULT / { print $2; exit }' "$c")
          kernel=$m/extlinux/$(field "$def" LINUX)
          initrd=$m/extlinux/$(field "$def" INITRD)
          append=$(field "$def" APPEND)
          echo "Starting $disk ($def)..."
          kexec -l "$kernel" --initrd="$initrd" --append="$append" || def=""
        fi
        umount "$m"; rmdir "$m"
        [ -n "$def" ] || { echo "$disk: nothing to start (extlinux/extlinux.conf on $part)" >&2; exit 1; }
        [ -z "''${PI4_BOOT_NO_KEXEC:-}" ] || exit 0 # (tests)
        systemctl kexec
      }

      set_default() {
        grep -qx "LABEL $1" "$conf" || { echo "no boot entry $1" >&2; exit 1; }
        sed "s/^DEFAULT .*/DEFAULT $1/" "$conf" > "$conf.tmp" && mv "$conf.tmp" "$conf" && sync
      }

      # The label whose kernel + system are the same as $1's, as nixos-default if it's that one.
      plain() {
        awk -v want="$1" '
          /^LABEL / { label = $2 }
          /^  APPEND / { path[label] = $0 }
          END { print (path[want] == path["nixos-default"] ? "nixos-default" : want) }' "$conf"
      }

      reboot_into() {
        set_default "$1"
        echo "Rebooting into $1."
        systemctl reboot
      }

      # A menu choice: a boot entry or a disk.
      apply() {
        case $1 in
          disk:*) boot_disk "''${1#disk:}" ;;
          *) reboot_into "$(plain "$1")" ;;
        esac
      }

      # The menu here (over SSH). While the screen's menu runs, this one shares its directory: the
      # screen's count waits for it, and its choice (or Enter on the running one) ends that menu,
      # which applies it.
      menu() {
        local dir=/run/pi4-boot-menu choice
        # (a oneshot: "activating" while it runs, never "active")
        if [ "$(systemctl show -p ActiveState --value pi4-boot-menu)" = activating ] && [ -s "$dir/entries" ]; then
          touch "$dir/hold"; chmod 644 "$dir/hold"
          flock "$dir/hold" ${menu-ui}/bin/pi4-boot-menu-ui "$dir" 0 ssh || true
          exit 0
        fi
        dir=$(mktemp -d /run/pi4-boot-menu-ssh.XXXXXX)
        entries > "$dir/entries"
        ${menu-ui}/bin/pi4-boot-menu-ui "$dir" 0 ssh || true
        choice=$(cat "$dir/choice" 2>/dev/null || true)
        rm -rf "$dir"
        [ -z "$choice" ] || apply "$choice"
      }

      case "''${1:-list}" in
        list)
          printf '%-4s %-9s %-17s %s\n' "" "" "built" ""
          entries | while IFS=$'\t' read -r label gen desktop date marks; do
            case $label:$marks in
              disk:*:info) printf '%-4s %s\n' "$gen" "$desktop"; continue ;;
              disk:*) printf '%-4s %s: pi4-boot disk %s\n' "$gen" "$desktop" "''${label#disk:}"; continue ;;
            esac
            printf '%-4s %-9s %-17s %s\n' "$gen" "$desktop" "$date" "''${marks//,/, }"
          done
          echo "pi4-boot use N [gnome]: generation N from now on; pi4-boot gnome: GNOME this once;"
          echo "pi4-boot menu: the boot menu here (the screen's count waits for it)."
          ;;
        menu) menu ;;
        use)
          gen=''${2:?usage: pi4-boot use N [gnome]}
          reboot_into "$(plain "nixos-$gen-''${3:-default}")" ;;
        gnome | hyprland)
          run=$(entries | awk -F'\t' '$5 ~ /running/ { split($1, p, "-"); print p[2] }')
          [ "$1" = gnome ] && kind=gnome || kind=default
          reboot_into "$(plain "nixos-$run-$kind")" ;;
        disk) boot_disk "''${2:?usage: pi4-boot disk /dev/X}" ;;
        # The boot menu's own steps (run by its service).
        entries) entries ;;
        apply)
          # $2: the entry the menu returned (none: start the running one).
          [ -s "$2" ] || exit 0
          if [ "$(cat "$2")" = poweroff ]; then exec systemctl poweroff; fi
          apply "$(cat "$2")" ;;
        once)
          # GNOME is for one boot: point DEFAULT back at the same generation's Hyprland.
          def=$(sed -n 's/^DEFAULT //p' "$conf")
          case "$def" in
            nixos-default | nixos-*-default) ;;
            nixos-*-*) set_default "$(plain "''${def%-*}-default")"; echo "next boot: ''${def%-*}-default (GNOME was for this boot)" ;;
          esac ;;
        *) echo "usage: pi4-boot [list] | menu | use N [gnome] | gnome | hyprland | disk /dev/X" >&2; exit 2 ;;
      esac
    '';
  };

  # The menu: what the user sees and types into (unprivileged on the screen; prints its choice to
  # a file). pi4-boot-menu-ui DIR [SECONDS [ssh]]: on the screen, the count waits while someone
  # holds DIR/hold (`pi4-boot menu` over SSH, a lock on it) and ends when DIR/done appears (their pick).
  menu-ui = pkgs.writeShellApplication {
    name = "pi4-boot-menu-ui";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux ];
    text = ''
      dir=$1 timeout=''${2:-${toString cfg.timeout}} remote=''${3:-}
      mapfile -t lines < "$dir/entries"
      # The menu itself: keyboard, mouse and touch, sized to the screen, the unlock prompt's look
      # (sos-menu.bash).
      ${builtins.readFile ./sos-menu.bash}
      running=0 items=() menu_why=() menu_info=()
      for i in "''${!lines[@]}"; do
        IFS=$'\t' read -r label gen desktop date marks <<< "''${lines[$i]}"
        note=""; why=""
        if [[ $marks == *running* ]]; then running=$i note="  running"; fi
        [ "$desktop" != GNOME ] || desktop="GNOME (XR: Breezy)"
        if [[ $label == disk:* ]]; then
          item=$desktop # ("SD card: restart from it", or how to start it)
          if [ "$marks" = info ]; then why="$desktop."; else item="$desktop: its own system"; fi
        else
          item="$desktop, generation $gen$note"
          # (Was one line: printf '%-19s %-17s gen %s%s' "$desktop" "$date" "$gen" "$note".)
        fi
        info=""; [[ $label == disk:* ]] || info="built $date"
        items+=("$item"); menu_why+=("$why"); menu_info+=("$info")
      done
      # Last: power off (also Ctrl+C, then Enter). Its choice: "poweroff" (pi4-boot apply).
      off=''${#items[@]}
      items+=("Power off"); menu_why+=(""); menu_info+=("the Pi turns off; the power button or a replug starts it again")
      menu_ctrl_c=$off
      # Held: `pi4-boot menu` over SSH has DIR/hold locked (a lock, not a PID: this user may not see
      # root's processes; and it ends with them however they leave).
      # (called by sos_menu: menu_hold)
      # shellcheck disable=SC2329
      held() { [ -z "$remote" ] && [ -e "$dir/hold" ] && ! flock -ns "$dir/hold" true 2>/dev/null; }
      # On the screen: picked over SSH (DIR/done) ends this one.
      # (called by sos_menu: menu_tick)
      # shellcheck disable=SC2329
      not_done() { [ -n "$remote" ] || [ ! -e "$dir/done" ]; }
      # (on the screen) the choice is made: the service applies DIR/choice as it ends
      finish() { [ -z "$remote" ] || touch "$dir/done"; exit 0; }
      menu_hold=held menu_hold_text="Someone is choosing over SSH: waiting for them."
      menu_tick=not_done
      # (on the screen) its first frame is up: $dir/drawn (the test waits for it before its keys)
      # shellcheck disable=SC2329
      drawn() { [ -n "$remote" ] || : > "$dir/drawn"; }
      menu_drawn=drawn
      # (on the screen) its first key arrived: $dir/key (the test's proof the keyboard reaches it)
      # shellcheck disable=SC2329
      keyed() { [ -n "$remote" ] || : > "$dir/key"; }
      menu_key=keyed
      # Walked away after the count: the running one after all (over SSH: 10 min, then the
      # screen's count goes on).
      menu_idle=$([ -n "$remote" ] && echo 600 || echo 60)
      if [ -n "$remote" ]; then
        menu_back=1 menu_hint="Older: until the next rebuild. GNOME: one boot. q: leave it to the screen."
      else
        menu_back=0 menu_hint="Older: until the next rebuild. GNOME: one boot. Over SSH: pi4-boot menu"
      fi
      if ! sos_menu "izels-pi4: what to boot" "$timeout" "$running" "''${items[@]}"; then exit 0; fi
      if [ "$menu_picked" = "$off" ]; then echo poweroff > "$dir/choice"; printf '\e[H\e[2J\n  Powering off...\n'; finish; fi
      [ "$menu_picked" != "$running" ] || finish
      printf '%s\n' "''${lines[$menu_picked]%%$'\t'*}" > "$dir/choice"
      # What starts, in full (round 11): its name, built when and where.
      printf '\e[H\e[2J\n  Starting %s (%s)...\n' "''${items[$menu_picked]}" "''${menu_info[$menu_picked]}"; finish
      # (Was its own loop: Up/Down + Enter only, no taps, numbers or sizing; the same hold,
      #  done and idle rules.)
    '';
  };

  # The menu on the screen in use (DisplayLink first, else HDMI; none: no menu): ./kiosk.nix,
  # shared with the disk unlock prompt.
  session = import ./kiosk.nix { inherit pkgs; } {
    name = "pi4-boot-menu-session";
    inherit (cfg) displayLinkWait fontSize;
  };
  # (Was inline here: the same foot.ini + screen/DisplayLink wait + cage, ending in
  #  `exec cage -s -m last -- foot --config=${footIni} -- ${menu-ui}/bin/pi4-boot-menu-ui "$dir"`
  #  after `[ -s "$dir/entries" ] || exit 0`, which ExecStart below now does.)
in
{
  options.pi4.bootMenu = {
    enable = lib.mkEnableOption "a boot menu on every screen (DisplayLink too): generation, Hyprland or GNOME, another disk";
    timeout = lib.mkOption {
      type = lib.types.ints.positive;
      # (was 5: gone before a DisplayLink screen had shown it; then 60: a minute added to every boot)
      default = 15;
      description = ''
        Seconds before the running entry starts, counted once the menu is on the screen (any key
        stops the count, then a minute without a key; `pi4-boot menu` over SSH holds it). Only the
        desktop waits for it: SSH, Tailscale and the other services are up meanwhile.
      '';
    };
    displayLinkWait = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds to wait at boot for a plugged-in DisplayLink adapter's screen.";
    };
    fontSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16;
      description = "The menu's font size.";
    };
    extlinuxConf = lib.mkOption {
      type = lib.types.str;
      default = "/boot/extlinux/extlinux.conf";
      description = "U-Boot's boot menu file (tests point it elsewhere).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pi4-boot ];

    users.users.pi4-boot-menu = { isSystemUser = true; group = "pi4-boot-menu"; extraGroups = [ "video" "input" ]; };
    users.groups.pi4-boot-menu = { };

    # GNOME's one boot is over: the next one is Hyprland again (also without a screen).
    systemd.services.pi4-boot-once = {
      description = "Next boot: back to Hyprland after a GNOME boot";
      wantedBy = [ "multi-user.target" ];
      unitConfig.RequiresMountsFor = [ (dirOf cfg.extlinuxConf) ];
      serviceConfig = { Type = "oneshot"; ExecStart = "${pi4-boot}/bin/pi4-boot once"; };
    };

    # A kiosk session on tty1, like nixpkgs' services.cage, but once at boot and before the desktop.
    systemd.services.pi4-boot-menu = {
      description = "Boot menu on the screens (generation, Hyprland or GNOME, another disk)";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-user-sessions.service" "systemd-logind.service" "dlm.service" "pi4-boot-once.service" ];
      wants = [ "systemd-logind.service" ];
      # The desktop (tty1's autologin: Hyprland; GNOME's login screen) waits for the menu.
      before = [ "getty@tty1.service" "display-manager.service" ];
      restartIfChanged = false;
      unitConfig.ConditionPathExists = "/dev/tty1";
      environment.XDG_SESSION_CLASS = "greeter";
      environment.XDG_SESSION_TYPE = "wayland";
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "infinity"; # (was 10min: an SSH pick may take its time; the menu ends itself)
        User = "pi4-boot-menu";
        RuntimeDirectory = "pi4-boot-menu";
        ExecStartPre = "+${pkgs.bash}/bin/sh -c '${pi4-boot}/bin/pi4-boot entries > /run/pi4-boot-menu/entries; chmod 644 /run/pi4-boot-menu/entries'";
        ExecStart = "${pkgs.bash}/bin/sh -c '[ -s /run/pi4-boot-menu/entries ] || { echo \"no boot entries: no boot menu\"; exit 0; }; exec ${session}/bin/pi4-boot-menu-session ${menu-ui}/bin/pi4-boot-menu-ui /run/pi4-boot-menu'";
        ExecStopPost = "+${pi4-boot}/bin/pi4-boot apply /run/pi4-boot-menu/choice";
        PAMName = "pi4-boot-menu";
        TTYPath = "/dev/tty1";
        TTYReset = "yes";
        TTYVHangup = "yes";
        TTYVTDisallocate = "yes";
        StandardInput = "tty-fail";
        StandardOutput = "journal";
        StandardError = "journal";
        UtmpIdentifier = "tty1";
        UtmpMode = "user";
      };
    };
    security.pam.services.pi4-boot-menu = {
      # Started by systemd as a fixed user: a session (seat access via logind), no password.
      startSession = true;
      setLoginUid = true;
      unixAuth = false;
    };
  };
}
