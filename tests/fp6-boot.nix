# The Fairphone 6's boot tools (pkgs/fairphone-fp6/tools.nix) on stand-ins, no phone, no VM:
#
#   sos-fp6-bootimg  a boot image ABL accepts: header 2, page 4096, postmarketOS's offsets, the
#                    gzip'd kernel, the initrd, the device tree, `init=<system>/init` + its params
#   sos-fp6-install  /boot/fp6/boot.img (the one before kept as previous.img); with flashing on,
#                    only the running slot's boot partition, and only when every check passes:
#                    no slot on the command line, a partition too small, or one holding no boot
#                    image (the wrong partition) each leave it untouched
{ pkgs }:
let
  tools = import ../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = false; };
  # As installed on the phone (flashOnRebuild): flashing on unless SOS_FP6_FLASH says otherwise.
  toolsOn = import ../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = true; };
in
pkgs.runCommand "fp6-boot-test" {
  nativeBuildInputs = with pkgs; [ tools.sos-fp6-bootimg tools.sos-fp6-install android-tools gzip coreutils gnugrep diffutils ];
} ''
  set -euo pipefail
  fail() { echo "FAIL: $*" >&2; exit 1; }
  # A stand-in NixOS generation: what the tools read of one.
  sys=$PWD/system; mkdir -p $sys/dtbs/qcom
  head -c 300000 /dev/urandom > $sys/kernel.img; ln -s $sys/kernel.img $sys/kernel
  printf 'INITRD' > $sys/initrd
  printf 'DTB' > $sys/dtbs/${tools.dtb}
  printf 'console=tty0 loglevel=4' > $sys/kernel-params
  touch $sys/init

  echo "== the boot image"
  sos-fp6-bootimg $sys out.img
  [ "$(head -c 8 out.img)" = "ANDROID!" ] || fail "no ANDROID! magic"
  unpack_bootimg --boot_img out.img --out u --format mkbootimg > args.txt
  cat args.txt; echo
  for want in "--header_version 2" "--pagesize 0x00001000" "--kernel_offset 0x00008000" \
              "--ramdisk_offset 0x01000000" "--dtb_offset 0x0000000001f00000" "--tags_offset 0x00000100" \
              "--os_version 99.87.36" "--os_patch_level 2099-12"; do
    grep -q -- "$want" args.txt || fail "boot image: no '$want'"
  done
  grep -q -- "init=$sys/init console=tty0 loglevel=4" args.txt || fail "command line"
  gzip -dc u/kernel | cmp - $sys/kernel.img || fail "kernel: not the gzip'd Image"
  cmp u/ramdisk $sys/initrd || fail "initrd"
  cmp u/dtb $sys/dtbs/${tools.dtb} || fail "dtb"
  sos-fp6-bootimg $sys again.img; cmp out.img again.img || fail "not reproducible"

  echo "== install: /boot/fp6, no flashing by default"
  export SOS_FP6_DIR=$PWD/boot/fp6 SOS_FP6_PARTS=$PWD/parts SOS_FP6_CMDLINE=$PWD/cmdline
  mkdir parts
  { printf 'ANDROID!'; head -c $((4*1024*1024 - 8)) /dev/zero; } > parts/boot_a
  cp parts/boot_a parts/boot_b; cp parts/boot_a a.orig
  echo "root=x androidboot.slot_suffix=_a quiet" > cmdline
  sos-fp6-install $sys | tee log
  cmp $SOS_FP6_DIR/boot.img out.img || fail "boot.img"
  cmp parts/boot_a a.orig || fail "flashed though flashing is off"

  echo "== install again, a new generation: the old one kept"
  printf 'console=tty0 loglevel=7' > $sys/kernel-params
  sos-fp6-install $sys
  cmp $SOS_FP6_DIR/previous.img out.img || fail "previous.img is not the one before"
  cmp -s $SOS_FP6_DIR/boot.img out.img && fail "boot.img not replaced"

  echo "== flashing: the running slot only"
  SOS_FP6_FLASH=1 sos-fp6-install $sys | tee log
  grep -q "written to boot_a" log || fail "no flash message"
  cmp -n "$(stat -c %s $SOS_FP6_DIR/boot.img)" $SOS_FP6_DIR/boot.img parts/boot_a || fail "boot_a not written"
  [ "$(stat -c %s parts/boot_a)" = $((4*1024*1024)) ] || fail "boot_a's size changed (truncated)"
  cmp parts/boot_b a.orig || fail "the other slot was touched"

  echo "== --image FILE: an image built already (sos-boot's), the same checks and slot"
  cp a.orig parts/boot_a; cp a.orig other.img; printf 'ANDROID!other' | dd of=other.img conv=notrunc status=none
  head -c 2048 other.img > other-small.img
  SOS_FP6_FLASH=1 sos-fp6-install --image other-small.img | tee log
  grep -q "written to boot_a" log || fail "--image: not flashed"
  cmp -n 2048 other-small.img parts/boot_a || fail "--image: boot_a isn't that image"
  cmp parts/boot_b a.orig || fail "--image: the other slot was touched"

  echo "== SOS_FP6_FLASH empty: no flashing, even where flashing is the default (sos-fp6-storage install)"
  cp a.orig parts/boot_a
  SOS_FP6_FLASH= ${toolsOn.sos-fp6-install}/bin/sos-fp6-install $sys | tee log
  cmp parts/boot_a a.orig || fail "SOS_FP6_FLASH= still flashed"
  ${toolsOn.sos-fp6-install}/bin/sos-fp6-install $sys | tee log
  grep -q "written to boot_a" log || fail "flash = true: not flashing by default"
  cp a.orig parts/boot_a

  echo "== refused: a ramdisk larger than the bootloader starts (round 13b: it boot-looped the phone)"
  max=${toString tools.maxRamdisk}
  big=$PWD/big; mkdir -p $big; cp -r $sys/. $big/; rm $big/initrd
  head -c $((max + 1)) /dev/zero > $big/initrd
  if sos-fp6-bootimg $big big.img 2> err; then fail "bootimg: built an image with a too-large ramdisk"; fi
  grep -q "proven to start" err || fail "bootimg: no ramdisk-size message"; [ ! -e big.img ] || fail "bootimg: left the image"
  head -c $max /dev/zero > $big/initrd; sos-fp6-bootimg $big edge.img || fail "bootimg: refused the largest proven size"
  # An image built elsewhere (--image) whose header says a too-large ramdisk: not flashed.
  n=$((max + 1)); le=""
  for sh in 0 8 16 24; do le="$le\\x$(printf %02x $(( (n >> sh) & 255 )))"; done
  cp out.img hdr.img; printf "$le" | dd of=hdr.img bs=1 seek=16 conv=notrunc status=none
  [ "$(od -An -t u4 -j 16 -N 4 hdr.img | tr -d ' ')" = "$n" ] || fail "test setup: header not patched"
  cp a.orig parts/boot_a
  if SOS_FP6_FLASH=1 sos-fp6-install --image hdr.img > log 2>&1; then fail "install: flashed a too-large ramdisk"; fi
  grep -q "proven to start" log || fail "install: no ramdisk-size message"; cmp parts/boot_a a.orig || fail "install: boot_a touched"

  echo "== refused: no slot (not on the command line, none active in the GPT)"
  cp a.orig parts/boot_a; echo "root=x quiet" > cmdline
  SOS_FP6_FLASH=1 sos-fp6-install $sys | tee log
  grep -q "running slot is unclear" log || fail "no-slot message"; cmp parts/boot_a a.orig || fail "flashed without a slot"

  # The FP6's own ABL passes no slot (round 13): the GPT's A/B attributes say it (bit 50 active).
  echo "== the slot from the GPT: a active (the FP6 as installed: a 48,49,50,52,53 / b ...,55)"
  SOS_FP6_ATTRS="a:GUID:48,49,50,52,53 b:GUID:48,49,52,53,54,55" SOS_FP6_FLASH=1 sos-fp6-install $sys | tee log
  grep -q "from the GPT" log || fail "GPT slot message"
  cmp -n "$(stat -c %s $SOS_FP6_DIR/boot.img)" $SOS_FP6_DIR/boot.img parts/boot_a || fail "boot_a not written (GPT: a)"
  cmp parts/boot_b a.orig || fail "boot_b touched (GPT: a)"
  echo "== the slot from the GPT: b active, only boot_b"
  cp a.orig parts/boot_a; cp a.orig parts/boot_b
  SOS_FP6_ATTRS="a:GUID:48,52,55 b:GUID:48,49,50,52" SOS_FP6_FLASH=1 sos-fp6-install $sys | tee log
  cmp parts/boot_a a.orig || fail "boot_a touched (GPT: b)"
  cmp -n "$(stat -c %s $SOS_FP6_DIR/boot.img)" $SOS_FP6_DIR/boot.img parts/boot_b || fail "boot_b not written (GPT: b)"
  cp a.orig parts/boot_b
  echo "== refused: both claim to be active (unclear)"
  SOS_FP6_ATTRS="a:GUID:50 b:GUID:50" SOS_FP6_FLASH=1 sos-fp6-install $sys | tee log
  grep -q "running slot is unclear" log || fail "both-active message"
  cmp parts/boot_a a.orig && cmp parts/boot_b a.orig || fail "flashed with both slots active"

  echo "== refused: a partition holding no boot image"
  echo "androidboot.slot_suffix=_a" > cmdline
  head -c $((4*1024*1024)) /dev/zero > parts/boot_a; cp parts/boot_a z.orig
  if SOS_FP6_FLASH=1 sos-fp6-install $sys 2> err; then fail "wrote over a non-boot partition"; fi
  grep -q "holds no Android boot image" err || fail "message"; cmp parts/boot_a z.orig || fail "touched"

  echo "== refused: too small"
  { printf 'ANDROID!'; head -c 1000 /dev/zero; } > parts/boot_a; cp parts/boot_a s.orig
  if SOS_FP6_FLASH=1 sos-fp6-install $sys 2> err; then fail "wrote into a too-small partition"; fi
  grep -q "is larger than" err || fail "message"; cmp parts/boot_a s.orig || fail "touched"

  echo "== refused: slot b's partition missing"
  echo "androidboot.slot_suffix=_b" > cmdline; rm parts/boot_b
  if SOS_FP6_FLASH=1 sos-fp6-install $sys 2> err; then fail "no partition, yet success"; fi
  grep -q "no .*boot_b" err || fail "message"

  echo "all fp6 boot checks passed"; touch $out
''
