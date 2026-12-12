# The disk layout of an sos device, declared once (disko): what gets partitioned and formatted,
# and what NixOS mounts (fileSystems + /boot come from here when it's on).
#
#   table = true (a whole disk: the Pi's SD card or USB drive)        table = false (a phone: one
#     firmware  FAT     /boot (the Pi's firmware reads it via MBR)     existing partition, e.g.
#     unlock    ext4    the small system that asks for the password    by-partlabel/userdata,
#     root      LUKS2 → btrfs: /, /home, /nix, /.snapshots             becomes LUKS2 → btrfs)
#
# firmware / unlock are left out with size = null; encrypt = false: btrfs straight on the
# partition. `mount` says which system this configuration is: the one on root, or the unlock one.
#
# Writing a disk (erases it): the format script, with `device` pointing at it:
#   nix build .#nixosConfigurations.<host>.config.system.build.formatScript   (scripts/pi4-encrypt.sh)
# Booted systems find partitions by their GPT names (labels), never by device: the same layout on
# two disks plugged in at once needs different labels (the Pi: *_SD vs *_USB).
{ config, lib, inputs, ... }:
let
  cfg = config.sos.disk;
  onRoot = cfg.mount == "root";
  btrfs = {
    type = "btrfs";
    extraArgs = [ "-L" cfg.root.label ];
    mountpoint = if onRoot then "/" else null;
    mountOptions = [ "compress=zstd" "noatime" ];
    # Inside the top-level one (not mounted on their own): /home snapshots + backs up by itself.
    subvolumes = lib.genAttrs cfg.root.subvolumes (_: { });
    # btrfs makes a new subvolume's top directory root-only (700): /nix like that, no account but
    # root can run anything from the store (seen on the Pi's encrypted USB drive: every service with
    # its own user, the desktop and logins failed with "Permission denied"). /nix and /home as
    # any NixOS has them; .snapshots stays private. (The main system's activation checks it too.)
    postCreateHook = ''
      (
        m=$(mktemp -d)
        mount "$device" "$m" -o subvol=/
        for d in nix home; do [ ! -d "$m/$d" ] || chmod 0755 "$m/$d"; done
        umount "$m"; rmdir "$m"
      )
    '';
  };
  root =
    if cfg.root.encrypt then {
      type = "luks";
      name = cfg.root.mapper;
      passwordFile = cfg.passwordFile; # formatting only
      extraFormatArgs = [ "--type" "luks2" "--label" cfg.root.cryptLabel ];
      settings.allowDiscards = true;
      initrdUnlock = false; # the device's own module says how it's unlocked (encryption.nix)
      content = btrfs;
    } else btrfs;
in
{
  imports = [ inputs.disko.nixosModules.disko ];

  options.sos.disk = {
    enable = lib.mkEnableOption "the declared disk layout (disko)";
    device = lib.mkOption {
      type = lib.types.str;
      default = "/dev/sos-disk";
      description = "The disk (or, table = false, the partition) while it is being written; scripts link it to the real one.";
    };
    table = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Partition the whole disk (GPT). false: the device is one existing partition, all of it root.";
    };
    mount = lib.mkOption {
      type = lib.types.enum [ "root" "unlock" ];
      default = "root";
      description = "Which system this is: the one on root, or the unlock one (on its own partition).";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      default = "/run/sos-disk/password";
      description = "Where the format script reads the disk password from (written + deleted by the script calling it).";
    };
    firmware = {
      size = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; example = "1G"; };
      label = lib.mkOption { type = lib.types.str; default = "FIRMWARE"; };
      mbr = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Also in a hybrid MBR, bootable (the Raspberry Pi firmware reads MBR).";
      };
    };
    unlock = {
      size = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; example = "6G"; };
      label = lib.mkOption { type = lib.types.str; default = "UNLOCK"; };
    };
    root = {
      label = lib.mkOption { type = lib.types.str; default = "NIXOS"; description = "btrfs label (and GPT name without encryption)."; };
      encrypt = lib.mkOption { type = lib.types.bool; default = true; };
      cryptLabel = lib.mkOption { type = lib.types.str; default = "CRYPT"; description = "LUKS label and GPT name."; };
      mapper = lib.mkOption { type = lib.types.str; default = "sos-root"; };
      subvolumes = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ "/home" "/nix" "/.snapshots" ]; };
    };
  };

  config = lib.mkIf cfg.enable {
    disko.devices.disk.sos = {
      type = "disk";
      inherit (cfg) device;
      content =
        if !cfg.table then root
        else {
          type = "gpt";
          efiGptPartitionFirst = false; # MBR entry 1 is the firmware partition
          partitions =
            lib.optionalAttrs (cfg.firmware.size != null) {
              firmware = {
                priority = 1;
                label = cfg.firmware.label;
                type = "0700"; # basic data: FAT the Pi firmware and U-Boot both read
                inherit (cfg.firmware) size;
                attributes = [ 2 ]; # legacy BIOS bootable: U-Boot looks here first
                hybrid = lib.mkIf cfg.firmware.mbr { mbrPartitionType = "0x0c"; mbrBootableFlag = true; };
                content = {
                  type = "filesystem";
                  format = "vfat";
                  extraArgs = [ "-F" "32" "-n" cfg.firmware.label ];
                  mountpoint = "/boot";
                  mountOptions = [ "umask=0077" ];
                };
              };
            }
            // lib.optionalAttrs (cfg.unlock.size != null) {
              unlock = {
                priority = 2;
                label = cfg.unlock.label;
                inherit (cfg.unlock) size;
                content = {
                  type = "filesystem";
                  format = "ext4";
                  extraArgs = [ "-L" cfg.unlock.label ];
                  mountpoint = if onRoot then null else "/";
                  mountOptions = [ "noatime" ];
                };
              };
            }
            // {
              root = {
                priority = 3;
                label = if cfg.root.encrypt then cfg.root.cryptLabel else cfg.root.label;
                size = "100%";
                content = root;
              };
            };
        };
    };
  };
}
