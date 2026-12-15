# The phone on a dock (round 15): its USB-C into a DisplayLink dock or adapter (the Acasis DS0602:
# 2x HDMI, keyboard and mouse on its USB ports), and the Pi's desktop on those screens.
#
#   - DisplayLink: the Pi's module (../raspberry-pi/displaylink.nix: evdi, built for the phone's
#     kernel here, + DisplayLinkManager), sandboxed as on the Pi (../displaylink-sandbox.nix: its
#     own throwaway user, no root, no network, no /home);
#   - `sos-session hyprland`: the Pi's Hyprland (/etc/hypr/hyprland.lua, the same file, and its
#     top bar) on every screen with connectors, the phone's own first; `sos-session phosh` back;
#   - awake while docked: a DisplayLink device plugged in holds off sleep (the sandboxed manager
#     can't be told about a suspend: its pipes are in its private /tmp), and a docked phone is a
#     desktop anyway.
# The USB-C port turns host by itself when a dock is plugged in (UCSI: /sys/class/usb_role); the
# cable's SSH (usb-net.nix) is then off until the cable to a computer is back.
{ config, lib, pkgs, ... }:
let
  hyprland = config.programs.hyprland.package;
  # The cards Hyprland drives: every one with connectors, the phone's own (DSI) first, DisplayLink's
  # (evdi: DVI-I connectors) after it. (As the Pi's tty1 launcher, which skips its render-only v3d.)
  start = pkgs.writeShellScript "sos-hyprland-start" ''
    cfg=$HOME/.config/hypr/hyprland.lua
    [ -f "$cfg" ] || cfg=/etc/hypr/hyprland.lua
    own="" extra=""
    for c in /sys/class/drm/card[0-9]*; do
      n=''${c##*/}
      case $n in *-*) continue ;; esac
      ls -d "$c/$n"-* >/dev/null 2>&1 || continue
      if ls -d "$c/$n"-DVI-I-* >/dev/null 2>&1; then extra="''${extra:+$extra:}/dev/dri/$n"
      else own="''${own:+$own:}/dev/dri/$n"; fi
    done
    cards="$own''${own:+''${extra:+:}}$extra"
    [ -z "$cards" ] || export AQ_DRM_DEVICES="$cards"
    echo "Hyprland on ''${AQ_DRM_DEVICES:-?} with $cfg"
    exec ${hyprland}/bin/start-hyprland -- --config "$cfg"
  '';
  docked = pkgs.writeShellScript "sos-dock-awake" ''
    # While any DisplayLink device (USB vendor 17e9) is plugged in.
    while ${pkgs.gnugrep}/bin/grep -qx 17e9 /sys/bus/usb/devices/*/idVendor 2>/dev/null; do
      ${pkgs.coreutils}/bin/sleep 5
    done
  '';
in
{
  imports = [ ../raspberry-pi/displaylink.nix ];

  sos.displaylink.enable = true; # (and its sandbox, sos.displaylink.sandbox: on by default there)
  # Its screens' modes (../sos-display.nix): the phone's 8 cores and Adreno 810 draw and compress
  # 4K at 60 Hz (the Pi: 1440p); on USB 2.0 still 1080p, the link's limit.
  sos.display.budget.usb3 = 3840 * 2160 * 60;
  # (DisplayLinkManager is closed source: allowed by name in configuration.nix, as the firmware.)

  # The Pi's Hyprland config, the same file (its binds, its look, ironbar and mako at start;
  # the Pi-only lines check `command -v` first).
  environment.etc."hypr/hyprland.lua".source = ../../hosts/izels-pi4/files/hyprland.lua;
  environment.systemPackages = [ pkgs.alacritty ]; # (its terminal: SUPER+Return, Ctrl+Alt+T)
  # (Was: ExecStart = "${config.programs.hyprland.package}/bin/Hyprland"; Hyprland's own config,
  #  on the phone's screen only.)
  systemd.services.sos-hyprland.serviceConfig.ExecStart = lib.mkForce "${start}";

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="17e9", TAG+="systemd", ENV{SYSTEMD_WANTS}+="sos-dock-awake.service"
  '';
  systemd.services.sos-dock-awake = {
    description = "Awake while docked (a DisplayLink device on USB)";
    serviceConfig.ExecStart = "${config.systemd.package}/bin/systemd-inhibit --what=sleep:idle --who=sos-dock --why=docked --mode=block ${docked}";
  };
}
