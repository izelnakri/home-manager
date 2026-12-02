# The MHS screen's dashboard (pi4-dashboard) in any browser on the tailnet: http://izels-pi4:8090/
# The same renderer draws it (so it always looks exactly like the panel), landscape and portrait,
# from live data every few seconds; the page (dashboard-web.html) picks the layout by the
# screen's orientation and swaps frames only once loaded.
#
# Tailnet (and the Pi's own hotspot) only: it shows logins and last commands. Not on the LAN:
# the firewall leaves the port closed there (tailscale0 is trusted, remote.nix).
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.dashboardWeb;
  tools = pkgs.callPackage ../../pkgs/pi4-rust { }; # the same build as mhs-screen.nix's
in
{
  options.pi4.dashboardWeb = {
    enable = lib.mkEnableOption "the dashboard on the web (tailnet only)" // { default = true; };
    port = lib.mkOption { type = lib.types.port; default = 8090; };
    interval = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = "Seconds between frames (each frame also takes ~2.5 s to sample).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.pi4-dashboard-last = { }; # (mhs-screen.nix creates it too, only with the panel)
    systemd.services.pi4-dashboard-web = {
      description = "pi4-dashboard in the browser (http://izels-pi4:${toString cfg.port}/, tailnet only)";
      after = [ "network.target" "dbus.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ tools pkgs.netpbm pkgs.darkhttpd pkgs.coreutils ];
      script = ''
        d=$RUNTIME_DIRECTORY
        install -m 0644 ${./dashboard-web.html} "$d/index.html"
        darkhttpd "$d" --port ${toString cfg.port} --no-listing --no-server-id &
        frame() { # size name
          pi4-dashboard --once --size "$1" --out "$d/$2.ppm" 2>/dev/null &&
            pnmtopng "$d/$2.ppm" > "$d/$2.png.tmp" 2>/dev/null && mv "$d/$2.png.tmp" "$d/$2.png"
          rm -f "$d/$2.ppm"
        }
        while true; do
          frame 1440x960 landscape
          frame 720x1280 portrait
          sleep ${toString cfg.interval}
        done
      '';
      serviceConfig = {
        Restart = "always";
        RestartSec = 5;
        RuntimeDirectory = "pi4-dashboard-web";
        # Read-only view of the system, like pi4-dashboard itself (mhs-screen.nix).
        DynamicUser = true;
        SupplementaryGroups = [ "pi4-dashboard-last" ]; # users' last commands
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
