# Bluetooth stays on by itself: the Pi's BCM4345 sometimes hangs ("hci0: hardware error 0x00",
# then "HCI Reset failed: -110"); powered off, Bluetooth is also the way *in* when Wi-Fi isn't
# there (serial console, keyboard). bt-keepalive.sh checks every 20 s, powers it on, and restarts
# the chip when that fails. Tested against fakes: tests/pi4-bt-keepalive.nix.
{ lib, pkgs, ... }:
let
  bt-keepalive = pkgs.writeShellScriptBin "bt-keepalive" ''
    export PATH=$PATH:${lib.makeBinPath (with pkgs; [ bluez util-linux kmod systemd coreutils gnugrep ])}
    ${builtins.readFile ./bt-keepalive.sh}
  '';
in
{
  systemd.services.bt-keepalive = {
    description = "Keep Bluetooth powered on (restart the chip if it hangs)";
    after = [ "bluetooth.service" ];
    wants = [ "bluetooth.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = lib.getExe bt-keepalive;
      Restart = "always";
      RestartSec = 10;
    };
  };
}
