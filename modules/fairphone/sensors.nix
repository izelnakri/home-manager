# The Fairphone 6's sensors (accelerometer, light, proximity, magnetometer: auto-rotate, the
# screen off at your ear in a call) sit behind the ADSP's sensor hub (Qualcomm SSC), as on
# other Qualcomm phones in postmarketOS:
#
#   ADSP sensor hub ──FastRPC──▶ hexagonrpcd: serves it its configs (the firmware's hexagonfs tree,
#                                FairBlobs/FP6-firmware) and THIS phone's registry (below)
#   ADSP sensor hub ──QMI/QRTR──▶ libssc ──▶ iio-sensor-proxy (built with ssc-support) ──▶ Phosh
#
# hexagonrpcd has to be there while the ADSP boots: the hub reads its registry then and doesn't
# ask again (2026-12-12: started two hours late, libssc found the hub but its registry sensor
# stayed unavailable). So it starts as soon as /dev/fastrpc-adsp exists, before the rest of the
# boot. Never restart the ADSP to retry: it also runs USB-C and charging (pmic_glink), and doing
# so blocked the phone's userspace until a power-button restart.
#
# Both systems run it: the ADSP boots in the unlock system (6.4 s after power-on; the main system
# only comes after the password, minutes later, by soft-reboot with the same kernel and DSPs), and
# the main system takes over when the unlock system's copy stops with it.
#
# The registry: the phone's own, from its persist partition (sensors/registry/registry, 330 files:
# per-device calibration, e.g. 47 gyro tables FairBlobs' copy from another unit lacks; 90 others
# differ). Read at boot with a read-only, no-journal-replay mount (nothing written there), into
# /run/hexagonfs beside links to the firmware's tree; never committed (it's this unit's).
# FairBlobs' copy is the fallback.
{ pkgs, ... }:
let
  firmware = pkgs.callPackage ../../pkgs/fairphone-fp6/firmware.nix { };
  hexagonfs = "${firmware.src}/hexagonfs";
  root = "/run/hexagonfs";
  # Was: hexagonrpcd's -R ${hexagonfs} (FairBlobs' registry): the hub's registry sensor stayed unavailable.
  prepare = pkgs.writeShellScript "sos-fp6-hexagonfs" ''
    set -u
    export PATH=${pkgs.lib.makeBinPath (with pkgs; [ coreutils util-linux ])}
    rm -rf ${root}; mkdir -p ${root}/sensors
    for d in acdb dsp socinfo; do ln -s ${hexagonfs}/$d ${root}/$d; done
    ln -s ${hexagonfs}/sensors/config ${root}/sensors/config
    ln -s ${hexagonfs}/sensors/sns_reg.conf ${root}/sensors/sns_reg.conf
    m=$(mktemp -d)
    if mount -o ro,noload /dev/disk/by-partlabel/persist "$m" 2>/dev/null; then
      if [ -d "$m/sensors/registry/registry" ]; then
        cp -r "$m/sensors/registry/registry" ${root}/sensors/registry
        echo "the phone's registry: $(ls ${root}/sensors/registry | wc -l) files"
      fi
      umount "$m"
    fi
    rmdir "$m"
    if [ ! -d ${root}/sensors/registry ]; then
      echo "no registry on persist: FairBlobs' (another unit's)"
      ln -s ${hexagonfs}/sensors/registry ${root}/sensors/registry
    fi
  '';
in
{
  # The fastrpc device as a systemd unit, so the daemon can wait for exactly it.
  services.udev.extraRules = ''
    KERNEL=="fastrpc-adsp", TAG+="systemd"
  '';
  systemd.services.hexagonrpcd-sensors = {
    description = "The ADSP sensor hub's configs and registry (hexagonrpcd, FastRPC)";
    wantedBy = [ "sysinit.target" ];
    wants = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" ];
    after = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" ];
    # Early (no default dependencies: it doesn't wait for sysinit) but never holding the boot up:
    # nothing waits for it, so a missing device can't delay booting.
    before = [ "iio-sensor-proxy.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      # -s: the sensors process domain. Registry writes from the hub are refused (a warning in
      # the log): the firmware's registry is complete as shipped.
      ExecStartPre = prepare; # (each start: the registry fresh from persist)
      ExecStart = "${pkgs.hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp -d adsp -R ${root} -s";
      Restart = "always";
      RestartSec = 2;
    };
  };
  # iio-sensor-proxy (nixpkgs builds it with ssc-support): Phosh's auto-rotate and proximity.
  hardware.sensor.iio.enable = true;
  environment.systemPackages = [ pkgs.libssc ]; # ssccli: `ssccli --sensor=accelerometer`
}
