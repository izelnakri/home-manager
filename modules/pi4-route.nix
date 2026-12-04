# One name per machine, always on its fastest link: `mosh izels-pi4` (or http://izels-pi4:5173,
# Moonlight, lan-mouse) goes over the USB-C cable when it's plugged in, else over whichever of the
# Pi's hotspot / Bluetooth / your Wi-Fi answers fastest, else over Tailscale. Nothing to look up
# or remember; `pi4-route` shows the choice and every candidate's round trip (pi4-access, on the
# Pi, still lists all addresses).
#
# How: a service probes each peer's candidates every 3 s (ping, 3 probes) and writes the winner
# into /etc/hosts, which every program reads before DNS. Rules: the lowest tier that answers
# wins; within a tier the lowest round trip, keeping the current route unless another is clearly
# faster (30% and 1 ms: no flapping). No direct link: no entry, so the name goes to DNS, i.e.
# Tailscale's MagicDNS. A static address counts only when it's on a directly attached network
# (we're on the peer's own cable / hotspot / Bluetooth network).
#
#   pi4.route.peers.<name> = [ { route = "usb"; tier = 1; address = "10.45.0.1"; } ... ];
#     address  fixed address of the peer on that link
#     mdns     its .local name (the same Wi-Fi)
#     lease    dnsmasq lease files (globs) to find it in by its DHCP host name (links the Pi serves)
#
# Note: a running mosh session keeps the address it started on (unplug the cable: it waits for
# it; Ctrl+^ . and `mosh izels-pi4` again takes the next best route). /etc/hosts becomes a plain
# file (NixOS rewrites it on switch; the service puts its lines back within 3 s).
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.route;
  conf = pkgs.writeText "pi4-route.json" (builtins.toJSON (lib.mapAttrs (_: map (c:
    lib.filterAttrs (_: v: v != null) c)) cfg.peers));
  pi4-route = pkgs.writeShellScriptBin "pi4-route" ''
    export PATH=${lib.makeBinPath (with pkgs; [ jq iproute2 iputils avahi gawk gnugrep gnused coreutils ])}:$PATH
    export PI4_ROUTE_CONF=${conf}
    exec ${pkgs.bash}/bin/bash ${./pi4-route.sh} "$@"
  '';
  candidate = lib.types.submodule {
    options = {
      route = lib.mkOption { type = lib.types.str; description = "Its name in pi4-route's output."; };
      tier = lib.mkOption { type = lib.types.ints.positive; default = 2; description = "Lower wins when it answers."; };
      address = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; };
      mdns = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; };
      lease = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; };
    };
  };
in {
  options.pi4.route = {
    peers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf candidate);
      default = { };
      description = "Machines to keep on their fastest link, by name, with their candidate links.";
    };
    # The Pi's links, as its modules set them up (usb-access, remote, bt-access): for the
    # machines that reach it.
    pi4Links = lib.mkOption {
      type = lib.types.listOf candidate;
      readOnly = true;
      default = [
        { route = "usb"; tier = 1; address = "10.45.0.1"; }
        { route = "hotspot"; address = "10.42.4.1"; }
        { route = "bluetooth"; address = "10.44.0.1"; }
        { route = "wifi"; mdns = "izels-pi4.local"; }
      ];
    };
  };

  config = lib.mkIf (cfg.peers != { }) {
    environment.systemPackages = [ pi4-route ];
    environment.etc.hosts.mode = "0644"; # a file the service can edit, not a store symlink
    systemd.services.pi4-route = {
      description = "Peer names on their fastest link (/etc/hosts)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = "${lib.getExe pi4-route} daemon";
        Restart = "always";
        RestartSec = 3;
        RuntimeDirectory = "pi4-route";
        RuntimeDirectoryPreserve = true; # pi4-route (status) reads it
      };
    };
  };
}
