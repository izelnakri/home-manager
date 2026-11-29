# The Pi's Hyprland desktop over VNC (wayvnc), for a phone/tablet/Quest as screen + keyboard +
# mouse in one app. Sharp text at low bandwidth and almost no CPU (only changed screen regions
# are sent; no video encoder, which the Pi 4 lacks in hardware), so it suits coding better
# than a video stream.
#
#   pi4.vnc.enable = true;   (on in the default image)
#
# Listens on 127.0.0.1 only: connect through SSH, which also does the login. Android: AVNC
# (F-Droid/Play, FOSS) → new server → host 127.0.0.1, port 5900 → "SSH tunnel": host
# izels-pi4 / izels-pi4.lan / 10.44.0.1 (Bluetooth), user izelnakri. Desktop: `ssh -L
# 5900:127.0.0.1:5900 izels-pi4` + any VNC viewer on localhost:5900.
#
# It shares the session Hyprland runs on the HDMI screen: log in there once (tty1 starts
# Hyprland); the service starts with your user session and waits until Hyprland is up.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.vnc;
  # neatvnc links FFmpeg (optional H.264 encoding); the full FFmpeg drags in SDL + ibus, whose
  # cross build fails. The headless FFmpeg (also Sunshine's) has the same encoders.
  wayvnc = pkgs.wayvnc.override {
    neatvnc = pkgs.neatvnc.override { ffmpeg = pkgs.ffmpeg-headless; };
  };
in
{
  options.pi4.vnc = {
    enable = lib.mkEnableOption "wayvnc on the Hyprland session (localhost only, use an SSH tunnel)";
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose Hyprland session is shared.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 5900;
      description = "VNC port on 127.0.0.1.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ wayvnc ];

    systemd.user.services.wayvnc = {
      description = "VNC server for the Hyprland desktop (127.0.0.1, reach it via SSH)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      # WAYLAND_DISPLAY reaches the user manager when Hyprland starts (hyprland.lua runs
      # dbus-update-activation-environment --systemd): until then this exits and retries.
      startLimitIntervalSec = 0;
      serviceConfig = {
        ExecStart = "${wayvnc}/bin/wayvnc --render-cursor 127.0.0.1 ${toString cfg.port}";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
