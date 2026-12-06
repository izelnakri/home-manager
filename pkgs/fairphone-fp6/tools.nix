# The Fairphone 6's boot tools (modules/fairphone/fp6.nix; tests/fp6-boot.nix runs them on stand-ins):
#
#   sos-fp6-bootimg SYSTEM OUT   SYSTEM (a NixOS generation) as an Android boot image
#   sos-fp6-install SYSTEM       the installBootLoader: /boot/fp6/boot.img, and (flash) the running slot
{ pkgs, flash ? false }:
let
  dtb = "qcom/milos-fairphone-fp6.dtb";
  # sos-fp6-bootimg SYSTEM OUT: SYSTEM (a NixOS generation) as an Android boot image.
  sos-fp6-bootimg = pkgs.writeShellApplication {
    name = "sos-fp6-bootimg";
    runtimeInputs = with pkgs; [ coreutils gzip android-tools ];
    text = ''
      sys=$(readlink -f "$1") out=$2
      # ABL loads a gzip'd arm64 Image: the kernel, compressed here (the same bytes each time: -n).
      k=$(mktemp); trap 'rm -f "$k"' EXIT
      gzip -9 -n -c "$(readlink -f "$sys/kernel")" > "$k"
      [ -e "$sys/dtbs/${dtb}" ] || { echo "sos-fp6-bootimg: no ${dtb} in $sys/dtbs" >&2; exit 1; }
      mkbootimg --header_version 2 --pagesize 4096 --base 0x00000000 \
        --kernel_offset 0x00008000 --ramdisk_offset 0x01000000 --dtb_offset 0x01f00000 \
        --tags_offset 0x00000100 --second_offset 0x00000000 \
        --os_version 99.87.36 --os_patch_level 2099-12-31 \
        --kernel "$k" --ramdisk "$sys/initrd" --dtb "$sys/dtbs/${dtb}" \
        --cmdline "init=$sys/init $(cat "$sys/kernel-params")" \
        -o "$out"
    '';
  };

  # sos-fp6-install SYSTEM: its boot image into /boot/fp6 (the one before kept), and with
  # flashOnRebuild into the running slot's boot partition, after every check that can fail.
  # (SOS_FP6_CMDLINE / SOS_FP6_PARTS: the tests' stand-ins for /proc/cmdline and by-partlabel.)
  sos-fp6-install = pkgs.writeShellApplication {
    name = "sos-fp6-install";
    runtimeInputs = with pkgs; [ coreutils util-linux gnugrep diffutils sos-fp6-bootimg ];
    text = ''
      sys=$1 dir=''${SOS_FP6_DIR:-/boot/fp6} flash=''${SOS_FP6_FLASH:-${if flash then "1" else ""}}
      mkdir -p "$dir"
      sos-fp6-bootimg "$sys" "$dir/boot.img.new"
      if [ -e "$dir/boot.img" ] && ! cmp -s "$dir/boot.img" "$dir/boot.img.new"; then mv "$dir/boot.img" "$dir/previous.img"; fi
      mv "$dir/boot.img.new" "$dir/boot.img"
      echo "sos-fp6: $dir/boot.img ($(du -h "$dir/boot.img" | cut -f1)); from a computer: fastboot boot / fastboot flash boot it"
      [ -n "$flash" ] || exit 0
      # The running slot, as ABL told the kernel. None: not started by ABL (fastboot boot from a
      # computer still passes it), so nothing to flash.
      slot=$(grep -o 'androidboot.slot_suffix=_[ab]' "''${SOS_FP6_CMDLINE:-/proc/cmdline}" | cut -d= -f2 || true)
      [ -n "$slot" ] || { echo "sos-fp6: no slot on the kernel command line: not flashing (fastboot flash boot $dir/boot.img)"; exit 0; }
      part=''${SOS_FP6_PARTS:-/dev/disk/by-partlabel}/boot$slot
      [ -b "$part" ] || [ -f "$part" ] || { echo "sos-fp6: no $part: not flashing" >&2; exit 1; }
      size=$(stat -c %s "$dir/boot.img")
      room=$(blockdev --getsize64 "$part" 2>/dev/null || stat -c %s "$part")
      [ "$size" -le "$room" ] || { echo "sos-fp6: boot.img ($size bytes) is larger than $part ($room): not flashing" >&2; exit 1; }
      # What's there must be a boot image (ANDROID! magic): the right partition, whatever its label says.
      [ "$(head -c 8 "$part")" = "ANDROID!" ] || { echo "sos-fp6: $part holds no Android boot image: not flashing" >&2; exit 1; }
      dd if="$dir/boot.img" of="$part" bs=1M conv=fsync,notrunc status=none
      cmp -n "$size" "$dir/boot.img" "$part" || { echo "sos-fp6: $part reads back differently!" >&2; exit 1; }
      echo "sos-fp6: written to boot$slot (the running slot; the other one untouched)"
    '';
  };
in
{ inherit sos-fp6-bootimg sos-fp6-install dtb; }
