# The Fairphone's storage (round 13): two NixOS systems, your storage and Time-Machine-like backups.
#
#   UFS (the phone's own flash)       userdata  LUKS2 "CRYPT_FP6"     → btrfs: the default system
#   microSD  p1 FP6BOOT  FAT 256 MB   the card system's boot.img (fastboot flash boot it, any FP6)
#            p2 CRYPT_FP6_SD   50 GB  LUKS2 → btrfs: the second system (sos-boot sd)
#            p3 CRYPT_FP6_DATA 50 GB  LUKS2 → btrfs: /storage (~/Storage): yours, outside NixOS
#            p4 CRYPT_FP6_BACKUP rest LUKS2 → btrfs: /backups, a snapshot of / and /home every day
#
# One password, one prompt: unl0kr's on-screen keyboard (buffybox, postmarketOS's) in the initrd
# unlocks the running system's root; the card's other partitions open after it with a key file
# kept on both roots (/etc/sos/fp6-sd.key, root-only, itself encrypted at rest).
#
# Inside each root, btrfs subvolumes: @ (/), @home, @nix, @snapshots (the local side of the
# incremental backups). /nix isn't backed up: the flake rebuilds it.
#
# Booting: the bootloader (ABL) only starts boot_a/boot_b on UFS, never a card, so "boot from the
# card" = its boot image in boot_a: `sos-boot sd` (and `sos-boot ufs` back), through
# sos-fp6-install's checks. On a new phone: fastboot flash boot FP6BOOT/boot.img from a computer.
#
#   sos-backup            take today's snapshots now (the timer does it daily, Persistent)
#   ls /backups/home      2026-12-11_Fri_0300  2026-12-12_Sat_0300  ...  latest -> ...
#   sos-fp6-storage       the format/install steps (INSTALL.md, "Storage"); erases what it names
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6.storage;
  inherit (import ../../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = true; }) sos-fp6-install;
  keyFile = "/etc/sos/fp6-sd.key";
  btrfsOpts = [ "compress=zstd:1" "noatime" ];
  sub = dev: s: extra: { device = dev; fsType = "btrfs"; options = [ "subvol=${s}" ] ++ btrfsOpts ++ extra; };
  self = if cfg.root == "ufs" then "/dev/mapper/fp6-ufs" else "/dev/mapper/fp6-sd";

  sos-backup = pkgs.writeShellApplication {
    name = "sos-backup";
    runtimeInputs = with pkgs; [ btrfs-progs coreutils util-linux gnugrep findutils gawk ];
    text = ''
      # Today's read-only snapshots of / and /home, sent to /backups incrementally (btrfs send -p:
      # only what changed since the last one). Browse them like folders: /backups/home/<date>/...
      # Kept: every day for 31 days, then the first of each month; the oldest go first when the
      # card is over 95 % full. (sos-backup --list: what's there.)
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      # (SOS_BACKUP_*: the tests' stand-ins for the paths and today's name.)
      dst=''${SOS_BACKUP_DIR:-/backups} snaps=''${SOS_BACKUP_SNAPSHOTS:-/.snapshots}
      src_home=''${SOS_BACKUP_HOME:-/home} src_system=''${SOS_BACKUP_SYSTEM:-/}
      if [ "''${1:-}" = --list ]; then
        for k in home system; do
          echo "$k:"
          for d in "$dst/$k"/*; do if [ -e "$d" ]; then echo "  ''${d##*/}"; fi; done
        done
        df -h "$dst" | tail -1; exit 0
      fi
      mountpoint -q "$dst" || { echo "sos-backup: $dst isn't mounted (no card?): skipped"; exit 0; }
      name=''${SOS_BACKUP_NAME:-$(date +%Y-%m-%d_%a_%H%M)}
      # The dated snapshots in a folder, oldest first (a glob: sorted; `latest` is a link, skipped).
      # A subvolume's UUID ("" or Received), and whether a received copy is whole (read-only with
      # a received UUID).
      uuid() { btrfs subvolume show "$1" | awk -v k="''${2:+$2 }UUID:" '{ l=$0; sub(/^[ \t]+/, "", l) } index(l, k) == 1 { print $NF; exit }'; }
      complete() { [ "$(uuid "$1" Received)" != "-" ] && [ -n "$(uuid "$1" Received)" ] && [ "$(btrfs property get -ts "$1" ro)" = "ro=true" ]; }
      failed=""
      names() { local d; for d in "$1"/[0-9][0-9][0-9][0-9]-*; do [ -d "$d" ] && [ ! -L "$d" ] && echo "''${d##*/}"; done; return 0; }
      for k in home system; do
        if [ $k = home ]; then src=$src_home; else src=$src_system; fi
        mkdir -p "$snaps/$k" "$dst/$k"
        [ -e "$dst/$k/$name" ] && { echo "$k: $name already there"; continue; }
        btrfs subvolume snapshot -r "$src" "$snaps/$k/$name" >/dev/null
        # A receive that didn't finish (2026-12-13, "crc32c mismatch in command" at 03:00) is no
        # copy: away, else every next run builds on it and fails. Only that: a writable copy
        # without a received UUID of a snapshot still here (the one being sent). Anything else on
        # the card stays, whatever it is.
        for p in $(names "$snaps/$k"); do
          [ "$p" = "$name" ] && continue
          [ -d "$dst/$k/$p" ] && ! complete "$dst/$k/$p" && [ "$(btrfs property get -ts "$dst/$k/$p" ro)" = "ro=false" ] || continue
          btrfs subvolume delete -c "$dst/$k/$p" >/dev/null; echo "$k: removed $p (unfinished)"
        done
        # The parent: the newest local snapshot the card has a complete copy of (its received UUID
        # is the local one's UUID).
        parent=""
        for p in $(names "$snaps/$k" | sort -r); do
          [ "$p" != "$name" ] && [ -d "$dst/$k/$p" ] && [ "$(uuid "$dst/$k/$p" Received)" = "$(uuid "$snaps/$k/$p")" ] && { parent=$p; break; }
        done
        # Once more if it fails (the stream broken on the way): the unfinished copy away first.
        sent=""
        for try in 1 2; do
          if [ -n "$parent" ]; then
            btrfs send -q -p "$snaps/$k/$parent" "$snaps/$k/$name" | btrfs receive -q "$dst/$k" && sent=1
          else
            btrfs send -q "$snaps/$k/$name" | btrfs receive -q "$dst/$k" && sent=1
          fi
          [ -n "$sent" ] && complete "$dst/$k/$name" && break
          sent=""
          if [ -d "$dst/$k/$name" ]; then btrfs subvolume delete -c "$dst/$k/$name" >/dev/null; fi
          echo "$k: $name didn't arrive whole (try $try)"
        done
        [ -n "$sent" ] || { btrfs subvolume delete -c "$snaps/$k/$name" >/dev/null; echo "$k: failed"; failed=1; continue; }
        ln -sfn "$name" "$dst/$k/latest"
        echo "$k: $name''${parent:+ (changes since $parent)}"
        # Locally only the newest is needed (the next one's parent).
        for p in $(names "$snaps/$k"); do
          [ "$p" = "$name" ] || btrfs subvolume delete -c "$snaps/$k/$p" >/dev/null
        done
        # Thinning: older than 31 days and not the month's first.
        cutoff=$(date -d '31 days ago' +%Y-%m-%d)
        seen=""
        for p in $(names "$dst/$k"); do
          m=''${p:0:7}
          if [[ "$p" < "$cutoff" ]] && [[ " $seen " == *" $m "* ]]; then
            btrfs subvolume delete -c "$dst/$k/$p" >/dev/null && echo "$k: thinned $p"
          fi
          seen="$seen $m"
        done
      done
      # Full card: the oldest first (never the newest).
      while [ "$(df --output=pcent "$dst" | tail -1 | tr -dc 0-9)" -gt 95 ]; do
        old=$( { names "$dst/home"; names "$dst/system"; } | sort | head -1)
        [ -n "$old" ] && [ "$(names "$dst/home" | wc -l)" -gt 1 ] || break
        for k in home system; do [ -d "$dst/$k/$old" ] && btrfs subvolume delete -c "$dst/$k/$old" >/dev/null; done
        echo "card full: removed $old"
      done
      [ -z "$failed" ]
    '';
  };

  # The other system's boot image into boot_a (sos-fp6-install's checks: running slot, size,
  # an Android boot image there, read back). Opens the other root with the shared key file.
  sos-boot = pkgs.writeShellApplication {
    name = "sos-boot";
    runtimeInputs = with pkgs; [ cryptsetup util-linux coreutils systemd sos-fp6-install ];
    text = ''
      # sos-boot            which system runs
      # sos-boot sd|ufs     the card's / the phone's system from the next boot on (then reboot)
      # (read at run time: a sos-boot from another system's store, e.g. the one just installed, would
      #  otherwise take its own root for the running one and re-flash the running image)
      # running=${cfg.root}
      running=$(cat /etc/sos-fp6-root 2>/dev/null || echo ${cfg.root})
      want=''${1:-}
      [ -n "$want" ] || { echo "running: the $running system (sos-boot sd|ufs switches)"; exit 0; }
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      case "$want" in
        ufs) part=/dev/disk/by-partlabel/userdata;;
        sd)  part=/dev/disk/by-partlabel/CRYPT_FP6_SD;;
        *)   echo "usage: sos-boot [sd|ufs]" >&2; exit 2;;
      esac
      if [ "$want" = "$running" ]; then
        img=/boot/fp6/boot.img
      elif [ -s "/mnt/sos-$want/boot/fp6/boot.img" ]; then
        img=/mnt/sos-$want/boot/fp6/boot.img # (open already: sos-fp6-storage install just put it there)
      else
        [ -b "$part" ] || { echo "sos-boot: no $part" >&2; exit 1; }
        m=/run/sos-boot/$want; mkdir -p "$m"
        cryptsetup open --readonly --key-file ${keyFile} "$part" "sos-boot-$want"
        trap 'umount "$m" 2>/dev/null; cryptsetup close "sos-boot-$want"' EXIT
        mount -o ro,subvol=@ "/dev/mapper/sos-boot-$want" "$m"
        img=$m/boot/fp6/boot.img
      fi
      [ -s "$img" ] || { echo "sos-boot: the $want system has no boot image ($img)" >&2; exit 1; }
      SOS_FP6_DIR=/run/sos-boot/img SOS_FP6_FLASH=1 sos-fp6-install --image "$img"
      echo "the $want system starts at the next boot: systemctl reboot"
    '';
  };

  # xkeyboard-config with the US layout only (and what it includes): unl0kr's initrd keyboard data.
  # The build compiles the default keymap against it, so a missing include fails here, not at boot.
  xkbUs = pkgs.runCommand "xkeyboard-config-us" { nativeBuildInputs = [ pkgs.libxkbcommon ]; } ''
    src=${pkgs.xkeyboard_config}/share/X11/xkb d=$out/share/X11/xkb
    mkdir -p $d/rules $d/symbols; ln -s share $out/etc
    cp -r $src/keycodes $src/types $src/compat $d/
    cp $src/rules/evdev $d/rules/
    for s in us latin pc inet keypad altwin srvr_ctrl level3 level5 capslock ctrl compose kpdl nbsp \
             eurosign group shift terminate typo rupeesign sun_vndr empty; do
      [ -e $src/symbols/$s ] && cp -r $src/symbols/$s $d/symbols/
    done
    XKB_CONFIG_ROOT=$d xkbcli compile-keymap --rules evdev --model pc105 --layout us > /dev/null
  '';

  # unl0kr against a libxkbcommon whose data is xkbUs (a plugged-in keyboard; the touch keyboard
  # has its own layouts).
  unl0kr = pkgs.buffybox.override {
    libxkbcommon = pkgs.libxkbcommon.overrideAttrs (o: {
      doCheck = false; # (its tests want every layout)
      mesonFlags = map (f: if lib.hasPrefix "-Dxkb-config-root=" f then "-Dxkb-config-root=${xkbUs}/etc/X11/xkb" else f) o.mesonFlags;
    });
  };

  # The steps that write disks. Each names what it erases and wants it typed back.
  sos-fp6-storage = pkgs.writeShellApplication {
    name = "sos-fp6-storage";
    runtimeInputs = with pkgs; [ cryptsetup btrfs-progs gptfdisk parted dosfstools util-linux coreutils rsync nix nixos-install-tools e2fsprogs systemd ];
    text = ''
      # sos-fp6-storage ufs-format                      erase userdata: LUKS2 + btrfs (password on stdin)
      # sos-fp6-storage sd-format DEVICE                erase the card: FP6BOOT, SD, DATA, BACKUP
      # sos-fp6-storage install ufs|sd SYSTEM           SYSTEM (a store path) onto that root
      # sos-fp6-storage copy ufs|sd                     this system's /home and state onto that root
      # sos-fp6-storage unlock-format                   erase Android's `super`: ext4 FP6_UNLOCK, the
      #                                                 unlock system's (the next rebuild installs it)
      # Password: the first line of stdin (never an argument: ps would show it).
      [ "$(id -u)" = 0 ] || { echo "as root" >&2; exit 1; }
      key=${keyFile}
      readpw() { IFS= read -r pw; [ -n "$pw" ] || { echo "the password on stdin" >&2; exit 1; }; }
      newkey() { [ -s "$key" ] || { mkdir -p "$(dirname "$key")"; head -c 4096 /dev/urandom > "$key"; chmod 0400 "$key"; }; }
      luks() { # luks PART LABEL MAPPER
        printf '%s' "$pw" | cryptsetup luksFormat -q --type luks2 --label "$2" "$1" -
        printf '%s' "$pw" | cryptsetup luksAddKey -q "$1" "$key" --key-file -
        cryptsetup open --allow-discards --key-file "$key" "$1" "$3"
      }
      subvols() { # subvols DEV
        m=$(mktemp -d); mount "$1" "$m"
        for s in @ @home @nix @snapshots; do btrfs subvolume create "$m/$s" >/dev/null; done
        chmod 0755 "$m/@nix" "$m/@home"; umount "$m"; rmdir "$m"
      }
      target() { # target ufs|sd -> /mnt/sos-<x> with the subvolumes mounted
        local d=/dev/mapper/fp6-$1 t=/mnt/sos-$1 p
        [ -b "$d" ] || { p=$([ "$1" = ufs ] && echo /dev/disk/by-partlabel/userdata || echo /dev/disk/by-partlabel/CRYPT_FP6_SD)
                         cryptsetup open --allow-discards --key-file "$key" "$p" "fp6-$1"; }
        mkdir -p "$t"; mountpoint -q "$t" || mount -o subvol=@,compress=zstd:1,noatime "$d" "$t"
        for s in home nix .snapshots; do mkdir -p "$t/$s"; mountpoint -q "$t/$s" || mount -o "subvol=@''${s#.},compress=zstd:1,noatime" "$d" "$t/$s"; done
        echo "$t"
      }
      case "''${1:-}" in
        ufs-format)
          p=/dev/disk/by-partlabel/userdata
          [ -b "$p" ] || { echo "no $p" >&2; exit 1; }
          ! findmnt -S "$(readlink -f $p)" >/dev/null || { echo "$p is mounted" >&2; exit 1; }
          readpw; newkey
          wipefs -aq "$p"; luks "$p" CRYPT_FP6 fp6-ufs
          mkfs.btrfs -q -f -L NIXOS_FP6_UFS /dev/mapper/fp6-ufs; subvols /dev/mapper/fp6-ufs
          echo "userdata: LUKS2 CRYPT_FP6 → btrfs NIXOS_FP6_UFS (@ @home @nix @snapshots)";;
        sd-format)
          dev=''${2:?sd-format DEVICE (the card, e.g. /dev/mmcblk0)}
          case "$dev" in /dev/mmcblk*|/dev/sd*) ;; *) echo "$dev: not a card or USB disk" >&2; exit 1;; esac
          ! lsblk -nro MOUNTPOINTS "$dev" | grep -q . || { echo "$dev has mounted partitions" >&2; exit 1; }
          readpw; newkey
          sgdisk -Z "$dev" >/dev/null
          # (SOS_FP6_SD_SIZE / SOS_FP6_DATA_SIZE: smaller cards, and the tests.)
          sgdisk -n1:0:+256M -t1:0700 -c1:FP6BOOT \
                 -n2:0:+"''${SOS_FP6_SD_SIZE:-50G}"   -t2:8309 -c2:CRYPT_FP6_SD \
                 -n3:0:+"''${SOS_FP6_DATA_SIZE:-50G}" -t3:8309 -c3:CRYPT_FP6_DATA \
                 -n4:0:0     -t4:8309 -c4:CRYPT_FP6_BACKUP "$dev" >/dev/null
          partprobe "$dev"; udevadm settle
          # By their GPT names (any device naming; the card is the only disk carrying them).
          pp() { local n; n=$(sgdisk -i "$1" "$dev" | sed -n "s/^Partition name: '\(.*\)'/\1/p"); readlink -f "/dev/disk/by-partlabel/$n"; }
          mkfs.vfat -F 32 -n FP6BOOT "$(pp 1)" >/dev/null
          luks "$(pp 2)" CRYPT_FP6_SD fp6-sd; mkfs.btrfs -q -f -L NIXOS_FP6_SD /dev/mapper/fp6-sd; subvols /dev/mapper/fp6-sd
          luks "$(pp 3)" CRYPT_FP6_DATA fp6-data; mkfs.btrfs -q -f -L FP6_DATA /dev/mapper/fp6-data
          luks "$(pp 4)" CRYPT_FP6_BACKUP fp6-backup; mkfs.btrfs -q -f -L FP6_BACKUP /dev/mapper/fp6-backup
          m=$(mktemp -d); mount /dev/mapper/fp6-data "$m"; chown 1000:100 "$m"; umount "$m"; rmdir "$m"
          echo "$dev: FP6BOOT 256M, CRYPT_FP6_SD 50G, CRYPT_FP6_DATA 50G, CRYPT_FP6_BACKUP rest";;
        install)
          w=''${2:?install ufs|sd SYSTEM}; sys=''${3:?install ufs|sd SYSTEM}
          t=$(target "$w")
          nix copy --no-check-sigs --to "$t" "$sys"
          nixos-install --root "$t" --system "$sys" --no-root-passwd --no-channel-copy --no-bootloader
          install -Dm0400 "$key" "$t$key"
          # Its boot image, where sos-boot and a computer find it (no flashing here):
          SOS_FP6_DIR="$t/boot/fp6" SOS_FP6_FLASH="" ${sos-fp6-install}/bin/sos-fp6-install "$sys"
          if [ "$w" = sd ]; then
            b=/dev/disk/by-partlabel/FP6BOOT; bm=$(mktemp -d); mount "$b" "$bm"
            cp "$t/boot/fp6/boot.img" "$bm/boot.img"; umount "$bm"; rmdir "$bm"
          fi
          echo "$sys installed on $w";;
        copy)
          w=''${2:?copy ufs|sd}; t=$(target "$w")
          # Waydroid mounts its Android images under /var/lib/waydroid/rootfs while it runs:
          # stop it, and -x (one filesystem) never descends into a mount anyway.
          waydroid session stop >/dev/null 2>&1 || true; systemctl stop waydroid-container 2>/dev/null || true
          rm -rf "$t/var/lib/waydroid/rootfs"   # (a copy of the mounted images an earlier run left)
          rsync -aHAXx --info=stats1 /home/ "$t/home/"
          for d in /var/lib /etc/ssh /etc/NetworkManager/system-connections /etc/machine-id; do
            [ -e "$d" ] || continue; mkdir -p "$t$(dirname $d)"
            # (rootfs/*, not rootfs/: the empty directory is how Waydroid knows it's initialized;
            # without it the card's Waydroid said "not initialized", round 14.)
            rsync -aHAXx --exclude=/lib/systemd/coredump --exclude='/lib/waydroid/rootfs/*' "$d" "$t$(dirname $d)/"
          done
          [ ! -d /var/lib/waydroid ] || mkdir -p "$t/var/lib/waydroid/rootfs"
          echo "/home, /var/lib, ssh host keys, Wi-Fi networks and machine-id copied to $w";;
        unlock-format)
          # Android's dynamic partitions (system, vendor, product...) live in `super`: erased here
          # (Android can't start with NixOS on boot_a anyway; Fairphone's factory image restores
          # it: images/super.img). Its partition entry (GPT) stays as it is.
          p=/dev/disk/by-partlabel/super
          [ -b "$p" ] || { echo "no $p" >&2; exit 1; }
          ! findmnt -S "$(readlink -f $p)" >/dev/null || { echo "$p is mounted" >&2; exit 1; }
          [ "''${2:-}" = --yes ] || { echo "erases Android's system ($p): sos-fp6-storage unlock-format --yes" >&2; exit 1; }
          wipefs -aq "$p"; mkfs.ext4 -q -F -L FP6_UNLOCK "$p"
          echo "super: ext4 FP6_UNLOCK (the unlock system's; installed at the next rebuild)";;
        *) sed -n '2,8p' "$0" | sed 's/^ *# //'; exit 2;;
      esac
    '';
  };
