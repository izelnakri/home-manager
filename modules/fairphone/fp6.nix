# The Fairphone 6 / 6+ (SM7635 "milos") as a NixOS device: its mainline kernel and firmware, and
# its boot chain, Android's: the bootloader (ABL) loads an Android boot image (kernel, initrd,
# device tree, command line) from the `boot` partition of the active slot. NixOS builds one per
# generation (sos-fp6-bootimg).
#
#   system.build.bootImage   this generation's boot.img: first `fastboot boot` it (from RAM, once:
#                            nothing on the phone changes), then flash it (INSTALL.md)
#   /boot/fp6/boot.img       written at every rebuild (with the one before it, previous.img)
#   sos.fp6.flashOnRebuild   also write it to the running slot's boot partition (off by default)
#   sos.fp6.kernelCcache     compile the kernel through the builder's ccache (hosts/izels-pi4)
#
# Never, anywhere: switching the A/B slot (qbootctl on this phone bricks it: postmarketOS's wiki;
# only Fairphone's repair centre can recover it), or writing any partition but the running slot's
# `boot`. The modem's own partitions (modemst*, fsg, persist) stay Android's.
# Device facts from postmarketOS (pmaports device-fairphone-fp6, deviceinfo): boot image header 2,
# page 4096, the offsets below, DTB qcom/milos-fairphone-fp6, 96 MiB boot partitions.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
  kernel = import ../../pkgs/fairphone-fp6/kernel.nix { inherit (pkgs) linuxManualConfig fetchFromGitHub llvmPackages buildPackages writeShellScript ccache; useCcache = cfg.kernelCcache; };
  firmware = pkgs.callPackage ../../pkgs/fairphone-fp6/firmware.nix { };
  inherit (import ../../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = cfg.flashOnRebuild; }) sos-fp6-bootimg sos-fp6-install dtb;
in
{
  options.sos.fp6 = {
    enable = lib.mkEnableOption "the Fairphone 6 / 6+ hardware and boot chain";
    flashOnRebuild = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        At every rebuild, also write the new boot image to the running slot's `boot` partition (as
        postmarketOS does). Off until a `fastboot boot` of it has worked: then the boot image is
        only in /boot/fp6, for `fastboot flash boot` from a computer.
      '';
    };
    kernelCcache = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Compile the kernel through the compiler cache of the machine that builds it (the Pi:
        programs.ccache), so a retry or a change recompiles only what changed. Changes the kernel
        package, so its first build is a full one that fills the cache. Without the cache (another
        machine) it compiles as before.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
    boot.kernelPackages = pkgs.linuxPackagesFor kernel;
    hardware.deviceTree = { enable = true; name = dtb; };
    hardware.firmware = [ firmware ];
    hardware.enableRedistributableFirmware = true; # (ath11k: Wi-Fi's board files, linux-firmware)
    # This kernel's modules only (NixOS's default initrd list has PC drivers it doesn't build).
    boot.initrd.includeDefaultModules = false;
    # Nor the SD image profile's "all hardware" list (PC RAID cards, SATA, virtio...): the first
    # boot image build stopped at 3w-9xxx, a module this kernel doesn't have.
    hardware.enableAllHardware = lib.mkForce false;
    # No TPM in a phone (and none in this kernel): the systemd initrd would load tpm-crb/tpm-tis.
    boot.initrd.systemd.tpm2.enable = false;
    boot.initrd.availableKernelModules = [
      "panel-novatek-nt37705" "spi-geni-qcom" "eswin_eph8621" # screen, touch (unlock keyboard)
      "evdev" "hid-generic" "usb-storage" "uas" "btrfs"        # a USB keyboard or drive; the root
    ];
    boot.kernelParams = [ "console=tty0" ]; # (postmarketOS's kernel-cmdline.conf)
    boot.loader.grub.enable = false;
    system.build.installBootLoader = lib.getExe sos-fp6-install;
    system.build.bootImage = pkgs.runCommand "fp6-boot.img" { nativeBuildInputs = [ sos-fp6-bootimg ]; } ''
      sos-fp6-bootimg ${config.system.build.toplevel} $out
    '';
    environment.systemPackages = [ sos-fp6-bootimg sos-fp6-install pkgs.android-tools ];
    # Qualcomm's userspace for its remote processors: QRTR naming, the file server they load
    # their configuration through. (The modem's storage service, rmtfs, and ModemManager come
    # with the modem's turn: phase 2, INSTALL.md.)
    systemd.services.tqftpserv = {
      description = "QRTR TFTP server (Qualcomm remote processors' files)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = { ExecStart = "${pkgs.tqftpserv}/bin/tqftpserv"; Restart = "always"; };
    };
    boot.kernelModules = [ "qcom_pd_mapper" ]; # (in-kernel pd-mapper: the DSPs' services)
  };
}
