# Root filesystem of izels-pi4: ext4 (default, verified on the real Pi) or btrfs.
#
#   pi4.rootFs = "ext4";   # stock nixpkgs ext4 image + stock first-boot resize2fs
#   pi4.rootFs = "btrfs";  # zstd-compressed btrfs, built with ./make-btrfs-fs.nix (root-owned
#                          # files, see the "pi4:" comment there) + a btrfs first-boot resize
#
# btrfs layout: /home, /nix and /.snapshots are their own subvolumes inside the root one.
# A read-only snapshot of /home is taken daily (the last 7 kept, `sos-snapshot` takes one now);
# snapshots share unchanged data, so they cost only what changed. Backup to another disk or
# machine: `btrfs send /.snapshots/home-<date> | ssh host btrfs receive /backups`.
#
# flake.nix builds both: `izels-pi4-image-ext4` and `izels-pi4-image-btrfs` (and -full). Deploys
# (nixosConfigurations.izels-pi4 / izels-pi4-cross) must use the same value as the card that's in the Pi.
{ config, lib, options, pkgs, ... }:
let
  cfg = config.pi4;
  btrfs = cfg.rootFs == "btrfs";
  keep = 7;
  btrfsExe = lib.getExe' pkgs.btrfs-progs "btrfs";
  # `sudo sos-snapshot`: snapshot /home now (also before anything risky); prunes to the last 7.
  snapshot = pkgs.writeShellScriptBin "sos-snapshot" ''
    set -euo pipefail
    # Cards flashed before the subvolume layout have /home as a plain directory: nothing to do.
    if [ "$(stat -c %i /home)" != 256 ]; then
      echo "/home is not a btrfs subvolume on this card (older image): no snapshot" >&2
      exit 0
    fi
    mkdir -p /.snapshots
    name="/.snapshots/home-$(date +%Y-%m-%d_%H%M%S)"
    ${btrfsExe} subvolume snapshot -r /home "$name"
    ls -1d /.snapshots/home-* | sort | head -n -${toString keep} | while read -r old; do
      ${btrfsExe} subvolume delete "$old"
    done
  '';
in
{
  options.pi4.bootDisk = lib.mkOption {
    type = lib.types.enum [ "sd" "usb" ];
    default = "sd";
    description = ''
      The disk this system boots from: the SD card, or the USB drive (the backup copy that boots
      when the card is out). Own labels and UUID each, so with both plugged in nothing mounts the
      other's partitions.
    '';
  };
  options.pi4.diskLabels = lib.mkOption {
    readOnly = true;
    default = if cfg.bootDisk == "usb"
      then { root = "NIXOS_USB"; firmware = "FIRMWAREUSB"; uuid = "44444444-4444-4444-8888-888888888889"; crypt = "CRYPT_USB"; unlock = "UNLOCK_USB"; }
      else { root = "NIXOS_SD"; firmware = "FIRMWARE"; uuid = "44444444-4444-4444-8888-888888888888"; crypt = "CRYPT_SD"; unlock = "UNLOCK_SD"; };
    description = "Filesystem labels (and root UUID) of the boot disk, from pi4.bootDisk; crypt + unlock: the encrypted layout (encryption.nix).";
  };

  options.pi4.rootFs = lib.mkOption {
    type = lib.types.enum [ "ext4" "btrfs" ];
    default = "ext4";
    description = "Root filesystem type of the Pi's SD card.";
  };

  config = lib.mkMerge [
    # Without a declared layout (sos.disk, modules/disk.nix: the encrypted one), the image's.
    (lib.mkIf (!(config.sos.disk.enable or false)) {
      fileSystems."/" = {
        device = "/dev/disk/by-label/${cfg.diskLabels.root}";
        fsType = lib.mkForce cfg.rootFs; # mkForce: sd-image.nix also sets it (ext4)
        options = if btrfs then [ "compress=zstd" "noatime" ] else [ "noatime" ];
      };
    })

    (lib.mkIf btrfs {
      environment.systemPackages = [ snapshot ];
      systemd.services.home-snapshot = {
        description = "Read-only btrfs snapshot of /home (keeps the last ${toString keep})";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe snapshot;
          Nice = 19;
          IOSchedulingClass = "idle";
        };
      };
      systemd.timers.home-snapshot = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true; # catch up after the Pi was off
          RandomizedDelaySec = "1h";
        };
      };

      boot.supportedFilesystems = [ "btrfs" ];
      boot.initrd.supportedFilesystems = [ "btrfs" ];

      # The stock sd-image expansion calls resize2fs (ext4 only): grow partition + btrfs here.
      # Device/partition come from sysfs, not lsblk (lsblk's PKNAME/PARTN come from the udev
      # database, which may not have the disk yet this early -> empty partNum).
      systemd.services.expand-root-partition = {
        description = "Expand Raspberry Pi btrfs root partition";
        unitConfig = {
          DefaultDependencies = false;
          ConditionPathExists = "/nix-path-registration";
        };
        wantedBy = [ "sysinit.target" ];
        before = [ "sysinit.target" "shutdown.target" "register-nix-paths.service" ];
        after = [ "local-fs.target" ];
        conflicts = [ "shutdown.target" ];
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -euo pipefail
          rootPart="$(${lib.getExe' pkgs.util-linux "findmnt"} -nvo SOURCE /)"
          sys="/sys/class/block/$(basename "$rootPart")"
          partNum="$(cat "$sys/partition")"
          bootDevice="/dev/$(basename "$(readlink -f "$sys/..")")"
          echo "expanding $rootPart (partition $partNum of $bootDevice)"
          echo ",+," | ${lib.getExe' pkgs.util-linux "sfdisk"} -N"$partNum" --no-reread "$bootDevice"
          # --no-reread also makes sfdisk skip its fsync: the new table stayed in the page cache
          # (the kernel used it, btrfs grew to the whole card) but never reached the card. After
          # a reboot the root partition was 5.6 GB again under a 58 GB btrfs: unmountable. Flush,
          # then check the table on the card itself (O_DIRECT, past any cache) before growing btrfs.
          sync
          ${lib.getExe' pkgs.util-linux "blockdev"} --flushbufs "$bootDevice"
          ${lib.getExe' pkgs.parted "partprobe"} "$bootDevice"
          kernel=$(cat "$sys/size")
          # MBR entry N: 16 bytes from offset 446; its sector count is the 4 bytes at +12.
          ondisk=$(${lib.getExe' pkgs.coreutils "dd"} if="$bootDevice" bs=512 count=1 iflag=direct status=none |
            ${lib.getExe' pkgs.coreutils "od"} -An -tu4 -j $(( 446 + (partNum - 1) * 16 + 12 )) -N4 | tr -d ' ')
          if [ "$ondisk" != "$kernel" ]; then
            echo "partition table on the card ($ondisk sectors) != kernel ($kernel): not growing btrfs"
            exit 1
          fi
          ${lib.getExe' pkgs.btrfs-progs "btrfs"} filesystem resize max /
        '';
      };
    })

    # Only when building an SD image (sd-image module imported): its labels.
    (lib.optionalAttrs (options ? sdImage) {
      sdImage = {
        rootVolumeLabel = cfg.diskLabels.root;
        firmwarePartitionName = cfg.diskLabels.firmware;
        rootPartitionUUID = cfg.diskLabels.uuid;
      };
    })
    # Only when building an SD image (sd-image module imported).
    (lib.optionalAttrs (options ? sdImage) (lib.mkIf btrfs {
      sdImage = {
        rootFilesystemCreator = ./make-btrfs-fs.nix;
        expandOnBoot = false;
      };
    }))
  ];
}
