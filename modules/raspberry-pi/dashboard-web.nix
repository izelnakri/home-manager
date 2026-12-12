# The MHS screen's dashboard (sos-dashboard) in any browser on the tailnet: http://izels-pi4:8090/
# The same renderer draws it (so it always looks exactly like the panel), landscape and portrait,
# from live data every few seconds; the page (dashboard-web.html) picks the layout by the
# screen's orientation and swaps frames only once loaded.
#
# Tailnet (and the Pi's own hotspot) only: it shows logins and last commands. Not on the LAN:
# the firewall leaves the port closed there (tailscale0 is trusted, remote.nix).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.dashboardWeb;
  tools = pkgs.callPackage ../../pkgs/sos-rust { }; # the same build as mhs-screen.nix's
in
{
  options.sos.dashboardWeb = {
    enable = lib.mkEnableOption "the dashboard on the web (tailnet only)" // { default = true; };
    port = lib.mkOption { type = lib.types.port; default = 8090; };
    interval = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = "Seconds between frames (each frame also takes ~2.5 s to sample).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.sos-dashboard-last = { }; # (mhs-screen.nix creates it too, only with the panel)
    systemd.services.sos-dashboard-web = {
      description = "sos-dashboard in the browser (http://izels-pi4:${toString cfg.port}/, tailnet only)";
      after = [ "network.target" "dbus.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ tools pkgs.netpbm pkgs.darkhttpd pkgs.coreutils pkgs.findutils ];
      script = ''
        d=$RUNTIME_DIRECTORY
        install -m 0644 ${./dashboard-web.html} "$d/index.html"
        log=/tmp/requests # (darkhttpd's request log: outside what it serves; this service's own /tmp)
        : > "$log"
        darkhttpd "$d" --port ${toString cfg.port} --no-listing --no-server-id --log "$log" &
        frame() { # size name
          sos-dashboard --once --size "$1" --out "$d/$2.ppm" 2>/dev/null &&
            pnmtopng "$d/$2.ppm" > "$d/$2.png.tmp" 2>/dev/null && mv "$d/$2.png.tmp" "$d/$2.png"
          rm -f "$d/$2.ppm"
        }
        # A first frame of each, for whoever opens the page first.
        frame 1440x960 landscape
        frame 720x1280 portrait
        # Then only while someone looks, and only the shape they look at (round 13: two full frames
        # every 3 s, day and night, with nobody watching: part of a load of 40 on the Pi). The page
        # asks for its frame every few seconds; none asked for in the last minute: nobody's there.
        while true; do
          if [ -n "$(find "$log" -newermt '60 seconds ago' 2>/dev/null)" ]; then
            recent=$(tail -n 40 "$log")
            case $recent in *landscape.png*) frame 1440x960 landscape ;; esac
            case $recent in *portrait.png*) frame 720x1280 portrait ;; esac
            [ "$(stat -c %s "$log")" -lt 1000000 ] || : > "$log" # (kept small: RAM)
          fi
          sleep ${toString cfg.interval}
        done
      '';
      serviceConfig = {
        Restart = "always";
        RestartSec = 5;
        RuntimeDirectory = "sos-dashboard-web";
        # Read-only view of the system, like sos-dashboard itself (mhs-screen.nix).
        DynamicUser = true;
        SupplementaryGroups = [ "sos-dashboard-last" ]; # users' last commands
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
        SystemCallArchitectures = "native";
        LockPersonality = true;
        Nice = 15; # never competes with real work
      };
    };
  };
}
