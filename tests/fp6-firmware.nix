# The Fairphone's firmware is where its kernel asks for it (no VM, no phone: seconds).
#
# Round 13, the first boot on the phone: the GPU's two files (gen80300_sqe.fw, gen80300_gmu.bin)
# were in postmarketos/, which only postmarketOS's patched kernel searches. Ours asked for
# qcom/gen80300_sqe.fw, found nothing, and without a GPU Phosh never came up. A VM has no Adreno,
# so it can't catch this; this does, from the real phone system:
#   - every `firmware-name` in the phone's device tree (DSPs, modem, Wi-Fi, GPU zap shader);
#   - every Adreno file the kernel's GPU driver (msm) names for this GPU (gen80300_*), under qcom/.
# Each must be in the system's firmware directory (as-is or .zst/.xz: the kernel decompresses).
#
#   nix build .#checks.aarch64-linux.fp6-firmware -L
{ pkgs, system }:
let
  cfg = system.config;
  firmware = "${system.config.system.build.toplevel}/firmware";
  kernel = cfg.boot.kernelPackages.kernel;
  dtb = "${cfg.hardware.deviceTree.package}/${cfg.hardware.deviceTree.name}";
in
pkgs.runCommand "fp6-firmware-check" { nativeBuildInputs = [ pkgs.dtc pkgs.binutils pkgs.zstd pkgs.xz pkgs.findutils ]; } ''
  set -euo pipefail
  missing=0
  have() { # firmware path relative to the firmware directory
    for x in "" .zst .xz; do [ -e "${firmware}/$1$x" ] && return 0; done
    return 1
  }
  check() {
    if have "$1"; then echo "ok       $1 ($2)"; else echo "MISSING  $1 ($2)"; missing=$((missing + 1)); fi
  }

  # 1. The device tree's firmware-name properties (each may list several, NUL-separated).
  dtc -I dtb -O dts ${dtb} 2>/dev/null | grep -o 'firmware-name = [^;]*' | grep -o '"[^"]*"' | tr -d '"' | sort -u > dt-names
  [ -s dt-names ] || { echo "no firmware-name in ${dtb}?"; exit 1; }
  while read -r n; do check "$n" "device tree"; done < dt-names

  # 2. The GPU driver's own names for this GPU, wherever msm is (built in, or a module).
  img=$(find ${kernel} -maxdepth 1 -name Image | head -1)
  mods=$(find ${kernel}/lib/modules -name 'msm.ko*' 2>/dev/null || true)
  : > gpu-names
  [ -n "$img" ] && strings "$img" | grep -oE '^gen80300_[a-z0-9_]+\.(fw|bin|mbn)$' >> gpu-names || true
  for m in $mods; do
    case $m in *.zst) zstd -dc "$m" ;; *.xz) xz -dc "$m" ;; *) cat "$m" ;; esac | strings | grep -oE '^gen80300_[a-z0-9_]+\.(fw|bin|mbn)$' >> gpu-names || true
  done
  sort -u gpu-names -o gpu-names
  [ -s gpu-names ] || { echo "the kernel names no gen80300_* firmware (msm not built?)"; exit 1; }
  while read -r n; do
    case $n in *_zap.mbn) continue ;; esac # (the zap shader: the device tree's, above)
    check "qcom/$n" "msm, the GPU"
  done < gpu-names

  # 3. The modem's storage is served READ-ONLY (modules/fairphone/modem.nix): rmtfs without -r
  #    would write the phone's modem partitions (modemst1/2, fsg, fsc), which nothing may do.
  unit=${system.config.system.build.toplevel}/etc/systemd/system/rmtfs.service
  if [ -e "$unit" ]; then
    # The effective command: the last non-empty ExecStart= of the unit, then of its drop-ins
    # (NixOS puts ours in rmtfs.service.d/overrides.conf, after the package's unit).
    exec=$(cat "$unit" "$unit.d"/*.conf 2>/dev/null | grep '^ExecStart=.' | tail -1)
    case " $exec " in
      *" -r "*) echo "ok       rmtfs read-only ($exec)" ;;
      *) echo "rmtfs is NOT read-only: $exec"; exit 1 ;;
    esac
  else
    echo "MISSING  rmtfs.service (the modem never starts without it)"; missing=$((missing + 1))
  fi

  [ "$missing" -eq 0 ] || { echo "$missing firmware file(s) missing"; exit 1; }
  touch $out
''
