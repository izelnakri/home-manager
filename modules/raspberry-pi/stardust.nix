# Stardust XR: a 3D desktop (Rust, Wayland). Apps are panels you place around you in space, next
# to real 3D apps. Started on demand from the Hyprland desktop:
#
#   sos.stardust.enable = true;   (on in the default image; built natively only, like GNOME)
#
#   xr-stardust          VITURE glasses on USB: in the glasses (OpenXR through Monado with this
#                        repo's VITURE driver, pkgs/monado-viture); else a window on the desktop
#   xr-stardust --flat   always the window ("flatscreen"): the mouse is the 3D pointer
#
# Flatscreen: Shift + Right-click + mouse looks around, Shift + Right-click + W/A/S/D (Q/E down/up)
# moves, Right-click drags a panel. Keyboard into a panel: the small "manifold" window on the
# desktop, while focused, types into the panel you're looking at.
#
# What starts inside (as Stardust's own "telescope" bundle does): flatland (2D apps as panels),
# the hexagon launcher (your installed apps), xwayland-satellite (X11 apps), manifold | simular.
# The Pi 4's GPU is the limit: expect a low frame rate in the glasses (the laptop and the
# Quest 3 are the place for long sessions); the 2D desktop + head-mouse and Breezy (GNOME) stay
# the light options.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.stardust;
  native = pkgs.stdenv.buildPlatform == pkgs.stdenv.hostPlatform;
  # The Pi's Monado: no camera/hand-tracking stacks (OpenCV, ONNX...), with the VITURE driver.
  monado = pkgs.callPackage ../../pkgs/monado-viture { withHeavyInputs = false; };

  startup = pkgs.writeShellScript "stardust-startup" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils xwayland-satellite stardust-xr-flatland
      stardust-xr-protostar stardust-xr-gravity stardust-xr-non-spatial-input ])}:$PATH
    xwayland-satellite :10 &
    export DISPLAY=:10
    flatland &
    gravity -- 0 0.0 -0.5 hexagon_launcher &
    WAYLAND_DISPLAY=$FLAT_WAYLAND_DISPLAY manifold | simular &
  '';

  xr-stardust = pkgs.writeShellApplication {
    name = "xr-stardust";
    runtimeInputs = with pkgs; [ coreutils gnugrep systemd stardust-xr-server ];
    text = ''
      # xr-stardust [--flat]   Stardust XR: in the VITURE glasses if connected, else a window.
      glasses() { grep -qx 35ca /sys/bus/usb/devices/*/idVendor 2>/dev/null; }
      if [ "''${1:-}" = --flat ] || ! glasses; then
        echo "Stardust XR in a window (mouse = 3D pointer). In the glasses: plug them in, run xr-stardust."
        exec stardust-xr-server --force-flatscreen -e ${startup}
      fi
      # The glasses' USB belongs to one driver at a time: Monado's, not the head-mouse one.
      echo "Stardust XR in the VITURE glasses (Monado). The head-mouse driver is paused until it ends."
      systemctl --user stop xr-driver.service || true
      export XR_RUNTIME_JSON=${monado}/share/openxr/1/openxr_monado.json
      # XRT_NO_STDIN: it reads commands from stdin otherwise, and with none (started from a
      # launcher, not a terminal) it fails to start: "epoll_ctl(stdin) failed" (round 15, the
      # xr-runtime test). (Was: ${monado}/bin/monado-service &)
      XRT_NO_STDIN=1 ${monado}/bin/monado-service &
      monado=$!
      trap 'kill $monado 2>/dev/null; systemctl --user start xr-driver.service' EXIT
      sleep 2
      stardust-xr-server -e ${startup}
    '';
  };
in
{
  options.sos.stardust.enable = lib.mkEnableOption "Stardust XR, the 3D desktop (xr-stardust)";

  config = lib.mkIf (cfg.enable && native) {
    environment.systemPackages = [ xr-stardust monado ] ++ (with pkgs; [
      stardust-xr-server stardust-xr-flatland stardust-xr-protostar stardust-xr-gravity
      stardust-xr-non-spatial-input xwayland-satellite
    ]);
    # USB/hidraw access to XR devices for the logged-in user (what nixpkgs' services.monado adds).
    services.udev.packages = [ pkgs.xr-hardware ];
  };
}