in
{
  # (our own unl0kr setup below, with the US-only keyboard data)
  disabledModules = [ "system/boot/unl0kr.nix" ];

  options.sos.fp6.storage.root = lib.mkOption {
    type = lib.types.enum [ "image" "ufs" "sd" ];
    default = "image";
    description = ''
      Which root this system is: "ufs" (userdata, the default system), "sd" (the card's second
      system), or "image" (the first-install card image, sd-image.nix: phase 1 of INSTALL.md).
    '';
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = [ sos-fp6-storage sos-backup sos-boot ];
      # Which root this is, for `make fp6-deploy` (it builds the matching system).
      environment.etc."sos-fp6-root".text = cfg.root;
    }

    (lib.mkIf (cfg.root != "image") {
      boot.initrd.luks.devices = {
        fp6-ufs = lib.mkIf (cfg.root == "ufs") { device = "/dev/disk/by-partlabel/userdata"; allowDiscards = true; };
        fp6-sd = lib.mkIf (cfg.root == "sd") { device = "/dev/disk/by-partlabel/CRYPT_FP6_SD"; allowDiscards = true; };
      };
      # What LUKS2 here uses (aes-xts, sha256; built in) + cryptsetup's kernel API. NixOS's default
      # list also has blowfish, serpent, twofish..., which this kernel doesn't build (round 13: the
      # initrd's module set failed on "Module blowfish not found").
      boot.initrd.luks.cryptoModules = [ "aes" "xts" "sha256" "sha512" "cbc" "dm_crypt" "af_alg" "algif_skcipher" "algif_hash" ];
      # The password prompt with a touch keyboard (and any USB/Bluetooth-less keyboard on OTG):
      # unl0kr (buffybox), as NixOS's boot.initrd.unl0kr sets it up, but with only the US keyboard
      # data. That module puts the whole xkeyboard-config (11.5 MB) into the initrd on its own,
      # whatever libxkbcommon points at, and the initrd then outgrew what the bootloader starts
      # (pkgs/fairphone-fp6/tools.nix, maxRamdisk; round 13b). So the module is off
      # (disabledModules, below) and this is its config with xkbUs.
      # boot.initrd.unl0kr = {
      #   enable = true;
      #   settings = { general.animations = false; theme.default = "pmos-dark"; keyboard.autohide = false; };
      # };
      boot.initrd.systemd = {
        contents."/etc/unl0kr.conf".source = (pkgs.formats.ini { }).generate "unl0kr.conf" {
          general.animations = false; # (battery, and the first frame sooner)
          theme.default = "pmos-dark";
          keyboard.autohide = false;
        };
        storePaths = [
          pkgs.libinput pkgs.libinput.out xkbUs
          (lib.getExe' unl0kr "unl0kr") "${unl0kr}/libexec/unl0kr-agent"
        ];
        packages = [ unl0kr ];
        paths.unl0kr-agent.wantedBy = [ "local-fs-pre.target" ];
      };
      boot.supportedFilesystems = [ "btrfs" ];
      fileSystems = {
        "/" = sub self "@" [ ];
        "/home" = sub self "@home" [ ];
        "/nix" = sub self "@nix" [ ];
        "/.snapshots" = sub self "@snapshots" [ ];
        "/storage" = { device = "/dev/mapper/fp6-data"; fsType = "btrfs"; options = btrfsOpts ++ [ "nofail" "x-systemd.device-timeout=10s" ]; };
        "/backups" = { device = "/dev/mapper/fp6-backup"; fsType = "btrfs"; options = btrfsOpts ++ [ "nofail" "x-systemd.device-timeout=10s" ]; };
      };
      # The card's data and backups: after the root, with the key file (no second prompt); no
      # card, no wait (nofail).
      environment.etc.crypttab.text = ''
        fp6-data   /dev/disk/by-partlabel/CRYPT_FP6_DATA   ${keyFile} luks,discard,nofail,x-systemd.device-timeout=10s
        fp6-backup /dev/disk/by-partlabel/CRYPT_FP6_BACKUP ${keyFile} luks,discard,nofail,x-systemd.device-timeout=10s
      '';
      systemd.tmpfiles.rules = [ "L+ /home/izelnakri/Storage - - - - /storage" "L+ /home/izelnakri/Backups - - - - /backups" ];
      services.btrfs.autoScrub = { enable = true; interval = "monthly"; fileSystems = [ "/" ]; };
    })

    (lib.mkIf (cfg.root == "ufs") {
      systemd.services.sos-backup = {
        description = "Daily snapshots of / and /home onto the card (/backups)";
        unitConfig.RequiresMountsFor = [ "/backups" ];
        unitConfig.ConditionPathIsMountPoint = "/backups";
        serviceConfig = { Type = "oneshot"; ExecStart = "${sos-backup}/bin/sos-backup"; Nice = 19; IOSchedulingClass = "idle"; };
      };
      systemd.timers.sos-backup = {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnCalendar = "03:00"; Persistent = true; RandomizedDelaySec = "10min"; };
      };
    })
  ];
}
