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
#   sos.fp6.kernelWakeOnTexts texts and non-VoLTE calls wake the phone (kernel patch; off for now)
#
# Never, anywhere: switching the A/B slot (qbootctl on this phone bricks it: postmarketOS's wiki;
# only Fairphone's repair centre can recover it), or writing any partition but the running slot's
# `boot`. The modem's own partitions (modemst*, fsg, persist) stay Android's.
# Device facts from postmarketOS (pmaports device-fairphone-fp6, deviceinfo): boot image header 2,
# page 4096, the offsets below, DTB qcom/milos-fairphone-fp6, 96 MiB boot partitions.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
  kernel = import ../../pkgs/fairphone-fp6/kernel.nix { inherit (pkgs) linuxManualConfig fetchFromGitHub llvmPackages buildPackages writeShellScript ccache; useCcache = cfg.kernelCcache; extraConfig = cfg.kernelExtraConfig; wakeOnTexts = cfg.kernelWakeOnTexts; };
  firmware = pkgs.callPackage ../../pkgs/fairphone-fp6/firmware.nix { };
  inherit (import ../../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = cfg.flashOnRebuild; }) sos-fp6-bootimg sos-fp6-install sos-fp6-mark-good dtb;
in
{
  options.sos.fp6 = {
    enable = lib.mkEnableOption "the Fairphone 6 / 6+ hardware and boot chain";
    hardware = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        The phone's own platform: its kernel, device tree, firmware, initrd drivers and remote
        processors' services. tests/fp6-host.nix turns it off to boot the rest of the phone's
        configuration (Phosh, Waydroid, SSH over USB...) in a test VM, as pi4-host does the Pi's.
      '';
    };
    markBootSuccessful = lib.mkOption {
      type = lib.types.bool; default = true;
      description = "A minute into each boot, mark the running A/B slot successful in the GPT (as Android does), so the bootloader never counts it down to unbootable.";
    };
    flashOnRebuild = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        At every rebuild, also write the new boot image to the running slot's `boot` partition (as
        postmarketOS does). Off until a `fastboot boot` of it has worked: then the boot image is
        only in /boot/fp6, for `fastboot flash boot` from a computer.
      '';
    };
    kernelExtraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Kernel config lines added to the phone's (tests/fp6-host.nix: QEMU's virtio devices, so
        the phone's own kernel, source and config, boots in a NixOS test VM). Empty on the phone.
      '';
    };
    kernelWakeOnTexts = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Texts, and calls outside IMS (2G/3G, LTE without VoLTE), wake the phone: the kernel reports
        a wakeup for QRTR data from QMI's WMS and voice services (pkgs/fairphone-fp6/patches/wake;
        kernel parameter qrtr.wake_services=, default 5,9). Off until built and tested (a kernel
        build: not on the phone); then sos-fp6-sms-poll and sos-fp6-call-guard can go. Tests:
        `sos-fp6-check --sms-sleep` with the 3-min timer stopped receives within seconds; journal
        "woke by: ... qrtr"; wakes per hour asleep stay near imsd's 2 plus the texts.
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

  config = lib.mkIf cfg.enable (lib.mkMerge [ {
    nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
    boot.loader.grub.enable = false;
    # The bootloader starts only a ramdisk up to ~23.4 MB (pkgs/fairphone-fp6/tools.nix,
    # maxRamdisk; round 13b): zstd -19 (NixOS's default is -10), and no TPM in the initrd (the phone has none).
    # --long=27: a 128 MB window, the largest the kernel's unpacker takes (lib/decompress_unzstd.c,
    # ZSTD_WINDOWSIZE_MAX), ~1 MB smaller at the same build time.
    boot.initrd.compressorArgs = [ "-19" "--long=27" "-T0" ];
    boot.initrd.systemd.tpm2.enable = false;
    system.build.installBootLoader = lib.getExe sos-fp6-install;
    system.build.bootImage = pkgs.runCommand "fp6-boot.img" { nativeBuildInputs = [ sos-fp6-bootimg ]; } ''
      sos-fp6-bootimg ${config.system.build.toplevel} $out
    '';
    environment.systemPackages = [ sos-fp6-bootimg sos-fp6-install sos-fp6-mark-good pkgs.android-tools ];
  } (lib.mkIf cfg.hardware {
    # boot.kernelPackages = pkgs.linuxPackagesFor kernel;
    boot.kernelPackages = (pkgs.linuxPackagesFor kernel).extend (_: super: {
      # This kernel is built with clang (and so is everything built for it); evdi (DisplayLink,
      # modules/fairphone/dock.nix) adds a GCC-only flag that clang refuses ("unknown warning
      # option -Werror=discarded-qualifiers"), and its Python binding has a VLA that clang's
      # C++ only warns about, under -Werror.
      evdi = super.evdi.overrideAttrs (o: {
        postPatch = (o.postPatch or "") + ''
          sed -i 's/-Werror=discarded-qualifiers//' Makefile module/Makefile
          sed -i 's/^FLAGS_CXX=$(FLAGS)$/FLAGS_CXX=$(FLAGS) -Wno-vla-cxx-extension/' Makefile
        '';
      });
    });
    hardware.deviceTree = { enable = true; name = dtb; };
    hardware.firmware = [ firmware ];
    hardware.enableRedistributableFirmware = true; # (ath11k: Wi-Fi's board files, linux-firmware)
    # Speed (audited 2026-12-12: all 8 cores reach their top clocks under schedutil, the GPU
    # scales to 1150 MHz, DDR and the system cache are voted to their maximum). Two were missing:
    # UFS used mq-deadline, while "none" is faster on flash with hardware queues (and the microSD
    # too)...
    services.udev.extraRules = ''
      ACTION=="add|change", KERNEL=="sd[a-z]|mmcblk[0-9]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
    '';
    # (udev acts when a disk appears: at boot, or a card put in. A deploy: this, once.)
    systemd.services.sos-io-scheduler = {
      description = "No I/O scheduler on flash (UFS, microSD)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        for q in /sys/block/sd*/queue /sys/block/mmcblk*/queue; do
          [ -e "$q/scheduler" ] && [ "$(cat "$q/rotational")" = 0 ] && echo none > "$q/scheduler" || true
        done
      '';
    };
    # ...and no swap at all: zram, compressed in RAM (zstd, ~3x), as on the Pi; room for spikes
    # (Waydroid, builds, a browser) without wearing the UFS.
    zramSwap = {
      enable = true;
      memoryPercent = 50;
    };
    # This kernel's modules only (NixOS's default initrd list has PC drivers it doesn't build).
    boot.initrd.includeDefaultModules = false;
    # Nor the SD image profile's "all hardware" list (PC RAID cards, SATA, virtio...): the first
    # boot image build stopped at 3w-9xxx, a module this kernel doesn't have.
    hardware.enableAllHardware = lib.mkForce false;
    # No TPM in a phone (and none in this kernel): the systemd initrd would load tpm-crb/tpm-tis.
    boot.initrd.systemd.tpm2.enable = false;
    # The whole list (mkForce): other modules add PC drivers this kernel doesn't build (round 13:
    # unl0kr's i2c-designware/psmouse/usbtouchscreen stopped the initrd build). dm-crypt, the
    # ciphers and USB HID are built in.
    boot.initrd.availableKernelModules = lib.mkForce [
      "panel-novatek-nt37705" "spi-geni-qcom" "eswin_eph8621" # screen, touch (unlock keyboard)
      "evdev" "hid-generic" "hid-multitouch"                  # a USB keyboard/touch screen on OTG
      "usb-storage" "uas" "btrfs"                             # a USB drive; the root
    ];
    boot.kernelParams = [ "console=tty0" ]; # (postmarketOS's kernel-cmdline.conf)
    # Qualcomm's userspace for its remote processors: QRTR naming, the file server they load
    # their configuration through. (The modem's storage service, rmtfs, and ModemManager come
    # with the modem's turn: phase 2, INSTALL.md.)
    # Bluetooth's address. The Qualcomm controller comes up "unconfigured" (no public address:
    # Android's bootloader gives it one, not to Linux), and BlueZ lists no controller at all
    # (round 13: "No default controller available", sos-fp6-check's bluetooth FAIL). As
    # postmarketOS's bootmac does: a fixed address from the phone's serial number, locally
    # administered (02:..), the same at every boot; set before bluetoothd starts.
    # This boot worked: mark the running slot "successful" in the GPT, as Android does each boot, so
    # the bootloader stops counting its retries down to "unbootable" (the START -> logo ->
    # bootloader loop of round 13-14; pkgs/fairphone-fp6/tools.nix, sos-fp6-mark-good). A minute
    # after the kernel started: a system that crashes at once is left counting down, as it should.
    systemd.services.sos-fp6-mark-good = lib.mkIf cfg.markBootSuccessful {
      description = "Tell the phone's bootloader this boot worked (A/B slot 'successful')";
      serviceConfig = { Type = "oneshot"; ExecStart = lib.getExe sos-fp6-mark-good; };
    };
    systemd.timers.sos-fp6-mark-good = lib.mkIf cfg.markBootSuccessful {
      wantedBy = [ "timers.target" ];
      timerConfig.OnBootSec = "60";
    };

    systemd.services.sos-fp6-btaddr = {
      description = "Bluetooth's address, from the phone's serial number";
      before = [ "bluetooth.service" ];
      wantedBy = [ "bluetooth.service" ];
      path = [ pkgs.bluez pkgs.coreutils pkgs.gnugrep ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        serial=$(grep -o 'androidboot.serialno=[^ ]*' /proc/cmdline | cut -d= -f2)
        [ -n "$serial" ] || { echo "no serial number on the kernel command line: Bluetooth stays unconfigured"; exit 0; }
        h=$(printf '%s' "fp6-bt-$serial" | sha256sum | cut -c1-10)
        addr=$(printf '02:%s:%s:%s:%s:%s' "''${h:0:2}" "''${h:2:2}" "''${h:4:2}" "''${h:6:2}" "''${h:8:2}" | tr a-f A-F)
        # The controller appears a moment after boot (its firmware loads over UART).
        for _ in $(seq 30); do btmgmt config 2>/dev/null | grep -q "hci0:" && break; sleep 1; done
        if btmgmt --index 0 config 2>/dev/null | grep -q "missing options: public-address"; then
          btmgmt --index 0 public-addr "$addr" && echo "Bluetooth: $addr"
        else
          echo "Bluetooth: already configured"
        fi
      '';
    };
    systemd.services.tqftpserv = {
      description = "QRTR TFTP server (Qualcomm remote processors' files)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = { ExecStart = "${pkgs.tqftpserv}/bin/tqftpserv"; Restart = "always"; };
    };
    boot.kernelModules = [ "qcom_pd_mapper" ]; # (in-kernel pd-mapper: the DSPs' services)
  }) ]);
}
