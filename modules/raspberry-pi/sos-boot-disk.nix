# sos-boot-disk: the other disks a restart can start, and "the next start from that one, once".
#
#   sos-boot-disk list          one line per other disk: <device> \t <what it is> \t ok | how instead
#   sos-boot-disk gens /dev/X   its generations, from its (unencrypted) menu: label, name, system
#   sos-boot-disk next /dev/X [GEN]  the next start from /dev/X, once (then reboot); GEN: that
#                               generation of it, its default from now on
#   sos-boot-disk clear         forget a request (at every start: one is never left behind)
#
# A disk here is one with a FIRMWARE* partition (sos.disk, the Pi's images): a system U-Boot can
# start. Which disk starts is the firmware's decision, before any of this runs: the Pi 4's
# starts the SD card when one is in (EEPROM BOOT_ORDER), and its U-Boot then boots the SD card,
# then USB. So:
#   - the SD card: a restart (the request, if any, cleared);
#   - a USB (or NVMe) drive while the SD card is in: a request on the SD card's first partition,
#     sos-next.txt, which the SD card's U-Boot reads once and empties (uboot-once.nix). Only if
#     that U-Boot has it (an older one: said, with how instead);
#   - otherwise how by hand ("power off, take ... out").
# Used by both boot menus (the unlock prompt's, encryption.nix; pi4-boot's, boot-menu.nix).
# Tests: SOS_BOOT_DISK_SD / SOS_BOOT_DISK_USB name a disk as the SD card / a USB drive.
{ writeShellApplication, coreutils, util-linux, gnused, gnugrep, gawk }:
writeShellApplication {
  name = "sos-boot-disk";
  runtimeInputs = [ coreutils util-linux gnused gnugrep gawk ];
  text = ''
    [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
    tran() {
      case $1 in
        "''${SOS_BOOT_DISK_SD:-/none}") echo mmc ;;
        "''${SOS_BOOT_DISK_USB:-/none}") echo usb ;;
        *)
          local t; t=$(lsblk -dno TRAN "$1" 2>/dev/null | tr -d ' ')
          # (Older lsblk: no transport for SD cards, NVMe: by the device's name.)
          [ -n "$t" ] || case $1 in */mmcblk*) t=mmc ;; */nvme*) t=nvme ;; esac
          echo "$t" ;;
      esac
    }
    what() {
      local w
      case $(tran "$1") in usb) w="USB drive" ;; mmc) w="SD card" ;; nvme) w="NVMe drive" ;; *) w="disk" ;; esac
      ! lsblk -lno LABEL "$1" 2>/dev/null | grep -q '^CRYPT_' || w="$w (encrypted)"
      echo "$w"
    }
    # The disk this system started from: the one with its /boot (else its /).
    here() {
      local src pk
      src=$(findmnt -nvo SOURCE /boot 2>/dev/null || findmnt -nvo SOURCE /)
      pk=$(lsblk -dnpo PKNAME "$src" 2>/dev/null || true)
      echo "''${pk:-$src}"
    }
    # "<partition> <disk>" per FIRMWARE* partition.
    firmware_parts() {
      lsblk -Pnpo NAME,LABEL,PKNAME | sed -n -E 's/^NAME="([^"]*)" LABEL="FIRMWARE[^"]*" PKNAME="([^"]*)"$/\1 \2/p'
    }
    # The SD card's first partition, if it is a FIRMWARE one: where its U-Boot reads requests (mmc 0:1).
    sd_part() {
      local p d
      while read -r p d; do
        [ "$(tran "$d")" = mmc ] && [ "$(cat "/sys/class/block/''${p##*/}/partition" 2>/dev/null)" = 1 ] && { echo "$p"; return 0; }
      done < <(firmware_parts)
      return 0
    }
    # <partition> <command...>: the command with $M its mount point (mounted for it if it isn't).
    M=""
    on() {
      local p=$1 rc=0; shift
      M=$(findmnt -nfo TARGET --source "$p" 2>/dev/null | head -1 || true)
      if [ -n "$M" ]; then "$@"; return; fi
      M=$(mktemp -d /run/sos-boot-disk.XXXXXX)
      mount "$p" "$M" || { rmdir "$M"; return 1; }
      "$@" || rc=$?
      sync; umount "$M"; rmdir "$M"
      return "$rc"
    }
    knows() { grep -qa sos-next.txt "$M/u-boot.bin" 2>/dev/null; }
    request() { printf 'sos_next=%s\n' "$1" > "$M/sos-next.txt.tmp" && mv "$M/sos-next.txt.tmp" "$M/sos-next.txt"; }
    forget() { rm -f "$M/sos-next.txt"; }

    # ok, or how to start it instead.
    how() {
      local d=$1 t sp
      t=$(tran "$d"); sp=$(sd_part)
      case $t in
        mmc)
          if [ -n "$sp" ] && [ "$(lsblk -dnpo PKNAME "$sp")" = "$d" ]; then echo ok; return; fi ;;
        usb|nvme)
          if [ -n "$sp" ]; then
            if on "$sp" knows; then echo ok; else echo "the SD card's U-Boot can't start another disk once (older): power off, SD card out, power on"; fi
            return
          fi ;;
      esac
      echo "the Pi starts $(what "$(here)") first: power off, take it out, power on"
    }

    others() {
      local h p d
      h=$(here)
      while read -r p d; do
        [ "$d" != "$h" ] || continue
        echo "$d"
      done < <(firmware_parts) | sort -u
    }

    case ''${1:-list} in
      list)
        others | while read -r d; do printf '%s\t%s\t%s\n' "$d" "$(what "$d")" "$(how "$d")"; done ;;
      gens)
        # Another disk's main-system generations, from its menu on its FIRMWARE partition (not
        # encrypted: no password needed to list them): "<label>\t<name>\t<system>\t<city>", newest
        # first (the city: where it was made, from its sos-places; "" when unknown).
        d=''${2:?usage: sos-boot-disk gens /dev/X}
        p=$(firmware_parts | awk -v d="$d" '$2 == d { print $1; exit }')
        [ -n "$p" ] || exit 0
        list_gens() {
          [ -r "$M/main/extlinux/extlinux.conf" ] || return 0
          awk -v places="$M/main/sos-places" '
            BEGIN { while ((getline line < places) > 0) { split(line, a, "\t"); z = a[2]; sub(/.*\//, "", z); gsub(/_/, " ", z); city[a[1]] = z } }
            /^LABEL / { l = $2; m = "" }
            /^  MENU LABEL / { m = $0; sub(/^  MENU LABEL (NixOS - )?/, "", m); sub(/^Configuration /, "", m); sub(/ - [^)]*\)$/, ")", m) }
            /^  APPEND / && match($0, /init=[^ ]*/) {
              s = substr($0, RSTART + 5, RLENGTH - 5); sub(/\/init$/, "", s)
              if (l != "nixos-default" && !(s in seen) && l !~ /-gnome$/) { seen[s] = 1; print l "\t" m "\t" s "\t" city[s] }
            }' "$M/main/extlinux/extlinux.conf"
        }
        on "$p" list_gens ;;
      next)
        d=''${2:?usage: sos-boot-disk next /dev/X [GENERATION-LABEL]}
        others | grep -qxF "$d" || { echo "$d: not another disk to start (sos-boot-disk list)" >&2; exit 1; }
        h=$(how "$d"); [ "$h" = ok ] || { echo "$d: $h" >&2; exit 1; }
        # A generation of it picked too: its default from now on (as pi4-boot use there), written
        # into its menu on its FIRMWARE partition, which its unlock system starts after the password.
        if [ -n "''${3:-}" ]; then
          p=$(firmware_parts | awk -v d="$d" '$2 == d { print $1; exit }')
          set_default() {
            local c=$M/main/extlinux/extlinux.conf
            grep -qx "LABEL $1" "$c" || { echo "$d: no generation $1 on it" >&2; return 1; }
            sed "s/^DEFAULT .*/DEFAULT $1/" "$c" > "$c.tmp" && mv "$c.tmp" "$c"
          }
          on "$p" set_default "$3"
        fi
        sp=$(sd_part)
        if [ "$(tran "$d")" = mmc ]; then
          on "$sp" forget
        else
          on "$sp" request "$(tran "$d")"
        fi
        echo "The next start: $(what "$d") ($d), once." ;;
      clear)
        sp=$(sd_part)
        [ -z "$sp" ] || on "$sp" forget || true ;;
      *) echo "usage: sos-boot-disk [list] | gens /dev/X | next /dev/X [GENERATION] | clear" >&2; exit 2 ;;
    esac
  '';
}
