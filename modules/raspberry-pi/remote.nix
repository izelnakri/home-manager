# Using the Pi from other devices, fast: the shortest path to it and a way to see which one
# you're on. See the README, "Streaming & web development from other devices".
#
#   pi4-hotspot on|off|status|qr|password NEW
#       The Pi's own Wi-Fi network "izels-pi4" (5 GHz when the country allows it, else 2.4):
#       laptop/phone/Quest join it and reach the Pi at 10.42.4.1 in one radio hop, no router,
#       no internet needed. Everything on the Pi is open to devices on it (its password is the
#       gate): SSH, mosh, Moonlight, dev servers. Off: the Pi goes back to its Wi-Fi networks.
#       Nobody joins within 10 minutes: it switches itself off (so a typo can't strand the Pi).
#   pi4-links
#       Who uses the Pi over the network right now, by which route and how far away:
#       "omnibook  route hotspot  rtt 3.8ms  apps moonlight,ssh". The dashboard shows the same.
#   mosh izelnakri@izels-pi4
#       A terminal that survives Wi-Fi drops, network switches and sleep, and echoes typing
#       instantly on slow links (needs mosh on the client: Termux `pkg install mosh`, or
#       `nix shell nixpkgs#mosh`).
#   http://izels-pi4:5173
#       Any dev server on the Pi, from every tailnet device (bind it to 0.0.0.0).
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.pi4.hotspot;
  ip = lib.head (lib.splitString "/" cfg.address);
  cross = pkgs.stdenv.buildPlatform != pkgs.stdenv.hostPlatform;
  # Prebuilt native aarch64 build from cache.nixos.org (as home/pi4.nix does for nvim).
  cached = if cross then inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system} else pkgs;
  # Only the server: the client half is a Perl script that would pull Perl and OpenSSH
  # (188 MiB) into the image; mosh-server alone is its C++ binary + protobuf (~43 MiB).
  mosh-server = pkgs.runCommand "mosh-server-${cached.mosh.version}" { } ''
    install -Dm755 ${cached.mosh}/bin/mosh-server $out/bin/mosh-server
  '';
  nmcli = "${pkgs.networkmanager}/bin/nmcli";

  pi4-hotspot = pkgs.writeShellScriptBin "pi4-hotspot" ''
    set -euo pipefail
    export PATH=${lib.makeBinPath [ pkgs.networkmanager pkgs.coreutils pkgs.gawk pkgs.gnugrep pkgs.iproute2 pkgs.qrencode pkgs.util-linux pkgs.systemd ]}:$PATH
    con=pi4-hotspot ssid=${lib.escapeShellArg cfg.ssid} addr=${cfg.address} ip=${ip}
    ifc=$(nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" { print $1; exit }')
    [ -n "$ifc" ] || { echo "no Wi-Fi device" >&2; exit 1; }

    exists() { nmcli -t -f NAME connection show | grep -qx "$con"; }
    active() { nmcli -t -f NAME connection show --active | grep -qx "$con"; }
    psk() { nmcli -s -g 802-11-wireless-security.psk connection show "$con"; }
    # Devices on the hotspot: complete ARP entries in its subnet, named by their DHCP lease.
    clients() {
      awk -v ifc="$ifc" -v me="$ip" 'NR > 1 && $3 == "0x2" && $6 == ifc && $1 != me { print $1 }' /proc/net/arp |
        while read -r c; do
          name=$(cat /var/lib/NetworkManager/*.leases 2>/dev/null | awk -v c="$c" '$3 == c && $4 != "*" { print $4; exit }')
          echo "  $c ''${name:-}"
        done
    }
    create() {
      # 13 characters from a-z2-7 (65 bits): easy to type on a phone, impossible to guess.
      pw=$(head -c 8 /dev/urandom | base32 | tr -d '=' | tr 'A-Z' 'a-z')
      nmcli connection add type wifi ifname "$ifc" con-name "$con" autoconnect no ssid "$ssid" \
        802-11-wireless.mode ap 802-11-wireless.band a 802-11-wireless.channel 36 \
        802-11-wireless.powersave 2 ipv4.method shared ipv4.addresses "$addr" ipv6.method disabled \
        wifi-sec.key-mgmt wpa-psk wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp \
        wifi-sec.psk "$pw" >/dev/null
    }
    show() {
      if ! active; then
        echo "hotspot off; Wi-Fi: $(nmcli -t -g GENERAL.CONNECTION dev show "$ifc" 2>/dev/null || echo -)"
        return
      fi
      band=$(nmcli -g 802-11-wireless.band connection show "$con")
      echo "hotspot on: Wi-Fi \"$ssid\", password $(psk), $([ "$band" = a ] && echo 5 GHz || echo 2.4 GHz)"
      echo "the Pi there: $ip   (ssh / mosh izelnakri@$ip, Moonlight host $ip, http://$ip:PORT)"
      echo "devices on it:"; clients | grep . || echo "  (none yet)"
    }
    up() {
      # 5 GHz first (faster, less crowded); not allowed for an access point here: 2.4 GHz.
      nmcli connection modify "$con" 802-11-wireless.band a 802-11-wireless.channel 36
      if ! nmcli connection up "$con" >/dev/null 2>&1; then
        echo "5 GHz access point not allowed here: using 2.4 GHz"
        nmcli connection modify "$con" 802-11-wireless.band bg 802-11-wireless.channel 6
        nmcli connection up "$con" >/dev/null
      fi
      # Nobody joins within 10 minutes: back to the normal Wi-Fi (the user's own manager, so
      # no root needed; best effort when there's none, e.g. under sudo/su).
      systemd-run --user --quiet --collect --unit=pi4-hotspot-guard --on-active=10min \
        "$0" guard 2>/dev/null || true
    }

    case "''${1:-status}" in
      on)
        exists || create
        # This SSH session itself runs over the Wi-Fi the hotspot replaces: it will drop. Finish
        # in the background (detached, so the drop doesn't stop it halfway).
        if [ -n "''${SSH_CONNECTION:-}" ] && ip route get "$(cut -d' ' -f1 <<<"$SSH_CONNECTION")" 2>/dev/null | grep -q " dev $ifc "; then
          echo "This SSH session runs over Wi-Fi: it ends now. Join Wi-Fi \"$ssid\" (password: $(psk))"
          echo "and reconnect with: ssh izelnakri@$ip   (or the Bluetooth serial console: pi4-hotspot)"
          setsid -f "$0" _up >/dev/null 2>&1 </dev/null
          exit 0
        fi
        up; show
        command -v qrencode >/dev/null && { echo "scan to join:"; qrencode -t UTF8 "WIFI:T:WPA;S:$ssid;P:$(psk);;"; }
        ;;
      _up) up ;;
      off)
        systemctl --user stop pi4-hotspot-guard.timer 2>/dev/null || true
        active && nmcli connection down "$con" >/dev/null
        echo "hotspot off: back to the saved Wi-Fi networks"
        ;;
      guard) # (the 10-minute check)
        if active && [ -z "$(clients)" ]; then nmcli connection down "$con"; echo "nobody joined: hotspot off"; fi
        ;;
      status) show ;;
      qr) exists || create; qrencode -t UTF8 "WIFI:T:WPA;S:$ssid;P:$(psk);;" ;;
      password)
        new=''${2:?usage: pi4-hotspot password NEW (8+ characters)}
        exists || create
        nmcli connection modify "$con" wifi-sec.psk "$new"
        if active; then nmcli connection up "$con" >/dev/null; fi
        echo "hotspot password changed"
        ;;
      *) echo "usage: pi4-hotspot on|off|status|qr|password NEW" >&2; exit 2 ;;
    esac
  '';

  pi4-links = pkgs.writeShellScriptBin "pi4-links" ''
    # Who uses the Pi over the network right now (the dashboard's remote rows, as text).
    out=$(PI4_DASHBOARD_HOTSPOT=${cfg.address} ${pi4-dashboard} --print --once 2>/dev/null | sed -n 's/^link //p')
    if [ -z "$out" ]; then echo "no remote devices right now"; exit 0; fi
    echo "$out" | awk '{ printf "%-14s %-12s %-9s %s\n", $1, $3, $5, $7 }' |
      sed '1i DEVICE         ROUTE        RTT       APPS'
  '';
  pi4-dashboard = "${pkgs.callPackage ../../pkgs/pi4-rust { }}/bin/pi4-dashboard";
in
{
  options.pi4.hotspot = {
    ssid = lib.mkOption {
      type = lib.types.str;
      default = "izels-pi4";
      description = "Name of the Pi's own Wi-Fi network (pi4-hotspot).";
    };
    address = lib.mkOption {
      type = lib.types.str;
      default = "10.42.4.1/24";
      description = ''
        The Pi's address on its hotspot, and the hotspot's subnet. Not NetworkManager's default
        10.42.0.0/24, which other NetworkManager hotspots (a laptop's) use too.
      '';
    };
  };

  config = {
    assertions = [ {
      assertion = !config.networking.nftables.enable;
      message = "remote.nix's hotspot firewall rule is written for the iptables firewall";
    } ];

    environment.systemPackages = [ pi4-hotspot pi4-links mosh-server ];

    # mosh: UDP 60000-61000 (as NixOS's programs.mosh opens them), after an SSH login.
    networking.firewall.allowedUDPPortRanges = [ { from = 60000; to = 61000; } ];

    # Tailnet devices are yours (Tailscale authenticated them): everything on the Pi is open to
    # them, so dev servers (http://izels-pi4:5173) work without listing ports. Other networks
    # still only see SSH (+ mosh).
    networking.firewall.trustedInterfaces = [ "tailscale0" ];

    # The same on the Pi's own hotspot: devices that joined it (with its password) reach every
    # port on the hotspot address. -d: only while the Pi is that address, i.e. the hotspot is on
    # (another network using the same subnet can't use this rule). DHCP for joining devices.
    networking.firewall.extraCommands = ''
      iptables -I nixos-fw -i wl+ -s ${cfg.address} -d ${ip} -j nixos-fw-accept
      iptables -I nixos-fw -i wl+ -p udp --dport 67 -j nixos-fw-accept
    '';
  };
}
