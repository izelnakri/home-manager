# The Pi as a router (round 12, 2026-12-09): what OpenWRT does by default and this setup lacked,
# for every network it shares (the hotspot, its fallback, USB, Bluetooth). See README "Router".
#
#   MSS clamping      TCP through the Pi sized to the path's MTU: over a phone's tethering, or any
#                     link with a smaller MTU, big downloads otherwise stall (lost ICMP)
#   BBR               the Pi's own uploads keep their speed over lossy Wi-Fi / mobile links
#                     (forwarded traffic is the devices' own TCP; fq_codel, the default, stays)
#   RPS               packets spread over all 4 cores (each NIC has one queue: one core did it all)
#   DNS cache         10,000 names, not dnsmasq's 150 (the hotspot's and NetworkManager's shares)
#   vnstat            traffic per interface, kept (vnstat -d / -m / -h); the bar's live rate too
#   connectivity      a link without internet never carries the Pi's traffic while another works
#   blockAds          (off) ads and trackers answered 0.0.0.0 for devices on the Pi's networks
#                     (StevenBlack's list, updated with nixpkgs)
#   ipv6              IPv6 alongside IPv4 for the devices on the Pi's networks: their own
#                     addresses (fd42:5049:3400::/48: the hotspot alongside Wi-Fi :1::, Bluetooth :3::; the
#                     Pi is ::1), announced by the same dnsmasq that hands out IPv4, and NAT66 out
#                     of whichever uplink has IPv6. Private addresses, as their IPv4 ones are:
#                     devices still prefer IPv4 where a site has both (RFC 6724), and reach
#                     IPv6-only sites through the Pi.
#                     (IPv4 only: USB, and NetworkManager's fallback hotspot: see below.)
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.router;
  # (fd: private; 42 5049 34: "B", "PI", "4"; per machine: sos.router.ula, the Fairphone its own)
  ula = config.sos.router.ula;
  common = ''
    cache-size=10000
  '' + lib.optionalString cfg.blockAds ''
    addn-hosts=${pkgs.stevenblack-blocklist}/hosts
  '';
  dnsmasqConf = pkgs.writeText "sos-router-dnsmasq.conf" common;
  # sos-netd's hotspot (alongside Wi-Fi): also IPv6. Its dnsmasq listens on every address of
  # uap0, the link-local one its router advertisements name as DNS server too. (Not
  # NetworkManager's: it listens on 10.42.4.1 alone, so its fallback hotspot stays IPv4.)
  netdConf = pkgs.writeText "sos-netd-dnsmasq.conf" (common + lib.optionalString cfg.ipv6 (ra "uap0"));
  # Router advertisements: the prefix (SLAAC), the Pi as router and DNS server (RFC 8106).
  ra = i: "enable-ra\ndhcp-range=::,constructor:${i},ra-stateless,64,12h\n";
in
{
  options.sos.router.ipv6 = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "IPv6 (private addresses, NAT66) alongside IPv4 for the devices on the Pi's networks.";
  };
  options.sos.router.ula = lib.mkOption {
    type = lib.types.str;
    default = "fd42:5049:3400"; # (was readOnly: two machines, one network each, must differ)
    description = "The /48 the machine's networks number IPv6 from (usb-access.nix, bt-access.nix, remote.nix).";
  };
  options.sos.router.raArgs = lib.mkOption {
    type = lib.types.functionTo (lib.types.listOf lib.types.str);
    default = _: [ ];
    internal = true;
    description = "dnsmasq arguments for IPv6 on an interface (empty with ipv6 off).";
  };
  options.sos.router.blockAds = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Answer ads and trackers with 0.0.0.0 for devices on the Pi's networks (hotspot, USB,
      Bluetooth): StevenBlack's unified hosts list (~80k names). The Pi's own DNS is untouched.
      Off: a list can break a site (a shop's checkout, a link shortener).
    '';
  };

  config = lib.mkMerge [ {
    boot.kernelModules = [ "tcp_bbr" ];
    boot.kernel.sysctl."net.ipv4.tcp_congestion_control" = "bbr";

    # (-C first: the firewall reloads its own chains, not mangle's, so -A alone would pile up.)
    # The iptables firewall (the Pi); nftables (the Fairphone, whose kernel lacks old xt_* matches): its own table.
    networking.firewall.extraCommands = lib.mkIf (!config.networking.nftables.enable) ''
      iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null ||
        iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
    '';
    networking.firewall.extraStopCommands = lib.mkIf (!config.networking.nftables.enable) ''
      iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true
    '';
    networking.nftables.tables.sos-mss = lib.mkIf config.networking.nftables.enable {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority mangle; policy accept;
          tcp flags syn / syn,rst tcp option maxseg size set rt mtu
        }
      '';
    };

    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="net", KERNEL=="end*|eth*|wl*|uap*|usb*|enx*|bnep*|pan*", ATTR{queues/rx-0/rps_cpus}="f"
    '';

    # NetworkManager's shared networks (the fallback hotspot, USB, Bluetooth) and sos-netd's own.
    environment.etc."NetworkManager/dnsmasq-shared.d/sos-router.conf".source = dnsmasqConf;
    systemd.services.sos-netd.environment.DNSMASQ_CONF = "${netdConf}";

    services.vnstat.enable = true;

    # NetworkManager checks each link really reaches the internet (every 60 s; GNOME's check
    # page, as GNOME uses): a link without it gets +20000 on its route metric, so the Pi never
    # routes into a dead end while another link works (round 12: a phone's tethering without
    # internet took over, metric 100). A hotel Wi-Fi behind a login page counts as no internet
    # too, until you log in.
    networking.networkmanager.settings.connectivity = {
      uri = "http://nmcheck.gnome.org/check_network_status.txt";
      response = "NetworkManager is online";
      interval = 60;
    };
  }
  (lib.mkIf cfg.ipv6 {
    # Forwarding on (and the Pi's own uplinks still take router advertisements: accept_ra 2).
    networking.nat.enableIPv6 = true;
    networking.nat.internalIPv6s = [ "${ula}::/48" ];
    systemd.services.sos-netd.environment.ADDR6 = "${ula}:1::1/64";
    # DHCPv6 (DNS servers, asked from link-local addresses) and DNS over IPv6 from the Pi's own
    # networks (ICMPv6, router solicitations included, is open already). uap0: the hotspot
    # alongside Wi-Fi alone (NetworkManager's on wlan0 has no IPv6).

    networking.firewall.interfaces.pan0.allowedUDPPorts = [ 547 ];
    networking.firewall.interfaces.uap0.allowedUDPPorts = [ 53 547 ];
    networking.firewall.interfaces.uap0.allowedTCPPorts = [ 53 ];
    # For bt-access.nix's dnsmasq (its own, as sos-netd's). Not USB: laptops on the cable get an
    # address only, their internet and DNS their own, and a router advertisement can't tell them
    # from a phone.
    sos.router.raArgs = i: [ "--enable-ra" "--dhcp-range=::,constructor:${i},ra-stateless,64,12h" ];
  })
  ];
}
