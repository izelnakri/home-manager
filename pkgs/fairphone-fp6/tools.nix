# The Fairphone 6's boot tools (modules/fairphone/fp6.nix; tests/fp6-boot.nix runs them on stand-ins):
#
#   sos-fp6-bootimg SYSTEM OUT   SYSTEM (a NixOS generation) as an Android boot image
#   sos-fp6-install SYSTEM       the installBootLoader: /boot/fp6/boot.img, and (flash) the running slot
{ pkgs, flash ? false }:
let
  dtb = "qcom/milos-fairphone-fp6.dtb";
  # The FP6's bootloader can't start a boot image whose ramdisk is larger than about this
  # (round 13b): a 27.1 MB one (and the known-good image padded to 27.7 MB) made Linux die
  # within a second, ABL marked the slot unbootable, and every boot after that failed too,
  # power-offs included, until stock Android's boot.img had started once (make fp6-recover;
  # seen again 2026-12-13). 23,388,667 bytes is the largest ramdisk proven to boot;
  # (Was: "every warm boot after that failed too until a full power-off": a power-off didn't help.)
  # nothing bigger is built or flashed (tests/fp6-boot.nix checks the refusal).
  maxRamdisk = 23388667;
  # (the ramdisk size in a header-2 image: bytes 16..19, little-endian)
  ramdiskOf = ''od -An -t u4 -j 16 -N 4 "$1" | tr -d ' ' '';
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
      rd=$(stat -c %s "$(readlink -f "$sys/initrd")")
      if [ "$rd" -gt ${toString maxRamdisk} ]; then
        rm -f "$out"
        echo "sos-fp6-bootimg: the ramdisk is $rd bytes, more than the ${toString maxRamdisk} this phone's bootloader is proven to start (a larger one boot-loops it until a full power-off): trim the initrd" >&2
        exit 1
      fi
    '';
  };

  # sos-fp6-install SYSTEM | --image FILE: its boot image into /boot/fp6 (the one before kept), and with
  # flashOnRebuild into the running slot's boot partition, after every check that can fail.
  # (SOS_FP6_CMDLINE / SOS_FP6_PARTS: the tests' stand-ins for /proc/cmdline and by-partlabel.)
  sos-fp6-install = pkgs.writeShellApplication {
    name = "sos-fp6-install";
    runtimeInputs = with pkgs; [ coreutils util-linux gnugrep gnused diffutils sos-fp6-bootimg ];
    text = ''
      sys=$1 dir=''${SOS_FP6_DIR:-/boot/fp6} flash=''${SOS_FP6_FLASH-${if flash then "1" else ""}}
      mkdir -p "$dir"
      # --image FILE: an image built already (sos-boot: the other system's), same checks after.
      if [ "$sys" = --image ]; then cp "''${2:?--image FILE}" "$dir/boot.img.new"
      else sos-fp6-bootimg "$sys" "$dir/boot.img.new"; fi
      if [ -e "$dir/boot.img" ] && ! cmp -s "$dir/boot.img" "$dir/boot.img.new"; then mv "$dir/boot.img" "$dir/previous.img"; fi
      mv "$dir/boot.img.new" "$dir/boot.img"
      echo "sos-fp6: $dir/boot.img ($(du -h "$dir/boot.img" | cut -f1)); from a computer: fastboot boot / fastboot flash boot it"
      [ -n "$flash" ] || exit 0
      # The running slot: as ABL told the kernel, when it does. The FP6's doesn't (round 13: no
      # androidboot.slot_suffix with a header-2 image), so else from the GPT: Qualcomm's A/B
      # attribute bit 50 ("active") on boot_a / boot_b, which must be on exactly one of them.
      # Only read: nothing here ever changes a slot. Neither way: not flashing.
      # (SOS_FP6_ATTRS: the tests' stand-in, "a:<bits> b:<bits>", as sfdisk --part-attrs prints.)
      slot=$(grep -o 'androidboot.slot_suffix=_[ab]' "''${SOS_FP6_CMDLINE:-/proc/cmdline}" | cut -d= -f2 || true)
      if [ -z "$slot" ]; then
        active=""
        for s in a b; do
          if [ -n "''${SOS_FP6_ATTRS:-}" ]; then
            attrs=$(tr ' ' '\n' <<<"$SOS_FP6_ATTRS" | sed -n "s/^$s://p")
          else
            dev=$(readlink -f "/dev/disk/by-partlabel/boot_$s" 2>/dev/null) || continue
            attrs=$(sfdisk --part-attrs "/dev/$(lsblk -no PKNAME "$dev")" "$(lsblk -no PARTN "$dev" | tr -d ' ')" 2>/dev/null || true)
          fi
          if tr -s ',:' '\n' <<<"$attrs" | grep -qx 50; then active="$active _$s"; fi
        done
        if [ "$(wc -w <<<"$active")" = 1 ]; then slot=''${active# }; fi
        [ -n "$slot" ] && echo "sos-fp6: running slot ''${slot#_} (from the GPT: boot''${slot} is the active one)"
      fi
      [ -n "$slot" ] || { echo "sos-fp6: the running slot is unclear (kernel command line, GPT): not flashing (fastboot flash boot $dir/boot.img)"; exit 0; }
      part=''${SOS_FP6_PARTS:-/dev/disk/by-partlabel}/boot$slot
      [ -b "$part" ] || [ -f "$part" ] || { echo "sos-fp6: no $part: not flashing" >&2; exit 1; }
      size=$(stat -c %s "$dir/boot.img")
      room=$(blockdev --getsize64 "$part" 2>/dev/null || stat -c %s "$part")
      [ "$size" -le "$room" ] || { echo "sos-fp6: boot.img ($size bytes) is larger than $part ($room): not flashing" >&2; exit 1; }
      ramdisk() { ${ramdiskOf}; }
      rd=$(ramdisk "$dir/boot.img")
      [ "$rd" -le ${toString maxRamdisk} ] || { echo "sos-fp6: boot.img's ramdisk ($rd bytes) is larger than the ${toString maxRamdisk} the bootloader is proven to start (it would boot-loop): not flashing" >&2; exit 1; }
      # What's there must be a boot image (ANDROID! magic): the right partition, whatever its label says.
      [ "$(head -c 8 "$part")" = "ANDROID!" ] || { echo "sos-fp6: $part holds no Android boot image: not flashing" >&2; exit 1; }
      dd if="$dir/boot.img" of="$part" bs=1M conv=fsync,notrunc status=none
      cmp -n "$size" "$dir/boot.img" "$part" || { echo "sos-fp6: $part reads back differently!" >&2; exit 1; }
      echo "sos-fp6: written to boot$slot (the running slot; the other one untouched)"
    '';
  };

  # sos-fp6-mark-good: tell the bootloader this boot worked, as Android's boot_control does each boot.
  # ABL counts down a slot's retries (GPT attribute bits 51-53 on boot_a/boot_b) on every start
  # whose slot isn't marked "successful" (bit 54); at zero it marks the slot "unbootable" (bit 55)
  # and loops START -> logo -> bootloader. NixOS never set bit 54, so every few boots after a
  # `fastboot set_active a` (which refills the retries) the phone fell into that loop, whatever the
  # image (round 14; earlier blamed on ramdisk size alone). Only the running slot's boot partition,
  # only bits 54 (set) and 55 (cleared): the slot, priority and retry bits stay as they are.
  sos-fp6-mark-good = pkgs.writeShellApplication {
    name = "sos-fp6-mark-good";
    runtimeInputs = with pkgs; [ coreutils util-linux gnugrep gnused systemd ];
    text = ''
      parts=''${SOS_FP6_PARTS:-/dev/disk/by-partlabel}
      # Each partition's disk and number, looked up once: writing the attributes makes the kernel
      # re-read the table, and udev drops and re-adds the by-partlabel links meanwhile.
      udevadm settle 2>/dev/null || true
      declare -A disk num
      for s in a b; do
        dev=$(readlink -e "$parts/boot_$s") || continue
        disk[$s]=/dev/$(lsblk -no PKNAME "$dev"); num[$s]=$(lsblk -no PARTN "$dev" | tr -d ' ')
      done
      attrs_of() { [ -n "''${num[$1]:-}" ] && sfdisk --part-attrs "''${disk[$1]}" "''${num[$1]}"; }
      bits() { tr ',' '\n' <<<"''${1#GUID:}" | grep -E '^[0-9]+$' || true; }
      active=""
      for s in a b; do
        a=$(attrs_of "$s" 2>/dev/null) || continue
        if bits "$a" | grep -qx 50; then active="$active $s"; fi
      done
      [ "$(wc -w <<<"$active")" = 1 ] || { echo "sos-fp6-mark-good: no single active slot ($active): leaving the GPT alone" >&2; exit 1; }
      s=''${active# }
      old=$(attrs_of "$s")
      if bits "$old" | grep -qx 54 && ! bits "$old" | grep -qx 55; then echo "sos-fp6-mark-good: boot_$s already marked successful ($old)"; exit 0; fi
      new=$( { bits "$old" | grep -vx 55; echo 54; } | sort -nu | paste -sd, )
      sfdisk --part-attrs "''${disk[$s]}" "''${num[$s]}" "GUID:$new" >/dev/null
      got=$(attrs_of "$s")
      [ "$got" = "GUID:$new" ] || { echo "sos-fp6-mark-good: boot_$s reads back '$got', wanted 'GUID:$new'" >&2; exit 1; }
      echo "sos-fp6-mark-good: boot_$s marked successful ($old -> $got)"
    '';
  };
in
{ inherit sos-fp6-bootimg sos-fp6-install sos-fp6-mark-good dtb maxRamdisk; }
