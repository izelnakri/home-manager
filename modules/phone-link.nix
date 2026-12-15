# Your phone and this machine as one: the KDE Connect protocol, via Valent (its GTK implementation;
# the GTK stack is already here for GNOME, where KDE Connect itself would pull in Qt + KDE).
#
#   sos.phoneLink.enable = true;
#
# Phone: install "KDE Connect" (F-Droid / Play), same network (Wi-Fi, the Pi's hotspot) or
# Tailscale (app → ⋮ → Add devices by IP → `izels-pi4`'s Tailscale address), pair once (accept the
# request in Valent: `valent` opens its window). Then: shared clipboard, the phone's notifications
# here (reply too), send files/links both ways, the phone as touchpad + keyboard, media controls,
# battery, ring the phone, SMS from the desktop. Works the same with Waydroid on a Linux phone.
#
# Security: TCP/UDP 1714-1764 (KDE Connect's ports); nothing works before pairing (TLS, both sides
# accept the other's key once).
{ config, lib, pkgs, ... }:
let cfg = config.sos.phoneLink; in {
  options.sos.phoneLink = {
    enable = lib.mkEnableOption "the phone link (KDE Connect protocol, Valent)";
    user = lib.mkOption { type = lib.types.str; default = "izelnakri"; description = "Whose session."; };
  };

  config = lib.mkIf cfg.enable {
    programs.kdeconnect = { enable = true; package = pkgs.valent; }; # + its firewall ports
    # In the background from login, also under Hyprland (which runs no XDG autostart entries).
    systemd.user.services.valent = {
      description = "Valent: the phone link (KDE Connect protocol)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      startLimitIntervalSec = 0; # needs the desktop (WAYLAND_DISPLAY): retries until it's up, like wayvnc
      serviceConfig = {
        ExecStart = "${pkgs.valent}/bin/valent --gapplication-service";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
