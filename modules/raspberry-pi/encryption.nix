# The whole disk encrypted (LUKS2), unlocked by a small system of its own that can ask for the
# password on any screen or connection, then hands over to the real one (systemd's soft-reboot:
# the same kernel, no reboot).
#
#   FIRMWARE*  FAT     firmware, U-Boot, the unlock system's kernels (/extlinux, /nixos) and
#                      the main system's (/main: its generations, the boot menu's entries)
#   UNLOCK_*   ext4    the unlock system (pi4.encryption.role = "unlock")
#   CRYPT_*    LUKS2   the main system (role = "main"): /nix/store, /home, /var, everything else
#
# The layout itself is declared in sos.disk (modules/disk.nix, disko), set below. Only kernels,
# initrds and firmware stay readable, none of them secret. scripts/pi4-encrypt.sh
# lays a disk out like this (`sudo make pi4-encrypt DEV=/dev/sdX`); flake.nix builds both systems
# per disk (izels-pi4-<sd|usb>-encrypted + -unlock).
#
# Unlocking: U-Boot boots the unlock system (seconds). It asks for the disk password (sos.password)
# on the screen in use (DisplayLink, else HDMI; any keyboard, Bluetooth ones it knows too), on the
# serial consoles (USB-C cable: screen /dev/ttyACM0; GPIO UART), and over SSH from anywhere it is
# reachable: `ssh -p 2222 unlock@izels-pi4` (hotspot, Wi-Fi, USB-C, Bluetooth networking; own host
# key, no login password: the disk password is the check). The right one opens the disk, picks the
# generation (the boot menu's choice, with automatic rollback below), runs its activation in its
# root and soft-reboots into it: the disk stays open in the kernel, so no key is handed anywhere,
# and screens, USB and Bluetooth carry on. Both systems run this kernel: pi4-encrypt-update
# installs them together. (The main system's own initrd still asks on HDMI if it is ever booted
# by itself.) (Was: kexec into the main system's kernel; on the Pi that kernel never came up.)
#
# Automatic rollback: a generation that twice failed to come up (it marks itself good 2 minutes
# after booting; hangs end in the hardware watchdog, panics reboot after 10 s) is replaced by the
# last good one, which becomes the default again (as `pi4-boot use` would); `sos-notify` says so.
{ config, lib, pkgs, options, ... }:
let
  cfg = config.pi4.encryption;
  labels = config.pi4.diskLabels;
  mapper = "sos-root";
  state = "/var/lib/sos-boot"; # on the main system: good / tries / rolled-back
  mainConf = "/boot/main/extlinux/extlinux.conf";

  # Opens the disk and starts the main system. As root, one at a time (the first right password
  # wins; the other prompts end with the kexec).
  sos-unlock = pkgs.writeShellApplication {
    name = "sos-unlock";
    runtimeInputs = with pkgs; [ coreutils util-linux cryptsetup gawk gnused gnugrep systemd btrfs-progs findutils diffutils android-tools (callPackage ./sos-boot-disk.nix { }) (callPackage ./sos-uplink.nix { }) ];
    text = ''
      dev=''${SOS_UNLOCK_DEV:-/dev/disk/by-partlabel/${labels.crypt}}
      conf=''${SOS_UNLOCK_CONF:-${mainConf}}
      mnt=/run/nextroot # what systemd's soft-reboot switches into
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      # (Was only: izels-pi4 is encrypted.) The addresses too: a phone's own DNS (mobile data, or
      # Tailscale's: izels-pi4 is a tailnet address, and Tailscale isn't up before unlocking) may
      # not resolve the name over the Pi's hotspot or Bluetooth; the address always works.
      printf '\n  izels-pi4 is encrypted.\n'
      # By name first: on Tailscale, the Pi's hotspot, Bluetooth, USB-C and the phone relay it
      # answers its own name (round 15); the addresses below should a name not resolve.
      printf '  Anywhere: ssh -p 2222 unlock@%s\n' ${lib.escapeShellArg config.networking.hostName}
      printf '  Over SSH: ssh -p 2222 unlock@ADDRESS  (hotspot %s, Bluetooth %s, USB-C %s)\n' \
        ${lib.escapeShellArgs [
          (lib.head (lib.splitString "/" (config.sos.hotspot.address or "10.42.4.1/24")))
          (config.sos.bluetooth.access.network.address or "10.44.0.1")
          (config.sos.usb.access.address or "10.45.0.1")
        ]}
      # Online before the disk is open? (the Wi-Fi networks copied from the main system, or a
      # phone sharing its own; sos-uplink: the full list, in the main system)
      printf '  %s\n\n' "$(sos-uplink --line 2>/dev/null || true)"
      for try in 1 2 3 4 5 6; do
        if [ -t 0 ]; then read -rsp "  Disk password: " pw; echo; else IFS= read -r pw; fi
        printf '%s' "$pw" | cryptsetup open --test-passphrase --key-file=- "$dev" && break
        echo "  Wrong password ($try)."; pw=""
        [ "$try" -lt 6 ] || { echo "  Too many tries; wait a minute."; sleep 60; exit 1; }
      done
      # Every prompt waits for a password on its own; the first right one starts the system.
      mkdir -p /run/sos-unlock
      exec 9>/run/sos-unlock/lock
      flock -n 9 || { echo "  Another prompt is already starting the system."; flock 9; }
      ! mountpoint -q "$mnt" || umount -R "$mnt"
      [ ! -e /dev/mapper/${mapper} ] || cryptsetup close ${mapper} 2>/dev/null || true
      # As the main system's initrd would open it (boot.initrd.luks there).
      printf '%s' "$pw" | cryptsetup open --allow-discards --perf-no_read_workqueue --perf-no_write_workqueue \
        --key-file=- "$dev" ${mapper}

      # Its root: the btrfs top level (/nix, /home: subvolumes in it), as its fstab mounts it.
      mkdir -p "$mnt"; mount -o compress=zstd,noatime /dev/mapper/${mapper} "$mnt"
      cleanup() { sync; umount -R "$mnt" 2>/dev/null || true; cryptsetup close ${mapper} 2>/dev/null || true; }
      st=$mnt${state}; mkdir -p "$st"
      label() { awk -v want="$1" '/^LABEL / { l = $2 } /^  APPEND / && index($0, "init=" want "/init") { print l; exit }' "$conf"; }
      field() { awk -v l="$1" -v k="$2" '/^LABEL / { cur = $2 } cur == l && $1 == k { $1 = ""; sub(/^ /, ""); print; exit }' "$conf"; }
      # Where generation $1 was made: its time zone's city (sos-places-record), "" if unknown.
      places=''${conf%/extlinux/extlinux.conf}/sos-places
      city() { local z; z=$(awk -F'\t' -v s="$1" '$1 == s { z = $2 } END { print z }' "$places" 2>/dev/null || true); z=''${z##*/}; printf '%s' "''${z//_/ }"; }
      # Generation $1 in words: its menu name ("7 (2026-12-08 05:00)", else its store name), city.
      gen_name() {
        awk -v s="$1" '
          /^  MENU LABEL / { m = $0; sub(/^  MENU LABEL (NixOS - )?/, "", m); sub(/^Configuration /, "", m); sub(/ - [^)]*\)$/, ")", m) }
          /^  APPEND / && index($0, "init=" s "/init") && m != "" && m != "Default" { print m; exit }' "$conf" 2>/dev/null || true
      }
      gen_desc() {
        local n c; n=$(gen_name "$1"); [ -n "$n" ] || n=$(basename "$1"); c=$(city "$1")
        printf '%s%s' "$n" "''${c:+ · $c}"
      }
      # The default entry (nixos-default: the newest), and the system it starts.
      def=$(awk '/^DEFAULT / { print $2; exit }' "$conf")
      system=$(field "$def" APPEND | grep -o 'init=[^ ]*' | sed 's|^init=||; s|/init$||')
      good=$(cat "$st/good" 2>/dev/null || true)
      if [ "$system" != "$good" ]; then
        tries=$(( $(awk -v s="$system" '$1 == s { print $2 }' "$st/tries" 2>/dev/null || echo 0) + 0 ))
        if [ "$tries" -ge 2 ] && [ -n "$good" ] && back=$(label "$good") && [ -n "$back" ]; then
          echo "  $(basename "$system") failed to start twice: back to the last good one."
          echo "$system" > "$st/rolled-back"
          sed "s/^DEFAULT .*/DEFAULT $back/" "$conf" > "$conf.tmp" && mv "$conf.tmp" "$conf"
          def=$back system=$good
        else
          count_try="$system $((tries + 1))" # (written once it's what starts: the menu may pick another)
        fi
      fi
      pw=""

      # The boot menu, here: before the main system starts, so a pick needs no second password.
      # Wherever the password was typed (the screen, an SSH session), if it's a terminal: every
      # generation on the disk, newest first, the one that would start marked (*), then the other
      # disks; Up/Down/j/k + Enter, a number, or a tap/click on it (foot on the screen, Termux:
      # mouse reporting). Any key stops the count; after it, the marked one starts as before.
      running=$(readlink /run/booted-system/kernel)
      on_disk() { [ -x "$mnt$1/prepare-root" ]; }
      own_kernel() { [ "$(readlink "$mnt$1/kernel")" = "$running" ]; }
      kver() { basename "$(dirname "$1")" | sed -E 's/^[0-9a-z]{32}-//'; } # /nix/store/<hash>-linux-7.3.7/Image: linux-7.3.7
      self_conf=''${SOS_UNLOCK_SELF_CONF:-/boot/extlinux/extlinux.conf} # (this unlock system's entries)
      # This unlock system's entry with generation $1's kernel (a restart with it), if one is left.
      unlock_label() {
        local k; k=$(readlink "$mnt$1/kernel"); k=$(basename "$(dirname "$k")")-$(basename "$k")
        [ -r "$self_conf" ] || return 0
        awk -v want="$k" '/^LABEL / { l = $2 } $1 == "LINUX" { n = split($2, p, "/"); if (p[n] == want) { print l; exit } }' "$self_conf"
      }
      # The menu itself: keyboard, mouse and touch, sized to the terminal (sos-menu.bash).
${builtins.readFile ./sos-menu.bash}
      menu_timeout=''${SOS_UNLOCK_MENU_TIMEOUT:-${toString cfg.menuTimeout}}
      here_kernel="" restart_label="" disk_pick="" disk_gen="" disk_desc="" disk_what=""
      here_what="${if labels.crypt == "CRYPT_SD" then "SD card" else if labels.crypt == "CRYPT_USB" then "USB drive" else "this disk"}"
      if [ -t 0 ] && [ -t 1 ] && [ "$menu_timeout" -gt 0 ]; then
        # "<system>\t<name>" per generation, once each (nixos-default is the newest again).
        mapfile -t ents < <(awk '
          /^LABEL / { l = $2; m = "" }
          /^  MENU LABEL / { m = $0; sub(/^  MENU LABEL (NixOS - )?/, "", m); sub(/^Configuration /, "", m); sub(/ - [^)]*\)$/, ")", m) }
          /^  APPEND / && match($0, /init=[^ ]*/) {
            s = substr($0, RSTART + 5, RLENGTH - 5); sub(/\/init$/, "", s)
            if (!(s in name)) order[++n] = s
            if (!(s in name) || l != "nixos-default") name[s] = (m == "" || m == "Default") ? "" : m
          }
          END { for (i = 1; i <= n; i++) print order[i] "\t" name[order[i]] }' "$conf")
        # "<device>\t<what>\t<ok | how instead>" per other disk (sos-boot-disk).
        mapfile -t disks < <(sos-boot-disk list 2>/dev/null || true)
        tab=$'\t' ng=''${#ents[@]}
        if [ $((ng + ''${#disks[@]})) -gt 1 ]; then
          # Every row, whatever the filter: <disk key> <kind> <payload>, with its item, why, info.
          # Kinds: g (a generation here: its index in ents), o (another disk's generation:
          # device \t label), d (another disk, plainly: device), x (power off). (Was: this disk's
          # generations, then one "restart from it" row per other disk: what was on that disk
          # wasn't shown, and nothing said which disk a generation was on.)
          r_key=() r_kind=() r_val=() r_item=() r_why=() r_info=() marked_row=0
          row() { r_key+=("$1"); r_kind+=("$2"); r_val+=("$3"); r_item+=("$4"); r_why+=("$5"); r_info+=("$6"); }
          for i in "''${!ents[@]}"; do
            s=''${ents[$i]%%"$tab"*} n=''${ents[$i]#*"$tab"}; [ -n "$n" ] || n=$(basename "$s")
            note="" w=""
            if [ "$s" = "$system" ]; then marked_row=''${#r_key[@]}; fi
            if ! on_disk "$s"; then note="  (not on the disk)"; w="That one isn't on the disk: pick another."
            elif ! own_kernel "$s"; then note="  ($(kver "$(readlink "$mnt$s/kernel")"): another kernel)"; fi
            if [ "$s" = "$system" ]; then w=""; fi # (the marked one: what follows decides)
            # Its details, a dim second line: its disk, kernel, and what it is to the rollback.
            c=$(city "$s")
            info="$here_what (this one)''${c:+ · $c} · $(kver "$(readlink "$mnt$s/kernel" 2>/dev/null)" 2>/dev/null)"
            if [ "$s" = "$system" ]; then info="$info · starts by default"; fi
            if [ "$s" = "$good" ]; then info="$info · last good"; fi
            row here g "$i" "$n$note" "$w" "$info"
          done
          for d in "''${disks[@]}"; do
            IFS=$tab read -r dev what how <<<"$d"
            if [ "$how" != ok ]; then
              row "$dev" d "$dev" "$what (''${dev##*/}): $how" "$what: $how." ""; continue
            fi
            # Its generations (from its menu, not encrypted): picked, the Pi restarts from that
            # disk, that generation its default there; its own prompt asks for its password.
            mapfile -t og < <(sos-boot-disk gens "$dev" 2>/dev/null || true)
            if [ "''${#og[@]}" = 0 ]; then
              row "$dev" d "$dev" "$what (''${dev##*/}): restart from it" "" "another disk: the Pi restarts from it"
            fi
            for g in "''${og[@]}"; do
              IFS=$tab read -r gl gn _ gc <<<"$g" # (label, name, system, city)
              row "$dev" o "$dev$tab$gl$tab''${gn:-$gl}''${gc:+ · $gc}$tab$what" "''${gn:-$gl}" "" "$what (''${dev##*/})''${gc:+ · $gc} · the Pi restarts from it, its password then"
            done
          done
          # Last: power off (also Ctrl+C, then Enter).
          row all x "" "Power off" "" "the Pi turns off; the power button or a replug starts it again"
          # The filter: all disks, this one, each other one (f, Tab, or a tap on the title).
          filters=(all here) ; for d in "''${disks[@]}"; do filters+=("''${d%%"$tab"*}"); done
          fname() { case $1 in all) echo "all disks" ;; here) echo "$here_what only" ;; *) echo "''${1##*/} only" ;; esac; }
          fi_=0
          while :; do
            # The rows this filter shows; shown[k]: the row of item k.
            items=() menu_why=() menu_info=() shown=() marked=0 off=""
            for j in "''${!r_key[@]}"; do
              case ''${filters[$fi_]} in all) ;; *) [ "''${r_key[$j]}" = all ] || [ "''${r_key[$j]}" = "''${filters[$fi_]}" ] || continue ;; esac
              [ "$j" != "$marked_row" ] || marked=''${#items[@]}
              [ "''${r_kind[$j]}" != x ] || off=''${#items[@]}
              shown+=("$j"); items+=("''${r_item[$j]}"); menu_why+=("''${r_why[$j]}"); menu_info+=("''${r_info[$j]}")
            done
            menu_back=0 menu_ctrl_c=$off
            menu_filter=""; [ "''${#disks[@]}" = 0 ] || menu_filter=$(fname "''${filters[$fi_]}")
            rc=0; sos_menu "izels-pi4 unlocked: start which one?" "$menu_timeout" "$marked" "''${items[@]}" || rc=$?
            menu_filter=""
            if [ "$rc" = 3 ]; then fi_=$(( (fi_ + 1) % ''${#filters[@]} )); menu_timeout=0; continue; fi
            [ "$rc" = 0 ] || continue
            menu_timeout=0 # (back here from a question: no count again)
            j=''${shown[$menu_picked]}
            case ''${r_kind[$j]} in
              x) cleanup; echo "  Powering off."; if [ -n "''${SOS_UNLOCK_DRY:-}" ]; then exit 0; fi; exec systemctl poweroff ;;
              d) disk_pick=''${r_val[$j]}; break ;;
              o) IFS=$tab read -r disk_pick disk_gen disk_desc disk_what <<<"''${r_val[$j]}"; break ;;
            esac
            menu_picked=''${r_val[$j]} # (a generation here: its index in ents, as below)
            s=''${ents[$menu_picked]%%"$tab"*}
            if [ "$menu_auto" = 1 ] || own_kernel "$s"; then [ "$s" = "$system" ] || count_try=""; system=$s; break; fi
            # Built for another kernel: now, on this one (its drivers from this kernel), or a
            # restart with its own (the unlock system with that kernel: the password again).
            k=$(kver "$(readlink "$mnt$s/kernel")") ul=$(unlock_label "$s")
            menu_why=("" "") menu_back=1
            menu_info=() menu_ctrl_c=""
            if [ -n "$ul" ]; then
              o2="Restart with its own kernel ($k), from now on: the password again"
            else
              o2="Restart with its own kernel: no unlock system with $k on this disk"
              menu_why[1]="No unlock system with $k is left on this disk (it keeps its last 3): start it on this kernel."
            fi
            menu_hint="$(basename "$s"): built for $k; this unlock system runs $(kver "$running"). Esc: back."
            if sos_menu "$(basename "$s"): which kernel?" 0 0 "Start it now, on this kernel (its drivers from this one)" "$o2"; then
              menu_hint=""
              [ "$s" = "$system" ] || count_try=""; system=$s
              if [ "$menu_picked" = 0 ]; then here_kernel=1; else restart_label=$ul; fi
              break
            fi
            menu_hint=""
          done
        fi
      fi

      # Another disk: its system, from a restart (once; sos-boot-disk).
      if [ -n "$disk_pick" ]; then
        cleanup
        sos-boot-disk next "$disk_pick" ''${disk_gen:+"$disk_gen"} || exit 1 # (a generation of it picked: its default there)
        [ -z "$disk_desc" ] || echo "  Next: $disk_desc, on the $disk_what (''${disk_pick##*/}): its password there."
        echo "  Restarting..."
        if [ -n "''${SOS_UNLOCK_DRY:-}" ]; then exit 0; fi
        exec systemctl reboot
      fi
      # Another kernel, its own: this unlock system's entry with it and the generation, the defaults
      # from now on (a kernel rollback; the newest again: pick it the same way, or nixos-rebuild).
      if [ -n "$restart_label" ]; then
        back=$(label "$system")
        sed "s/^DEFAULT .*/DEFAULT $back/" "$conf" > "$conf.tmp" && mv "$conf.tmp" "$conf"
        sed "s/^DEFAULT .*/DEFAULT $restart_label/" "$self_conf" > "$self_conf.tmp" && mv "$self_conf.tmp" "$self_conf"
        echo "  Restarting with $(kver "$(readlink "$mnt$system/kernel")"): $(basename "$system") from now on. The password again then."
        sync; cleanup
        if [ -n "''${SOS_UNLOCK_DRY:-}" ]; then exit 0; fi
        exec systemctl reboot
      fi
      # On this kernel: its drivers from this one, found on the disk (the unlock system's own,
      # or another generation's for it). None: as without the menu (the newest built for it).
      mods=""
      if [ -n "$here_kernel" ]; then
        rel=$(uname -r)
        mapfile -t cands < <(readlink -f /run/booted-system/kernel-modules
          grep -o 'init=[^ ]*' "$conf" | sed 's|^init=||; s|/init$||' |
            while read -r s; do if own_kernel "$s"; then readlink "$mnt$s/kernel-modules"; fi; done)
        for c in "''${cands[@]}"; do
          [ -d "$mnt$c/lib/modules/$rel" ] && { mods=$c; break; }
        done
        if [ -n "$mods" ]; then echo "  $(basename "$system") on this kernel ($rel), its drivers from $mods."
        else echo "  No drivers for this kernel on the disk: not on this kernel."; here_kernel=""; fi
      fi
      [ -z "''${count_try:-}" ] || [ "''${count_try% *}" != "$system" ] || echo "$count_try" > "$st/tries"

      # The hand-over: systemd's soft-reboot into the main system, on this same kernel. The disk
      # stays open in the kernel (no key leaves it), and no hardware restarts: screens, USB and
      # Bluetooth carry on. It needs the main system's kernel to be this one (pi4-encrypt-update
      # installs both from the same configuration; a mismatch is said below).
      # (Was: kexec into the main system's kernel, with the key as an extra initrd file. On the
      #  Pi 4 the new kernel died every time, before it could log anything, also on one CPU
      #  ("safe mode") and with the watchdog's RAM log empty after the reset: rounds 1-3.
      #    kernel=$(realpath "$dir/$(field "$def" LINUX)"); initrd=$(realpath "$dir/$(field "$def" INITRD)")
      #    append=$(field "$def" APPEND)   # + " nr_cpus=1 sos.safe" in safe mode
      #    (cd "$tmp" && echo sos-unlock.key | cpio -o -H newc --quiet) > "$tmp/key.cpio"
      #    cat "$initrd" "$tmp/key.cpio" > "$tmp/initrd"; sync; umount "$mnt"; cryptsetup close sos-root
      #    kexec -l "$kernel" --initrd="$tmp/initrd" --append="$append"; exec systemctl kexec)
      [ -x "$mnt$system/prepare-root" ] || { echo "  $(basename "$system") is not on the disk: install it again (pi4-encrypt-update)."; cleanup; exit 1; }
      # Only a generation built for this very kernel: on another one its kernel modules wouldn't
      # load (some of the firewall among them). Then the newest one that is; else none.
      # (Was: a note, and that generation started on this kernel anyway.)
      running=$(readlink /run/booted-system/kernel)
      # (Picked "on this kernel" in the menu: its drivers from this kernel, above and below.)
      if [ -z "$here_kernel" ] && [ "$(readlink "$mnt$system/kernel")" != "$running" ]; then
        echo "  $(basename "$system") is built for another kernel than this unlock system."
        match=""
        while read -r s; do
          [ -x "$mnt$s/prepare-root" ] && [ "$(readlink "$mnt$s/kernel")" = "$running" ] && { match=$s; break; }
        done < <(grep -o 'init=[^ ]*' "$conf" | sed 's|^init=||; s|/init$||')
        if [ -z "$match" ]; then
          echo "  No generation on the disk is built for it: not starting any. Update both systems:"
          echo "  sudo make pi4-encrypt-update DEV=... (from the other disk), then start again."
          cleanup; exit 1
        fi
        echo "  The newest one that is: $(basename "$match")."
        system=$match
      fi
      # What starts, in full: name, date, city, its disk and kernel (round 11: which one was it?).
      echo "  Starting $(gen_desc "$system") · $here_what · $(kver "$(readlink "$mnt$system/kernel")")..."
      if [ -n "''${SOS_UNLOCK_DRY:-}" ]; then cleanup; exit 0; fi # (tests: up to here)
      # Everything but root runs it too: /nix open to all (older disks have it root-only, see
      # disk.nix), and a program of it runs as nobody. Else it would come up with no desktop, no
      # logins and no services of their own (round 4); this system stays instead.
      chmod go+rx "$mnt/nix"
      if ! chroot --userspec=65534:65534 "$mnt" "$system/sw/bin/true"; then
        echo "  $(basename "$system") can't run as a normal user (permissions on the disk): not starting it."
        cleanup; exit 1
      fi
      # As NixOS's own initrd does it (initrd-nixos-activation): this /run shared, the system's
      # activation in a chroot of its root (/etc, users, /run/current-system and booted-system).
      mkdir -p "$mnt/run" && mount --bind /run "$mnt/run"
      IN_NIXOS_SYSTEMD_STAGE1=true chroot "$mnt" "$system/prepare-root" \
        || echo "  (Some of its activation failed, above; starting it anyway, as a normal boot does.)"
      if [ "$(readlink /run/current-system)" != "$system" ]; then
        # Half taken over (/run is shared): start again; the second time the rollback above
        # takes the last good generation.
        echo "  Its activation didn't get far: restarting."; umount "$mnt/run" || true; cleanup
        exec systemctl reboot
      fi
      # On this kernel: this kernel's drivers where its own would be (kmod looks for them under
      # /run/booted-system/kernel-modules, i.e. its own). A mount, nothing on the disk changed:
      # gone with the next start. Carried into the main system with the rest of this root.
      if [ -n "$mods" ]; then
        own_mods="$mnt$(readlink "$mnt$system/kernel-modules")/lib/modules"
        if [ "$own_mods" != "$mnt$mods/lib/modules" ]; then
          mount --bind "$mnt$mods/lib/modules" "$own_mods" && echo "  Its drivers: this kernel's."
        fi
      fi
      # What activation mounted for itself (/proc, /sys, /dev) goes again; soft-reboot brings the
      # real ones along. The /run bind stays: systemd finds the next systemd through it
      # (/run/current-system), and keeps an existing mount there. Then it stops this system and
      # starts the main system's systemd in /run/nextroot (what soft-reboot switches into).
      for m in dev sys proc; do umount -R "$mnt/$m" 2>/dev/null || true; done
      # Bluetooth devices paired (or reconnected) here since this start, e.g. a keyboard to type
      # the password with: the main system gets their keys. A device keeps one key per host
      # (the Pi's adapter, the same for both systems), so with its old one there it wouldn't
      # connect after the hand-over. Older pairings stay as they are there.
      if [ -e /run/sos-unlock-started ]; then
        find /var/lib/bluetooth -mindepth 3 -maxdepth 3 -name info -newer /run/sos-unlock-started 2>/dev/null |
          while read -r info; do
            grep -q -E '^\[(LinkKey|LongTermKey|PeripheralLongTermKey|SlaveLongTermKey)\]' "$info" || continue
            dev=$(dirname "$info"); dst="$mnt/var/lib/bluetooth/''${dev#/var/lib/bluetooth/}"
            (umask 077; mkdir -p "$dst") && cp -a "$dev/." "$dst/" &&
              echo "  Bluetooth: $(sed -n 's/^Name=//p' "$info" | head -1) handed over"
          done
      fi
      # For the main system's first step (sos-unlock-leftovers): this start came from here.
      # And its devices (sos-unlock-devices): added again, as at a cold boot.
      touch /run/sos-unlock/handed-over /run/sos-unlock/devices
      # A phone online through this system's USB relay (phone-ssh.nix, gnirehtet): its VPN off
      # now, before the relay goes. Round 14: left on, it kept the phone's traffic for a relay
      # that was gone while the main system's adb key waited for "Allow"; the phone showed
      # "Connected" on the hotspot and Bluetooth and nothing worked, the VPN not even in its
      # notifications. The main system starts it again as soon as the phone trusts its key.
      for s in $(timeout 5 adb devices 2>/dev/null | awk 'NR > 1 && $2 == "device" { print $1 }'); do
        timeout 5 adb -s "$s" shell am start -a com.genymobile.gnirehtet.STOP -n com.genymobile.gnirehtet/.GnirehtetActivity >/dev/null 2>&1 || true
      done
      # Tailscale (modules/sos-unlock-tailscale.nix): one machine on the tailnet at a time, and a
      # key the unlock system renewed goes back to the main system.
      systemctl stop tailscaled.service 2>/dev/null || true
      tsf=/var/lib/tailscale/tailscaled.state
      if [ -s "$tsf" ] && [ "$tsf" -nt "$mnt$tsf" ] && ! cmp -s "$tsf" "$mnt$tsf"; then install -D -m 600 "$tsf" "$mnt$tsf"; fi
      # This start's log, onto the main disk: the unlock system's journal is in RAM only, so a
      # hand-over that hangs left nothing to read (round 13: generation 10 stopped after
      # "Starting ..." with text on the screen, and no log anywhere). The last 10 are kept:
      # /var/log/sos-unlock/<time>.log, `sos-unlock-log` on the main system prints the newest.
      ( umask 077; d="$mnt/var/log/sos-unlock"; mkdir -p "$d" &&
        journalctl -b -o short-monotonic --no-pager > "$d/$(date +%Y-%m-%d_%H%M%S).log" 2>&1 &&
        find "$d" -maxdepth 1 -name "*.log" -printf "%T@ %p\n" | sort -rn | tail -n +11 | cut -d" " -f2- | xargs -r rm -f; sync ) || true
      # An SSH session ends with this system: where to find the next one.
      if [ -n "''${1:-}" ]; then
        read -r _ _ addr _ <<<"$1" # SSH_CONNECTION: "<client> <port> <this address> <port>"
        echo "  The connection ends now. In about a minute: ssh izelnakri@''${addr:-izels-pi4}"
      fi
      # (--check-inhibitors=no: from a terminal (the screen's kiosk) systemctl refuses while other
      # sessions are logged in and exits 1: the hand-over stopped half done. The Fairphone's did
      # exactly that (round 13b, its saved log), and generation 10 here hung the same way after
      # "Starting on ...". Failing anyway: a full restart, never a half-handed-over system.
      # Was: exec systemctl soft-reboot)
      # Straight to systemd itself (PID 1), not through logind: with systemd 262, logind refuses
      # root's --check-inhibitors=no without polkit, which the unlock system doesn't run ("Call to
      # Reboot failed: Access denied", the sos-unlock VM test, round 14): the full restart below
      # every time, likely generation 10's hang too. Units still stop in order; no inhibitors asked.
      # (Was: systemctl soft-reboot --check-inhibitors=no || { echo "  The hand-over failed: restarting."; sleep 2; exec systemctl reboot --check-inhibitors=no --force; })
      systemctl start soft-reboot.target --job-mode=replace-irreversibly --no-block || { echo "  The hand-over failed: restarting."; sleep 2; exec systemctl reboot --check-inhibitors=no --force; }
    '';
  };

  # The main role: the unlock system brought up to the one built with it, on its own partition
  # (as pi4-encrypt-update's second step), when the main system's boot entries are installed
  # (nixos-rebuild boot/switch). Its two newest older generations stay (its boot menu: 3).
  # Where each generation was made: "<system>\t<time zone>" in DIR/sos-places (next to its menu,
  # on the FAT partition: the other disk's menu reads it too, without its password). The zone is
  # the Pi's when it was installed (set at runtime, by tzupdate: not in the configuration), so a
  # generation keeps the city it was built in; the menus show it. Lines for generations no longer
  # in the menu go. (Round 11: "the city, from the generation's time zone".)
  sos-places-record = pkgs.writeShellApplication {
    name = "sos-places-record";
    runtimeInputs = with pkgs; [ coreutils gawk gnugrep gnused ];
    text = ''
      dir=$1 f=$1/sos-places conf=$1/extlinux/extlinux.conf
      zone=$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||' || true)
      [ -n "$zone" ] || zone=$(cat /etc/timezone 2>/dev/null || echo UTC)
      [ -r "$conf" ] || exit 0
      touch "$f"
      for l in /nix/var/nix/profiles/system-*-link; do
        [ -e "$l" ] || continue
        s=$(readlink -f "$l")
        awk -F'\t' -v s="$s" '$1 == s { found = 1 } END { exit !found }' "$f" || printf '%s\t%s\n' "$s" "$zone" >> "$f"
      done
      # Only what the menu still has.
      grep -o 'init=[^ ]*' "$conf" | sed 's|^init=||; s|/init$||' | sort -u > "$dir/.sos-places-keep"
      awk -F'\t' 'FNR == NR { keep[$0] = 1; next } keep[$1]' "$dir/.sos-places-keep" "$f" > "$f.new"
      mv "$f.new" "$f"; rm -f "$dir/.sos-places-keep"
    '';
  };

  sos-unlock-install = pkgs.writeShellApplication {
    name = "sos-unlock-install";
    # (nix: nixos-install calls nix-env and nix-store; from nixos-rebuild this runs in a bare systemd
    #  unit, whose PATH has neither.)
    runtimeInputs = with pkgs; [ coreutils util-linux config.system.build.nixos-install nixos-enter gawk config.nix.package ];
    text = ''
      unlock=$1
      # In nixos-install's chroot (pi4-encrypt, pi4-encrypt-update), which installs it next itself.
      if [ "$(stat -c %d:%i /)" != "$(stat -c %d:%i /proc/1/root/.)" ]; then exit 0; fi
      part=/dev/disk/by-partlabel/${labels.unlock}
      mnt=/run/sos-unlock-install
      [ -b "$part" ] || { echo "sos-unlock-install: no $part here: the unlock system not updated" >&2; exit 0; }
      mkdir -p "$mnt"
      mount "$part" "$mnt"
      trap 'umount -R "$mnt" 2>/dev/null || true' EXIT
      if [ "$(readlink -f "$mnt/nix/var/nix/profiles/system")" = "$unlock" ]; then
        echo "The unlock system is up to date ($(basename "$unlock"))."; exit 0
      fi
      echo "The unlock system, the same build ($(basename "$unlock"))..."
      # Room first (its partition is small): its older generations but one, then their store;
      # with the new one that leaves two (the new and one to go back to). (Was "+2": three after
      # the install, the oldest the biggest.)
      nixos-enter --root "$mnt" -c 'nix-env -p /nix/var/nix/profiles/system --delete-generations +1 >/dev/null; nix-store --gc >/dev/null' 2>&1 | tail -2 || true
      mkdir -p "$mnt/boot" && mount --bind /boot "$mnt/boot" # (the FAT: its boot entries)
      nixos-install --root "$mnt" --system "$unlock" --no-root-passwd --no-channel-copy
      mkdir -p "$mnt/var/lib" && cp -a /var/lib/bluetooth "$mnt/var/lib/" 2>/dev/null || true # (its keyboards)
      df -h "$mnt" | awk 'NR == 2 { print "  unlock partition: " $3 " of " $2 " used" }'
    '';
  };

  # The login shell of `unlock` (SSH, the serial consoles, the HDMI console): the prompt.
  unlock-shell = pkgs.writeShellScriptBin "sos-unlock-shell" ''
    # mosh asked for (`mosh --ssh="ssh -p 2222" unlock@10.44.0.1`): the same prompt, under
    # mosh-server on the address SSH came in on. It outlives a link that drops for seconds
    # (Bluetooth, round 9: Android closes an SSH session's socket with the network; mosh's UDP
    # session carries on when the phone is back on it).
    case "''${SSH_ORIGINAL_COMMAND:-}" in
      mosh-server*)
        exec ${pkgs.mosh}/bin/mosh-server new -s -l LANG=en_US.UTF-8 -- \
          /run/wrappers/bin/sudo ${lib.getExe sos-unlock} "''${SSH_CONNECTION:-}" ;;
    esac
    # (Where an SSH session came from, for the last words before the hand-over: sudo drops the
    #  environment.)
    exec /run/wrappers/bin/sudo ${lib.getExe sos-unlock} "''${SSH_CONNECTION:-}"
  '' // { shellPath = "/bin/sos-unlock-shell"; };
in
{
  options.pi4.encryption = {
    enable = lib.mkEnableOption "the encrypted disk layout (LUKS2, unlocked by its own small system)";
    role = lib.mkOption {
      type = lib.types.enum [ "main" "unlock" ];
      default = "main";
      description = "main: the system on the encrypted partition. unlock: the one that opens it.";
    };
    menuTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 40; # (Enter starts at once; nobody waits who is there, and a start always needs someone there: the password)
      description = ''
        Seconds the boot menu waits after the right password (where it was typed: the screen,
        an SSH session) before the marked generation starts; any key stops the count. 0: no menu.
      '';
    };
    unlockSystem = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        The main role: the unlock system built from the same configuration (flake.nix sets it).
        Installing the main system's boot entries installs it too, so the kernel the main
        system runs on (the unlock system's: soft-reboot) is always its own.
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      # A kernel panic reboots (the rollback counts it) instead of hanging. mkForce: the host's list
      # is forced too (mkForce lists of the same priority are merged).
      boot.kernelParams = lib.mkForce [ "panic=10" ];
      # The journal on disk every 15 s (was 5 min): a start that ends in a reset or a power cut
      # still leaves what happened (round 4 lost the last minutes of each start).
      services.journald.settings.Journal.SyncIntervalSec = "15s";
      # The layout (modules/disk.nix, disko): partitions, filesystems and what each system mounts.
      sos.disk = {
        enable = true;
        mount = if cfg.role == "main" then "root" else "unlock";
        firmware = { size = "1G"; label = labels.firmware; mbr = true; };
        unlock = { size = "4G"; label = labels.unlock; }; # its closure: 2.9 GiB (mesa + llvm for the prompt's screen: 0.8); make pi4-encrypt installs it whole
        root = { label = labels.root; cryptLabel = labels.crypt; inherit mapper; };
      };
    }

    (lib.mkIf (cfg.role == "main") {
      # The unlock system's log of each start (saved by it just before the hand-over, above).
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "sos-unlock-log" ''
          # The unlock system's log of the newest start (or of `sos-unlock-log N`: N starts ago).
          f=$(sudo ls -1t /var/log/sos-unlock/*.log 2>/dev/null | sed -n "$(( ''${1:-0} + 1 ))p")
          [ -n "$f" ] || { echo "no saved unlock logs yet (/var/log/sos-unlock)"; exit 1; }
          echo "== $f"; sudo cat "$f"
        '')
      ];
      # (Was: fileSystems."/".device = lib.mkForce "/dev/mapper/${mapper}"; now from sos.disk.)
      boot.initrd.luks.devices.${mapper} = {
        device = "/dev/disk/by-partlabel/${labels.crypt}";
        keyFile = "/sos-unlock.key"; # from the unlock system; without it systemd asks (HDMI, serial)
        allowDiscards = true;
        bypassWorkqueues = true; # faster on the Pi's 4 cores
      };
      # Started by the unlock system on its own kernel (soft-reboot): its command line is that
      # one's, so nothing of the main system's own goes here (they're built from the same host).
      # (Was, for the kexec hand-over: the watchdog it handed over running, fed until opened:
      #    boot.kernelParams = lib.mkForce [ "watchdog.open_timeout=180" ];)

      # Its generations next to the unlock system's on the FAT partition, where U-Boot doesn't look.
      boot.loader.generic-extlinux-compatible.mirroredBoots = lib.mkForce [ { path = "/boot/main"; } ];
      # Installing them installs the unlock system built with it too (sos-unlock-install): the main
      # system runs on that one's kernel. NixOS's own step first, as it is (populateCmd: the same
      # extlinux builder and arguments; this is built natively, so its build platform is the Pi).
      system.build.installBootLoader = lib.mkIf (cfg.unlockSystem != null) (lib.mkForce
        (pkgs.writeShellScript "install-extlinux-and-unlock" (''
          set -e
        '' + lib.concatMapStrings (b: ''
          ${config.boot.loader.generic-extlinux-compatible.populateCmd} -d '${b.path}' -c "$@"
          ${lib.getExe sos-places-record} '${b.path}'
        '') config.boot.loader.generic-extlinux-compatible.mirroredBoots + ''
          ${lib.getExe sos-unlock-install} ${cfg.unlockSystem}
        '')));
      pi4.bootMenu.extlinuxConf = mainConf;
      # /nix readable by all, as on any NixOS: disks made before disk.nix's fix have it root-only
      # (a new btrfs subvolume's mode), and then nothing but root runs (round 4 on the Pi).
      # Runs at every activation, the hand-over's included (sos-unlock checks it beforehand too).
      system.activationScripts.sos-nix-mode = lib.stringAfter [ "specialfs" ] ''
        chmod go+rx /nix 2>/dev/null || true
      '';

      # Came up: this generation is good (the unlock system rolls back to it).
      # What survives a soft-reboot besides the open disk: RAM filesystems, /run and /dev/shm.
      # Anything an account of the unlock system (not root) could have left there goes before
      # anything of this system starts: whatever it owns in /run (its own runtime dirs, a
      # service's), all of /dev/shm and /dev/mqueue, every /run/user. Root's own state stays
      # (systemd's, udev's, /run/current-system); root there could do anything anyway.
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

      # The devices, as a cold boot leaves them. A soft-reboot keeps them, and udev's work on them
      # from the unlock system: their owners and groups by that system's numbers (round 6: its
      # displaylink group is 989, here 983, so DisplayLink's manager couldn't open the dock: no
      # external screen), and none of the services their arrival starts (round 5: DisplayLink's,
      # the MHS screen's dashboard, printers'). So, before anything of this system uses one:
      # every device added again (udev's coldplug, what systemd-udev-trigger does at boot and not
      # after a soft-reboot), then each service a device wants (systemd only starts those when a
      # device first appears).
      systemd.services.sos-unlock-devices = {
        description = "Devices as at a cold boot: udev's coldplug and their services (after the hand-over)";
        wantedBy = [ "sysinit.target" ];
        after = [ "systemd-udevd.service" "systemd-udev-trigger.service" "sos-unlock-leftovers.service" ];
        before = [ "sysinit.target" "pi4-boot-menu.service" "display-manager.service" "systemd-user-sessions.service" ];
        # (It removes its marker itself; its RemainAfterExit state is what's left of it.)
        unitConfig = { DefaultDependencies = false; ConditionPathExists = "/run/sos-unlock/devices"; };
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        path = [ config.systemd.package pkgs.gawk pkgs.coreutils ];
        script = ''
          rm -f /run/sos-unlock/devices
          udevadm trigger --type=subsystems --action=add
          udevadm trigger --type=devices --action=add
          udevadm settle --timeout=60 || true
          echo "devices added again (this system's rules, owners and groups)"
          # The same devices systemd itself acts on: tagged "systemd", not SYSTEMD_READY=0. Per
          # device "<sysfs path>\t<its SYSTEMD_WANTS>"; any machine, any device.
          udevadm info --export-db | awk '
            function out() { if (p != "" && tagged && ready && wants != "") print p "\t" wants }
            /^P: / { out(); p = substr($0, 4); wants = ""; tagged = 0; ready = 1; next }
            /^[GQ]: systemd$/ || /^E: (CURRENT_)?TAGS=.*:systemd:/ { tagged = 1 }
            /^E: SYSTEMD_READY=0$/ { ready = 0 }
            /^E: SYSTEMD_WANTS=/ { wants = substr($0, length("E: SYSTEMD_WANTS=") + 1) }
            END { out() }' |
            while IFS=$'\t' read -r path wants; do
              for unit in $wants; do
                # A template ("x@.service"): systemd names the instance after the device's sysfs path.
                case "$unit" in *@.*) unit=$(systemd-escape --template="$unit" --path "/sys$path") ;; esac
                echo "$unit"
              done
            done | sort -u | while read -r unit; do
              if systemctl start --no-block -- "$unit"; then echo "started $unit"; else echo "could not start $unit"; fi
            done
        '';
      };

      # The saved Wi-Fi networks for the unlock system too, so it's online (and shares it: hotspot,
      # Bluetooth, USB) before the disk is open, wherever you are. Only Wi-Fi clients' profiles
      # (never the hotspot's), at every start and whenever one is added or removed; ones you
      # forgot are removed there too. Their passwords are then on the unlock system's partition,
      # unencrypted (your choice: README "The whole disk encrypted"); nothing else is.
      systemd.services.sos-unlock-wifi = {
        description = "Saved Wi-Fi networks for the unlock system";
        wantedBy = [ "multi-user.target" ];
        after = [ "NetworkManager.service" ];
        path = with pkgs; [ coreutils util-linux gnugrep diffutils ];
        serviceConfig.Type = "oneshot";
        script = ''
          part=/dev/disk/by-partlabel/${labels.unlock}
          [ -b "$part" ] || { echo "no $part: nothing to do"; exit 0; }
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
      systemd.paths.sos-unlock-wifi = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = "/etc/NetworkManager/system-connections";
      };

      # 2 minutes after this system came up (multi-user, the desktop's login), not after the
      # kernel's boot: the unlock system ran first on the same kernel (soft-reboot), often for
      # minutes, so OnBootSec had long passed and every generation was "good" at once: the rollback
      # never had a failed start to count.
      # (Was: wantedBy timers.target; timerConfig.OnBootSec = "2min";)
      systemd.timers.sos-boot-good = {
        wantedBy = [ "multi-user.target" ];
        timerConfig.OnActiveSec = "2min";
      };
      systemd.services.sos-boot-good = {
        description = "Mark this generation as booting fine (automatic rollback)";
        serviceConfig.Type = "oneshot";
        script = ''
          mkdir -p ${state}
          ${lib.optionalString (config.programs.hyprland.enable or false) ''
            # Good means the desktop came up, not only the system (round 13: generation 10 never
            # showed Hyprland, yet nothing told the rollback). With a GPU to draw with (the Pi's
            # v3d: not in a VM), Hyprland or GNOME within 5 minutes, or not good: two such
            # starts and the unlock system goes back to the last good generation.
            if [ -e /dev/dri/renderD128 ]; then
              up=""
              for _ in $(seq 1 10); do
                if ${pkgs.procps}/bin/pgrep -f '(^|/)\.?(Hyprland|gnome-shell)(-wrapped)?( |$)' >/dev/null; then up=1; break; fi
                sleep 30
              done
              if [ -z "$up" ]; then
                ${lib.getExe' pkgs.coreutils "env"} PATH=/run/current-system/sw/bin sos-notify --urgency=critical \
                  "No desktop" "$(basename "$(readlink -f /run/booted-system)") started without its desktop: not marked good (two such starts roll back)." || true
                exit 0
              fi
            fi
          ''}
          readlink -f /run/booted-system > ${state}/good
          # (Was, with the kexec hand-over's safe mode: one CPU after a start that hung.
          #    if grep -qw sos.safe /proc/cmdline; then echo safe > ${state}/good-mode
          #      sos-notify --urgency=critical "Safe mode: one CPU" "..."; else echo full > ${state}/good-mode; fi)
          rm -f ${state}/tries ${state}/good-mode
          if [ -e ${state}/rolled-back ]; then
            ${lib.getExe' pkgs.coreutils "env"} PATH=/run/current-system/sw/bin sos-notify --urgency=critical \
              "Rolled back" "$(basename "$(cat ${state}/rolled-back)") failed to start twice; this is the last good one." || true
            rm -f ${state}/rolled-back
          fi
        '';
      };
    })

    # The boot menu is the prompt's (sos-unlock, right after the password): one here, after the
    # hand-over, could only pick for the next start (and the password again). It also held the
    # desktop back while it waited for a screen (round 6: 2 minutes, then failed). `pi4-boot`
    # (list, pick for the next start) stays.
    (lib.mkIf (cfg.role == "main") (lib.optionalAttrs (lib.hasAttrByPath [ "pi4" "bootMenu" "enable" ] options) {
      systemd.services.pi4-boot-menu.enable = false;
    }))

    # Bluetooth at the prompt, on any machine with bt-access: nobody can accept a pairing on a
    # locked computer, so any phone pairs there and any keyboard or mouse in pairing mode is
    # paired by itself (bt-autopair). Devices paired here go to the main system (sos-unlock).
    (lib.mkIf (cfg.role == "unlock") (lib.optionalAttrs (lib.hasAttrByPath [ "sos" "bluetooth" "access" "openPairing" ] options) {
      sos.bluetooth.access.openPairing = lib.mkDefault true;
    }))

    (lib.mkIf (cfg.role == "unlock") {
      # (Was: fileSystems."/".device = lib.mkForce "/dev/disk/by-label/${labels.unlock}"; now from sos.disk.)
      boot.loader.generic-extlinux-compatible.configurationLimit = lib.mkForce 3;
      # All four CPUs: this kernel is the main system's too (soft-reboot), so its command line is
      # the main system's (the host's list, plus panic=10 above).
      # (Was, for the kexec hand-over: one CPU, as the Pi's firmware parks the others with spin-
      #  table and arm64 Linux refuses kexec once it started them; and the watchdog kept running
      #  through the kexec:
      #    boot.kernelParams = lib.mkForce [ "nr_cpus=1" "watchdog.stop_on_reboot=0" ];
      #    systemd.settings.Manager.KExecWatchdogSec = "2min";)
      environment.systemPackages = [ sos-unlock ];
      # No phone's internet here (nothing needs it): asking the phone for it raced the phone's own
      # Bluetooth link to the Pi, and the SSH over it dropped (round 2).
      systemd.services.sos-netd.environment.TETHER_CMD = "${pkgs.coreutils}/bin/false";
      # A phone on a USB cable (phone-ssh.nix): the adb key in RAM here (this partition isn't
      # encrypted), so the phone asks "Allow USB debugging?" each time.
      sos.usb.phoneSsh.persistKey = false;
      # When this start began (early, before bluetoothd): Bluetooth pairings newer than it are
      # handed to the main system (sos-unlock).
      systemd.tmpfiles.rules = [ "f /run/sos-unlock-started 0644 root root -" ];

      # Who asks: user `unlock`, whose shell is the prompt. On the serial consoles it logs
      # in by itself; over SSH (port 2222, all networks) without a login password.
      users.users.unlock = { isNormalUser = true; shell = unlock-shell; hashedPassword = ""; };
      security.sudo.extraRules = [ { users = [ "unlock" ]; commands = [ { command = lib.getExe sos-unlock; options = [ "NOPASSWD" ]; } ]; } ];
      services.getty.autologinUser = lib.mkForce "unlock";
      services.openssh = {
        ports = lib.mkForce [ 2222 ];
        hostKeys = lib.mkForce [ { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; } ];
        # Everyone else (izelnakri) with a key only: this system is where the disk password is
        # typed, and the login passwords may be public (the repo) while the hotspot is open; with
        # one, someone on the hotspot could become root here and read the next disk password.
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

      # The screen in use: the prompt full-screen (DisplayLink, else HDMI). tty1 is its own.
      systemd.services.sos-unlock-screen = {
        description = "Disk password prompt on the screen in use";
        unitConfig.StartLimitIntervalSec = 0; # never gives up retrying (see RestartSec)
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-user-sessions.service" "systemd-logind.service" "dlm.service" ];
        wants = [ "systemd-logind.service" ];
        unitConfig.ConditionPathExists = "/dev/tty1";
        environment = { XDG_SESSION_CLASS = "greeter"; XDG_SESSION_TYPE = "wayland"; };
        serviceConfig = {
          # Again and again: no screen yet (one may be plugged in later), or too many wrong tries.
          Restart = "always";
          # 3 s, not 10: on a weak supply the DisplayLink dock comes up late (seen at 39 s), and
          # the prompt is on it within 3 s of the screen, not 10. (A check costs nothing.)
          RestartSec = 3;
          User = "unlock";
          ExecStart = "${import ./kiosk.nix { inherit pkgs; } { name = "sos-unlock-screen"; fontSize = 20; }}/bin/sos-unlock-screen ${lib.getExe unlock-shell}";
          PAMName = "login";
          TTYPath = "/dev/tty1";
          TTYReset = "yes";
          TTYVHangup = "yes";
        };
      };
      users.users.unlock.extraGroups = [ "video" "input" ];
      # (Was: the prompt as a oneshot before getty@tty1, the console asking once it ended. A prompt
      #  that waits for a password never ends, and held up the boot.)
      systemd.services."getty@tty1".enable = false;
      systemd.services."autovt@tty1".enable = false;
    })
  ]);
}
