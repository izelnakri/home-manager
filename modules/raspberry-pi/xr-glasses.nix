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
# The XR desktops on top: Breezy (GNOME boot entry, modules/raspberry-pi/gnome.nix, with its own
# build of this driver: pi4.xrGlasses.package) and Stardust XR (xr-stardust, ./stardust.nix).
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.xrGlasses;
  xr-driver = cfg.package;
  pi4-notify = pkgs.callPackage ./pi4-notify.nix { };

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
  # Plug-and-play glasses on any output: the Pi's HDMI, or a DisplayLink adapter's HDMI (both
  # through VITURE's HDMI → USB-C adapter: the glasses only take USB-C DisplayPort video, which
  # the Pi has no port for). Hyprland announces new screens on its event socket; when one is
  # named like XR glasses, it gets 1920x1080 at the highest refresh it offers (VITURE One: up to
  # 120 Hz), goes right of the other screens, and a notification says how to start head tracking.
  # Started with the session (hosts/izels-pi4/files/hyprland.lua).
  pi4-display-watch = pkgs.writeShellApplication {
    name = "pi4-display-watch";
    runtimeInputs = (with pkgs; [ socat jq coreutils gnugrep ]) ++ [ pi4-notify ];
    text = ''
      sock="''${XDG_RUNTIME_DIR:?}/hypr/''${HYPRLAND_INSTANCE_SIGNATURE:?}/.socket2.sock"
      glasses() {
        name=$1
        mode=$(hyprctl monitors all -j | jq -r --arg n "$name" '
          .[] | select(.name == $n) | .availableModes[]
          | select(startswith("1920x1080@")) | sub("Hz$"; "")' |
          sort -t@ -k2 -n -r | awk -F@ '$2 <= 121 { print; exit }')
        mode=''${mode:-1920x1080@60}
        hyprctl eval "hl.monitor({ output = '$name', mode = '$mode', position = 'auto-right', scale = 1 })" >/dev/null
        pi4-notify --app-name="XR glasses" "XR glasses on $name ($mode)" "SUPER+G: head moves the mouse; SUPER+SHIFT+G or xr-glasses off: stop"
        echo "glasses on $name: $mode"
      }
      # Already connected when the session starts:
      hyprctl monitors all -j | jq -r '.[] | select(.description | test("viture|xreal|rokid|rayneo"; "i")) | .name' |
        while read -r n; do glasses "$n"; done
      socat -U - "UNIX-CONNECT:$sock" | while IFS= read -r line; do
        case "$line" in
          monitoraddedv2'>>'*)
            rest=''${line#*>>}; rest=''${rest#*,}; name=''${rest%%,*}; desc=''${rest#*,}
            if printf '%s' "$desc" | grep -qiE 'viture|xreal|rokid|rayneo'; then glasses "$name"; fi ;;
        esac
      done
    '';
  };
in
{
  options.pi4.xrGlasses = {
    enable = lib.mkEnableOption "XR glasses (VITURE One) as a display + XRLinuxDriver head tracking";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../../pkgs/xr-linux-driver.nix { };
      description = "The XRLinuxDriver build (GNOME with Breezy uses the one Breezy ships with).";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose session runs the head-tracking driver.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ xr-driver xr-glasses pkgs.usbutils pi4-display-watch ];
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
