# "The next start from another disk, once", on a Pi booted by U-Boot: U-Boot's part
# (uboot-once.nix, in the Pi's U-Boot: hosts/izels-pi4/configuration.nix) and the command (sos-boot-disk.nix, which both boot
# menus use). Every start forgets a request left behind, so one never sticks.
{ config, lib, pkgs, ... }:
let
  sos-boot-disk = pkgs.callPackage ./sos-boot-disk.nix { };
  uboot = config.hardware.raspberry-pi.firmware.uboot;
in
{
  config = lib.mkIf uboot.enable {
    environment.systemPackages = [ sos-boot-disk ];
    systemd.services.sos-boot-disk-clear = {
      description = "Forget a one-time start from another disk (U-Boot has read it)";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];
      serviceConfig = { Type = "oneshot"; ExecStart = "${sos-boot-disk}/bin/sos-boot-disk clear"; };
    };
  };
}
