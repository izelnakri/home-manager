# VITURE One XR glasses (and other XRLinuxDriver devices: XREAL Air, Rokid, RayNeo) on the Pi.
#
#   pi4.xrGlasses.enable = true;   (on in the default image: small, prebuilt, no cross build)
#
# Display: the glasses are a plain 1920x1080@60 monitor (3840x1080 in their SBS/3D mode) over
# USB-C DisplayPort alt mode. The Pi 4 has no USB-C video, so connect them through VITURE's
# "HDMI to USB-C Adapter Cable": micro-HDMI→HDMI from the Pi + its USB-A plug into a Pi USB port
# (power, and the USB data link that carries head tracking/brightness/SBS). Generic HDMI→USB-C
# adapters give video only. Hyprland uses any connected output at its preferred mode.
#
# Head tracking: XRLinuxDriver (wheaney/XRLinuxDriver, GPL-3 + VITURE's closed SDK, official
# collaboration) as a user service. Prebuilt aarch64 release, only patchelf'ed here. It starts
# DISABLED (it would otherwise move the mouse with your head): `xr-glasses mouse` turns on head→mouse,
# `xr-glasses off` turns it off, `xr-glasses status|recenter|log`. Metrics are off by default.
# Note: Breezy Desktop (the head-tracked multi-monitor desktop on top of this driver) only exists
# for GNOME/KDE, and Monado (Stardust XR, Matthew Croughan's setup) has no VITURE driver — see the
# README for the options.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.xrGlasses;
  xr-driver = pkgs.callPackage ../../pkgs/xr-linux-driver.nix { };

  xr-glasses = pkgs.writeShellScriptBin "xr-glasses" ''
    # xr-glasses mouse|joystick|off|status|recenter|log   (VITURE One head tracking)
    cli=${xr-driver}/bin/xr_driver_cli
    case "''${1:-status}" in
      mouse)    $cli --enable --use-mouse && echo "head tracking moves the mouse (xr-glasses off to stop)";;
      joystick) $cli --enable --use-joystick;;
      off)      $cli --disable;;
      status)   $cli --status; lsusb 2>/dev/null | grep -i 35ca: || echo "(no VITURE glasses on USB: use the adapter's USB-A plug)";;
      recenter) $cli --recenter;;
      log)      exec tail -f "''${XDG_STATE_HOME:-$HOME/.local/state}/xr_driver/driver.log";;
      *)        echo "usage: xr-glasses mouse|joystick|off|status|recenter|log" >&2; exit 2;;
    esac
  '';
in
{
  options.pi4.xrGlasses = {
    enable = lib.mkEnableOption "XR glasses (VITURE One) as a display + XRLinuxDriver head tracking";
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose session runs the head-tracking driver.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ xr-driver xr-glasses pkgs.usbutils ];
    # USB/hidraw access for the logged-in user (uaccess), and uinput for the virtual mouse/joystick.
    services.udev.packages = [ xr-driver ];
    boot.kernelModules = [ "uinput" ];

    # The upstream unit, with Nix paths (their installer templates {bin_dir}).
    systemd.user.services.xr-driver = {
      description = "XR glasses user-space driver (head tracking)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      # First-run config, created as the user (a tmpfiles rule would make ~/.config root-owned on a
      # fresh card): driver off (no surprise head-mouse), metrics off. Yours to change after.
      preStart = ''
        d="''${XDG_CONFIG_HOME:-$HOME/.config}/xr_driver"; mkdir -p "$d"
        [ -e "$d/config.ini" ] || printf 'disabled=true\noutput_mode=mouse\nmetrics_disabled=true\n' > "$d/config.ini"
      '';
      serviceConfig = {
        ExecStart = "${xr-driver}/bin/xrDriver";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
