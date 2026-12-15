# Bluetooth stays on by itself: the Pi's BCM4345 sometimes hangs ("hci0: hardware error 0x00",
# then "HCI Reset failed: -110"); powered off, Bluetooth is also the way *in* when Wi-Fi isn't
# there (serial console, keyboard). bt-keepalive.sh checks every 20 s, powers it on, and restarts
# the chip when that fails. Tested against fakes: tests/sos-bt-keepalive.nix.
{ config, lib, pkgs, ... }:
let
  bt-keepalive = pkgs.writeShellScriptBin "bt-keepalive" ''
    export PATH=$PATH:${lib.makeBinPath (with pkgs; [ bluez util-linux kmod systemd coreutils gnugrep ])}
    ${builtins.readFile ./bt-keepalive.sh}
  '';
in
{
  # How a hung chip is restarted: reloading its UART driver (the Pi's BCM4345), or a power cycle
  # through rfkill (the Fairphone's WCN: reloading hci_uart crashes its kernel, bt-keepalive.sh).
  options.sos.bluetooth.keepalive.chipRestart = lib.mkOption {
    type = lib.types.enum [ "reload" "rfkill" ];
    default = "reload";
    description = "How bt-keepalive restarts a hung Bluetooth chip.";
  };
  options.sos.bluetooth.keepalive.holdFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "While this file exists Bluetooth is off on purpose: bt-keepalive leaves it alone.";
  };
  config.systemd.services.bt-keepalive = {
    description = "Keep Bluetooth powered on (restart the chip if it hangs)";
    after = [ "bluetooth.service" ];
    wants = [ "bluetooth.service" ];
    wantedBy = [ "multi-user.target" ];
    environment = { CHIP_RESTART = config.sos.bluetooth.keepalive.chipRestart; }
      // lib.optionalAttrs (config.sos.bluetooth.keepalive.holdFile != null) { HOLD_FILE = config.sos.bluetooth.keepalive.holdFile; };
    serviceConfig = {
      ExecStart = lib.getExe bt-keepalive;
      Restart = "always";
      RestartSec = 10;
    };
  };
}
