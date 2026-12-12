# Easy names for a machine's web UIs, from every device on the tailnet:
#   http://izels-pi4              a start page listing everything below
#   http://dashboard.izels-pi4    http://shell.izels-pi4    http://desktop.izels-pi4    ...
# Any NixOS machine: import this, set tailnetSites.sites; names are <site>.<hostname>.
#
# How it works: Tailscale's MagicDNS names machines only (izels-pi4), not names under them.
# Split DNS, set ONCE per machine in the Tailscale admin console, fills that gap:
#   DNS → Nameservers → Add nameserver → Custom → this machine's Tailscale IP
#   (`tailscale ip -4`), turn on "Restrict to domain", domain: the hostname (izels-pi4).
# Every tailnet device then asks this machine for *.izels-pi4; a small dnsmasq here answers with
# the machine's own address, and Caddy routes each name to its service. Also resolved without
# Split DNS: on the machine itself (/etc/hosts) and by devices on its own hotspot.
#
# Plain HTTP on purpose: Tailscale already encrypts every connection end to end (WireGuard), and
# it needs no certificates on any device. Browsers: type it with http:// the first time
# (http://shell.izels-pi4), afterwards the address bar completes it.
# Tested in a VM: tests/tailnet-sites.nix (a second machine resolves the names via this one).
{ config, lib, pkgs, ... }:
let
  cfg = config.tailnetSites;
  inherit (lib) mkOption types;

  siteModule = { name, ... }: {
    options = {
      description = mkOption { type = types.str; default = name; description = "Shown on the start page."; };
      aliases = mkOption { type = types.listOf types.str; default = [ ]; description = "More names for the same site."; };
      upstream = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "http://127.0.0.1:8090";
        description = "Where requests go (http:// or https://).";
      };
      insecureTls = mkOption { type = types.bool; default = false; description = "Accept the upstream's self-signed certificate."; };
      root = mkOption { type = types.nullOr types.path; default = null; description = "Static files to serve (instead of an upstream)."; };
      index = mkOption { type = types.nullOr types.str; default = null; description = "Redirect / here (e.g. an app's start URL)."; };
      websockets = mkOption {
        type = types.attrsOf types.str;
        default = { };
        example = { "/websockify" = "127.0.0.1:5901"; };
        description = "Paths proxied to a WebSocket upstream (next to root/upstream).";
      };
      tailnetOnly = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Answer only tailnet devices (Tailscale encrypts their traffic) and this machine: plain
          HTTP on other networks (a hotspot) could be read, a login typed into it too.
        '';
      };
    };
  };

  names = site: [ site ] ++ cfg.sites.${site}.aliases;
  fqdn = n: "${n}.${cfg.domain}";
  allNames = [ cfg.domain ] ++ map fqdn (lib.concatMap names (lib.attrNames cfg.sites));

  # Tailscale's addresses (CGNAT range, its IPv6 prefix) and this machine.
  tailnetAndLocal = "100.64.0.0/10 fd7a:115c:a1e0::/48 127.0.0.0/8 ::1";
  # The machine's own links (cfg.https.localAddresses: its address with the link's prefix, which
  # Caddy reads as that whole network).
  links = lib.concatStringsSep " " cfg.https.localAddresses;
  # HTTPS on: a certificate from Caddy's own authority, and plain HTTP from the own links sent to
  # HTTPS (not encrypted by Tailscale there). Over Tailscale, plain HTTP stays as it was.
  tlsBlock = lib.optionalString cfg.https.enable (''
    tls internal
  '' + lib.optionalString (links != "") ''
    @plainOnLink {
      protocol http
      remote_ip ${links}
    }
    redir @plainOnLink https://{host}{uri} 308
  '');
  siteBlock = site: s: tlsBlock + (if s.tailnetOnly then ''
    @outside not remote_ip ${tailnetAndLocal} ${lib.optionalString cfg.https.enable links}
    handle @outside {
      respond "${fqdn site}: over Tailscale${lib.optionalString cfg.https.enable " or this machine's own links"} only" 403
    }
    handle {
      ${siteContent s}
    }
  '' else siteContent s);
  # (Was: no HTTPS; logins on Tailscale only, nothing on the machine's own links.)
  siteContent = s: lib.concatStringsSep "\n" (lib.filter (l: l != "") [
    (lib.optionalString (s.index != null) "redir / ${s.index}")
    (lib.concatStrings (lib.mapAttrsToList (path: to: ''
      handle ${path} {
        reverse_proxy ${to}
      }
    '') s.websockets))
    "handle {"
    (lib.optionalString (s.root != null) "  root * ${s.root}\n  file_server")
    (lib.optionalString (s.upstream != null) ''
      reverse_proxy ${s.upstream} {
        ${lib.optionalString s.insecureTls "transport http {\n    tls_insecure_skip_verify\n  }"}
      }
    '')
    "}"
  ]);

  startPage = pkgs.writeTextDir "index.html" ''
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>${cfg.domain}</title>
    <style>
      :root{--bg:#000e14;--card:#0c241e;--text:#d6e3c6;--muted:#93a08c;--link:#85b1dd;--accent:#3a9d4b}
      body{margin:0;background:var(--bg);color:var(--text);font:16px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;padding:24px 16px}
      main{max-width:720px;margin:0 auto}
      h1{font-size:28px;margin:0 0 4px;color:var(--link)} p{color:var(--muted);margin:0 0 24px}
      a.site{display:block;background:var(--card);border-radius:10px;padding:14px 16px;margin:0 0 12px;color:var(--text);text-decoration:none}
      a.site:hover,a.site:focus{outline:2px solid var(--accent)}
      .name{font-size:20px;color:var(--link)} .desc{color:var(--text)} .alias{color:var(--muted);font-size:13px}
    </style></head><body><main>
    <h1>${cfg.domain}</h1>
    <p>Everything this machine shows in a browser, from any device on your tailnet.</p>
    ${lib.concatStrings (lib.mapAttrsToList (site: s: ''
      <a class="site" href="http://${fqdn site}/"><div class="name">${fqdn site}</div><div class="desc">${s.description}</div>${
        lib.optionalString (s.aliases != [ ]) ''<div class="alias">also: ${lib.concatMapStringsSep ", " fqdn s.aliases}</div>''}</a>
    '') cfg.sites)}
    </main></body></html>
  '';
in
{
  options.tailnetSites = {
    enable = lib.mkEnableOption "easy *.<hostname> names for this machine's web UIs on the tailnet";
    domain = mkOption {
      type = types.str;
      default = config.networking.hostName;
      description = "Names are <site>.<domain>; the bare domain is the start page.";
    };
    interface = mkOption {
      type = types.str;
      default = "tailscale0";
      description = "Interface whose (first IPv4) address the names point to and DNS answers on.";
    };
    hotspotAddress = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "10.42.4.1";
      description = "This machine's address on its own NetworkManager hotspot: devices there resolve the names too.";
    };
    sites = mkOption {
      type = types.attrsOf (types.submodule siteModule);
      default = { };
      description = "site name -> what it serves.";
    };
    https = {
      enable = lib.mkEnableOption ''
        HTTPS too (Caddy's own certificate authority, `tls internal`), and the sites on this
        machine's own links (localAddresses: its hotspot, Bluetooth network, USB cable). A device
        trusts the authority once: http://<domain>/ca.crt. Plain HTTP from those links is sent to
        HTTPS: their traffic isn't encrypted by Tailscale, and a hotspot's password may be public'';
      localAddresses = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "10.42.4.1/24" "10.44.0.1/24" ];
        description = "This machine's address on each of its own links, with the link's prefix length.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.caddy = {
      enable = true;
      # Plain HTTP: Tailscale encrypts (see the top). HTTPS on: Caddy's own certificates (no
      # automatic redirect: tlsBlock decides per link; nor trying to install its authority into
      # this machine's trust store, which it can't as its own user).
      globalConfig = if cfg.https.enable then ''
        auto_https disable_redirects
        skip_install_trust
      '' else "auto_https off";
      virtualHosts = {
        # The start page: the bare name, and any other name/address this machine is reached by.
        # HTTPS on: also its authority's certificate, for a device to trust once (Android: open
        # it, install as a CA certificate).
        ":80" = {
          logFormat = "output discard";
          extraConfig = lib.optionalString cfg.https.enable ''
            handle /ca.crt {
              root * /var/lib/caddy/.local/share/caddy/pki/authorities/local
              rewrite * /root.crt
              header Content-Type application/x-x509-ca-cert
              file_server
            }
          '' + ''
            root * ${startPage}
            file_server
          '';
        };
      } // lib.optionalAttrs cfg.https.enable {
        "https://${cfg.domain}" = {
          logFormat = "output discard";
          extraConfig = ''
            tls internal
            root * ${startPage}
            file_server
          '';
        };
      } // lib.mapAttrs' (site: s: lib.nameValuePair
        (lib.concatMapStringsSep ", " (n: "http://${fqdn n}${lib.optionalString cfg.https.enable ", https://${fqdn n}"}") (names site))
        {
          # No access log: no SD-card write per request, no record of every visit (errors still
          # go to the journal, Caddy's global log).
          logFormat = "output discard";
          extraConfig = siteBlock site s;
        }) cfg.sites;
    };

    # Caddy's upstream unit says Requires=network-online.target: every boot would then wait for
    # (and without Wi-Fi, time out on) NetworkManager-wait-online. Caddy listens on all addresses
    # and proxies to local services: it needs no network to start. A drop-in can't remove a
    # dependency (systemd ignores an empty Requires= for those), so: the same package, with its
    # unit file minus that line (no rebuild). Caught by checks.*.pi4-host.
    services.caddy.package = lib.mkDefault (pkgs.symlinkJoin {
      name = "caddy-${pkgs.caddy.version}";
      paths = [ pkgs.caddy ];
      postBuild = ''
        unit=$out/lib/systemd/system/caddy.service
        rm "$unit"
        sed -e '/^Requires=network-online\.target$/d' -e 's/ network-online\.target//' \
          ${pkgs.caddy}/lib/systemd/system/caddy.service > "$unit"
      '';
      meta.mainProgram = "caddy";
      inherit (pkgs.caddy) version;
    });

    # DNS for *.<domain>, on the tailnet address only (Split DNS sends those lookups here).
    systemd.services.tailnet-sites-dns = {
      description = "DNS for *.${cfg.domain} on ${cfg.interface} (tailnet Split DNS)";
      after = [ "network.target" "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.iproute2 pkgs.gawk pkgs.dnsmasq ];
      script = ''
        ip=""
        for _ in $(seq 60); do
          ip=$(ip -4 -o addr show dev ${cfg.interface} 2>/dev/null | awk '{ sub("/.*", "", $4); print $4; exit }')
          [ -n "$ip" ] && break
          sleep 2
        done
        [ -n "$ip" ] || { echo "no IPv4 address on ${cfg.interface} yet; retrying"; exit 1; }
        echo "*.${cfg.domain} -> $ip"
        # Only *.${cfg.domain} (and the bare name): everything else is refused, never forwarded.
        exec dnsmasq --keep-in-foreground --log-facility=- --no-resolv --no-hosts --no-poll \
          --bind-interfaces --listen-address="$ip" --address=/${cfg.domain}/"$ip"
      '';
      serviceConfig = {
        Restart = "always";
        RestartSec = 10;
      };
    };

    # The machine itself, and devices on its own hotspot.
    networking.hosts."127.0.0.1" = allNames;
    environment.etc = lib.mkIf (cfg.hotspotAddress != null) {
      "NetworkManager/dnsmasq-shared.d/tailnet-sites.conf".text = "address=/${cfg.domain}/${cfg.hotspotAddress}\n";
    };

    networking.firewall.interfaces.${cfg.interface} = {
      allowedTCPPorts = [ 53 80 ] ++ lib.optional cfg.https.enable 443;
      allowedUDPPorts = [ 53 ];
    };
    # The own links: HTTP (the start page, the authority's certificate, the redirect) and HTTPS,
    # from that link's network to this machine's address on it only (never the home LAN on the
    # same radio).
    networking.firewall.extraCommands = lib.mkIf cfg.https.enable (lib.concatMapStrings (a: ''
      iptables -I nixos-fw -s ${a} -d ${lib.head (lib.splitString "/" a)} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept
    '') cfg.https.localAddresses);
  };
}
