# U-Boot's "next start from another disk, once" (modules/raspberry-pi/uboot-once.nix), in QEMU:
# real U-Boot (its QEMU board) running the very preboot script the Pi's gets, on two disks: one
# where the request lives (on the Pi: the SD card, mmc 0:1; here a virtio disk) and a USB drive
# (usb-storage), each with its own extlinux.conf. U-Boot's order is that disk, then USB (the Pi's:
# mmc usb). Checked: no request, the disk; sos_next=usb, the USB drive, and the request emptied;
# the start after, the disk again.
{ pkgs }:
let
  uboot = (if pkgs.stdenv.hostPlatform.isAarch64 then pkgs else pkgs.pkgsCross.aarch64-multiplatform).ubootQemuAarch64.override {
    extraConfig = ''
      CONFIG_CMD_FAT=y
      CONFIG_FAT_WRITE=y
      CONFIG_CMD_FS_GENERIC=y
      CONFIG_USE_PREBOOT=y
      CONFIG_PREBOOT="${import ../modules/raspberry-pi/uboot-once.nix { flagDev = "virtio 0:1"; base = "usb start; setenv boot_targets virtio usb;"; }}"
      CONFIG_BOOTCOMMAND="bootflow scan -lb"
      CONFIG_BOOTDELAY=0
    '';
  };
in
pkgs.runCommand "sos-uboot-once" {
  nativeBuildInputs = with pkgs; [ qemu dosfstools mtools util-linux coreutils gnugrep ];
} ''
  disk() { # <image> <kernel name> [<sos-next.txt content>]
    truncate -s 64M "$1"
    echo 'start=2048, type=c' | sfdisk -q "$1"
    mkfs.vfat --offset 2048 -n FIRMWARE "$1" > /dev/null
    echo "not a kernel" > k; printf 'DEFAULT a\nLABEL a\n  LINUX /%s\n' "$2" > c
    mmd -i "$1@@1M" ::extlinux; mcopy -i "$1@@1M" k "::$2"; mcopy -i "$1@@1M" c ::extlinux/extlinux.conf
    if [ -n "''${3:-}" ]; then printf '%s' "$3" > f; mcopy -i "$1@@1M" f ::sos-next.txt; fi
  }
  # Which disk U-Boot tried first: the first kernel file it asked for.
  start() {
    timeout 90 qemu-system-aarch64 -M virt -cpu cortex-a57 -m 512 -nographic -no-reboot \
      -bios ${uboot}/u-boot.bin \
      -drive if=none,id=sd,file=sd.img,format=raw -device virtio-blk-pci,drive=sd \
      -device usb-ehci,id=ehci -drive if=none,id=usb,file=usb.img,format=raw -device usb-storage,bus=ehci.0,drive=usb \
      > log 2>&1 < /dev/null || true
    cat log >> $out/log
    grep -o -m1 -E 'kernel-(sd|usb)' log || echo none
  }
  mkdir $out
  disk sd.img kernel-sd; disk usb.img kernel-usb
  [ "$(start)" = kernel-sd ] || { echo "no request: not the disk first"; tail -40 log; exit 1; }

  mcopy -o -i sd.img@@1M <(printf 'sos_next=usb\n') ::sos-next.txt
  [ "$(start)" = kernel-usb ] || { echo "sos_next=usb: not the USB drive first"; tail -40 log; exit 1; }
  grep -q 'sos: this start from usb, once' log || { echo "no 'once' line"; exit 1; }
  [ "$(mtype -i sd.img@@1M ::sos-next.txt | od -An -c | tr -d ' ')" = '\n' ] || { echo "request not emptied"; mtype -i sd.img@@1M ::sos-next.txt; exit 1; }

  [ "$(start)" = kernel-sd ] || { echo "the start after: not the disk again"; tail -40 log; exit 1; }
  echo "U-Boot: disk; once from USB; disk again" | tee $out/result
''
