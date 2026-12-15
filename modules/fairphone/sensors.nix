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
  # hexagonrpc with fwrite (linux-msm/hexagonrpc PR #21, Luca Weiss, the pmOS FP6 maintainer; issue
  # #19): on Milos the hub opens its registry for writing, and 0.5.0's refusal leaves its registry
  # sensor unavailable for good (verified 2026-12-12 with the phone's own registry, hexagonrpcd up
  # 0.13 s after the ADSP). The branch fakes the writes (nothing is written anywhere).
  # Was: pkgs.hexagonrpc (0.5.0)
  hexagonrpc = pkgs.hexagonrpc.overrideAttrs (o: {
    version = "0.5.0-unstable-2026-11-27-fwrite";
    src = pkgs.fetchFromGitHub {
      owner = "z3ntu";
      repo = "hexagonrpc";
      rev = "9f987970f9bc3e72081b7966a1f4e766ce6af6f7"; # apps_std_fwrite
      hash = "sha256-7WJ1PdD/qVatXKwogro3ZoD4cJlwyL1HtJ6a62RuTBQ=";
    };
  });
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
        [ ! -f "$m/sensors/registry/sns_reg_version" ] || cp "$m/sensors/registry/sns_reg_version" ${root}/sensors/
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
  # And the sensors iio-sensor-proxy should ask the hub for (its SSC drivers look for this, as
  # pmOS tags it): without it, only the light sensor showed (2026-12-12).
  services.udev.extraRules = ''
    KERNEL=="fastrpc-adsp", TAG+="systemd", ENV{SYSTEMD_WANTS}+="hexagonrpcd-root.service hexagonrpcd-sensors.service"
    SUBSYSTEM=="misc", KERNEL=="fastrpc-adsp", ENV{IIO_SENSOR_PROXY_TYPE}+="ssc-accel ssc-light ssc-proximity ssc-compass"
    # The accelerometer sits upside down in the phone: without this, held upright it read
    # "bottom-up" and Phosh turned the screen over. Measured by hand (2026-12-13): upright,
    # every 90° turn of the matrix tried, only this one read "normal"; in landscape, the top to the
    # left, it read "right-up" (the mirrored one: "left-up", wrong).
    SUBSYSTEM=="misc", KERNEL=="fastrpc-adsp", ENV{ACCEL_MOUNT_MATRIX}="-1, 0, 0; 0, -1, 0; 0, 0, 1"
  '';
  systemd.services.hexagonrpcd-root = {
    description = "The ADSP's root process domain (hexagonrpcd, FastRPC): its files, as the sensors one";
    # Started by the device itself (the udev rule above: SYSTEMD_WANTS), the moment the ADSP's
    # FastRPC node appears (6 s in); where it never does (a VM), never queued. (Was: wantedBy
    # sysinit.target and wants the device: in fp6-host's VM it never came, and the boot waited
    # the device timeout out through iio-sensor-proxy, 20 min, no test shell; 2026-12-13.)
    # Was: wantedBy = [ "sysinit.target" ];
    #      wants = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" ];
    wants = [ "dev-disk-by\\x2dpartlabel-persist.device" ];
    after = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" ];
    # Early (no default dependencies: it doesn't wait for sysinit).
    before = [ "iio-sensor-proxy.service" "hexagonrpcd-sensors.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      # -s: the sensors process domain. Registry writes from the hub are refused (a warning in
      # the log): the firmware's registry is complete as shipped.
      ExecStartPre = prepare;
      ExecStart = "${hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp -d adsp -R ${root}";
      Restart = "always";
      RestartSec = 2;
    };
  };
  systemd.services.hexagonrpcd-sensors = {
    description = "The ADSP sensor hub's configs and registry (hexagonrpcd, FastRPC)";
    # Started by the device itself (the udev rule above: SYSTEMD_WANTS), the moment the ADSP's
    # FastRPC node appears (6 s in); where it never does (a VM), never queued. (Was: wantedBy
    # sysinit.target and wants the device: in fp6-host's VM it never came, and the boot waited
    # the device timeout out through iio-sensor-proxy, 20 min, no test shell; 2026-12-13.)
    # Was: wantedBy = [ "sysinit.target" ];
    #      wants = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" ];
    wants = [ "dev-disk-by\\x2dpartlabel-persist.device" ];
    after = [ "dev-fastrpc\\x2dadsp.device" "dev-disk-by\\x2dpartlabel-persist.device" "hexagonrpcd-root.service" ];
    requires = [ "hexagonrpcd-root.service" ]; # (its tree: /run/hexagonfs, made by the root one)
    # Early (no default dependencies: it doesn't wait for sysinit).
    before = [ "iio-sensor-proxy.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      # -s: the sensors process domain. Registry writes from the hub are refused (a warning in
      # the log): the firmware's registry is complete as shipped.
      ExecStart = "${hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp -d adsp -R ${root} -s";
      Restart = "always";
      RestartSec = 2;
    };
  };
  # iio-sensor-proxy (nixpkgs builds it with ssc-support): Phosh's auto-rotate and proximity.
  hardware.sensor.iio.enable = true;
  # Back by itself if it crashes: 2026-12-14 17:41 it segfaulted in the light sensor's open
  # (ssc_light_set_polling -> libssc's ssc_sensor_light_open_sync: a GObject signal emitted while
  # it waited, synchronously, for the hub) and stayed down: no rotation, no light, no proximity
  # (the screen stayed on against the ear in a call) until a manual start, 5 h later. Upstream:
  # ROADMAP.md. sos-fp6-check's sensors row caught it.
  systemd.services.iio-sensor-proxy.serviceConfig = { Restart = "on-failure"; RestartSec = 2; };
  environment.systemPackages = [ pkgs.libssc ]; # ssccli: `ssccli --sensor=accelerometer`
}
