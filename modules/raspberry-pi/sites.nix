# The Pi's web UIs under easy names on the tailnet (modules/tailnet-sites.nix explains how; one
# Split DNS entry in the Tailscale admin console makes them work on every device):
#   http://izels-pi4              start page
#   http://dashboard.izels-pi4    status dashboard, same as the MHS screen   (also: status)
#   http://desktop.izels-pi4      the Hyprland desktop in the browser (noVNC) (also: vnc)
#   http://shell.izels-pi4        a terminal, with the normal login (ttyd)   (also: term)
#   http://stream.izels-pi4       Sunshine: Moonlight pairing + settings      (also: sunshine)
# Over Tailscale only, which encrypts them (plain HTTP elsewhere could be read): the firewall
# opens port 80 on tailscale0 alone, and the logins (shell, desktop, stream) refuse anything else
# themselves too (tailnetOnly), should a rule ever open it.
{ config, lib, pkgs, ... }:
# let
#   hotspot = config.sos.hotspot.address or null; # remote.nix: "10.42.4.1/24"
# in
{
  imports = [ ../tailnet-sites.nix ];

  tailnetSites = {
    enable = true;
    # Not on the hotspot any more: its password is public, so it gets SSH + mosh (remote.nix,
    # which answers the name izels-pi4 there too).
    # hotspotAddress = if hotspot == null then null else lib.head (lib.splitString "/" hotspot);
    # Now on them again, encrypted (round 9): HTTPS from Caddy's own authority on the hotspot,
    # Bluetooth and USB-C (a phone there, not on Tailscale: https://desktop.izels-pi4 ...; trust
    # http://izels-pi4/ca.crt once). Their DNS already answers *.izels-pi4 (remote.nix, the
    # cable's and Bluetooth's dnsmasq: address=/izels-pi4/ covers every name under it).
    https = {
      enable = true;
      localAddresses = [
        (config.sos.hotspot.address or "10.42.4.1/24")
        "${config.sos.bluetooth.access.network.address or "10.44.0.1"}/24"
        "${config.sos.usb.access.address or "10.45.0.1"}/24"
      ];
    };
    sites = {
      dashboard = {
        description = "Status dashboard: the same as the MHS screen, live";
        aliases = [ "status" ];
        upstream = "http://127.0.0.1:${toString config.sos.dashboardWeb.port}";
      };
      shell = {
        description = "A terminal in the browser: log in as on the console";
        aliases = [ "term" ];
        tailnetOnly = true;
        upstream = "http://127.0.0.1:${toString config.services.ttyd.port}";
      };
    } // lib.optionalAttrs (config.sos.vnc.enable && config.sos.vnc.websocketPort != null) {
      desktop = {
        description = "The desktop in the browser (noVNC): log in with your user + password";
        aliases = [ "vnc" ];
        tailnetOnly = true;
        root = "${pkgs.novnc}/share/webapps/novnc";
        # Connect at once, scale to the window, reconnect after a Hyprland restart.
        index = "/vnc.html?autoconnect=true&reconnect=true&resize=scale&path=websockify";
        websockets."/websockify" = "127.0.0.1:${toString config.sos.vnc.websocketPort}";
      };
    } // lib.optionalAttrs config.sos.streaming.sunshine.enable {
      stream = {
        description = "Sunshine: pair Moonlight, streaming settings";
        aliases = [ "sunshine" ];
        tailnetOnly = true;
        upstream = "https://127.0.0.1:47990";
        insecureTls = true; # Sunshine's own self-signed certificate, on localhost
      };
    };
  };

  # The terminal: `login` (PAM: user + password, like the console), loopback only; the tailnet
  # reaches it through Caddy as shell.izels-pi4.
  services.ttyd = {
    enable = true;
    interface = "lo";
    port = 7681;
    writeable = true;
    clientOptions = {
      fontSize = "15";
      titleFixed = "${config.networking.hostName} shell";
    };
  };
}
