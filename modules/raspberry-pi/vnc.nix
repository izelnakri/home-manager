# The Pi's Hyprland desktop over VNC (wayvnc), for a phone/tablet/Quest as screen + keyboard +
# mouse in one app. Sharp text at low bandwidth and almost no CPU (only changed screen regions
# are sent; no video encoder, which the Pi 4 lacks in hardware), so it suits coding better
# than a video stream.
#
#   sos.vnc.enable = true;   (on in the default image)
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
  cfg = config.sos.vnc;
  # neatvnc links FFmpeg (optional H.264 encoding); the full FFmpeg drags in SDL + ibus, whose
  # cross build fails. The headless FFmpeg (also Sunshine's) has the same encoders.
  wayvnc0 = pkgs.wayvnc.override {
    neatvnc = pkgs.neatvnc.override { ffmpeg = pkgs.ffmpeg-headless; };
  };
  # preferScreencopy: wlr-screencopy before ext-image-copy-capture, which wayvnc 0.10 always takes
  # when offered: Phosh's phoc (0.4x) offers it with frame formats wayvnc can't use ("No supported
  # buffer formats were found", the viewer disconnects); grim's screencopy works there.
  wayvnc = if !cfg.preferScreencopy then wayvnc0 else wayvnc0.overrideAttrs (o: {
    postPatch = (o.postPatch or "") + ''
      sed -i '0,/return desktop_capture_impl.create(source, render_cursor);/s//&\n\tif (wayland->zwlr_screencopy_manager_v1)\n\t\treturn wlr_screencopy_impl.create(source, render_cursor);/' src/screencopy-interface.c
      # The cursor's own capture (ext only, 0x0 on a phone without a pointer) off: no cursor, as wayvnc
      # handles when a compositor lacks it.
      sed -i 's/return ext_image_copy_capture_impl.create_cursor(source, seat);/return NULL;/' src/screencopy-interface.c
      [ "$(grep -c 'return wlr_screencopy_impl.create' src/screencopy-interface.c)" = 2 ]
      ! grep -q 'ext_image_copy_capture_impl.create_cursor' src/screencopy-interface.c
    '';
  });
  webKey = rec {
    dir = "${config.users.users.${cfg.user}.home}/.local/state/wayvnc";
    file = "${dir}/web-rsa.pem";
  };
  webConfig = pkgs.writeText "wayvnc-web.config" ''
    enable_auth=true
    enable_pam=true
    rsa_private_key_file=${webKey.file}
  '';
in
{
  options.sos.vnc = {
    enable = lib.mkEnableOption "wayvnc on the Hyprland session (localhost only, use an SSH tunnel)";
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose Hyprland session is shared.";
    };
    preferScreencopy = lib.mkEnableOption "wlr-screencopy over ext-image-copy-capture (for Phosh's phoc)";
    port = lib.mkOption {
      type = lib.types.port;
      default = 5900;
      description = "VNC port on 127.0.0.1.";
    };
    websocketPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = 5901;
      description = ''
        A second wayvnc on 127.0.0.1 speaking WebSocket: the desktop in a browser (noVNC,
        http://desktop.izels-pi4 via modules/raspberry-pi/sites.nix). null: off.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ wayvnc ];
    security.pam.services.wayvnc = { }; # the browser desktop's login (wayvnc-web)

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
    # The same desktop for browsers (WebSocket). Its own control socket: two wayvncs run side by
    # side; each only captures the screen while a client is connected. A login of its own (your
    # Linux user + password, PAM), the connection encrypted (RSA-AES, noVNC supports it): a
    # browser reaches it without SSH. (Port 5900 needs none: only SSH tunnels reach it.)
    systemd.user.services.wayvnc-web = lib.mkIf (cfg.websocketPort != null) {
      description = "VNC over WebSocket for the Hyprland desktop (127.0.0.1, for noVNC)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      startLimitIntervalSec = 0;
      serviceConfig = {
        # Its key, made once: what wayvnc's README suggests.
        ExecStartPre = pkgs.writeShellScript "wayvnc-web-key" ''
          mkdir -p "${webKey.dir}"
          [ -s "${webKey.file}" ] || ${pkgs.openssh}/bin/ssh-keygen -q -m pem -t rsa -N "" -f "${webKey.file}"
        '';
        ExecStart = "${wayvnc}/bin/wayvnc --config=${webConfig} --render-cursor --websocket --socket=%t/wayvncctl-web 127.0.0.1 ${toString cfg.websocketPort}";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
