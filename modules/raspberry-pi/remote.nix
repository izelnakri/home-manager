# Using the Pi from other devices, fast: the shortest path to it and a way to see which one
# you're on. See the README, "Streaming & web development from other devices".
#
#   sos-hotspot on|off|status|qr
#       The Pi's own Wi-Fi network "izels-pi4", password izelnakri (sos.hotspot.password; 5 GHz
#       when the country allows it, else 2.4): laptop/phone/Quest join it and reach the Pi as
#       izels-pi4 in one radio hop, no router, no internet needed. The password is public, so
#       devices on it get SSH + mosh, as on any network. Off: back to its Wi-Fi networks.
#       Nobody joins within 10 minutes: it switches itself off (so a typo can't strand the Pi).
#   sos-tether on|off|status
#       The Pi on a phone's internet over Bluetooth (the phone: "Bluetooth tethering" on, paired
#       once). sos-netd does it by itself while there's no Wi-Fi/Ethernet; USB tethering needs
#       nothing (the phone is Ethernet to the Pi).
#   sos-links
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
  cfg = config.sos.hotspot;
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

  sos-hotspot = pkgs.writeShellScriptBin "sos-hotspot" ''
    set -euo pipefail
    export PATH=${lib.makeBinPath [ pkgs.networkmanager pkgs.coreutils pkgs.gawk pkgs.gnugrep pkgs.iproute2 pkgs.qrencode pkgs.util-linux pkgs.systemd ]}:$PATH
    con=sos-hotspot ssid=${lib.escapeShellArg cfg.ssid} addr=${cfg.address} ip=${ip}
    pw=${lib.escapeShellArg cfg.password}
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
      # (Was 13 random characters made on first use; now sos.hotspot.password, never a lockout.)
      # pw=$(head -c 8 /dev/urandom | base32 | tr -d '=' | tr 'A-Z' 'a-z')
      nmcli connection add type wifi ifname "$ifc" con-name "$con" autoconnect no ssid "$ssid" \
        802-11-wireless.mode ap 802-11-wireless.band a 802-11-wireless.channel 36 \
        802-11-wireless.powersave 2 ipv4.method shared ipv4.addresses "$addr" ipv6.method disabled \
        wifi-sec.key-mgmt wpa-psk wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp \
        wifi-sec.psk "$pw" >/dev/null
    }
    # The connection, with the configured password (also when an older one is saved).
    ready() { exists || create; [ "$(psk)" = "$pw" ] || nmcli connection modify "$con" wifi-sec.psk "$pw"; }
    show() {
      if ! active; then
        echo "hotspot off; Wi-Fi: $(nmcli -t -g GENERAL.CONNECTION dev show "$ifc" 2>/dev/null || echo -)"
        return
      fi
      band=$(nmcli -g 802-11-wireless.band connection show "$con")
      width=$(nmcli -g 802-11-wireless.channel-width connection show "$con")
      echo "hotspot on: Wi-Fi \"$ssid\", password $(psk), $([ "$band" = a ] && echo 5 GHz || echo 2.4 GHz)$([ "$width" = 0 ] || echo ", $width MHz")"
      echo "the ${config.networking.hostName} there: $ip   (ssh / mosh ${config.networking.hostName})"
      echo "devices on it:"; clients | grep . || echo "  (none yet)"
    }
    up() {
      # 5 GHz first (faster, less crowded), 80 MHz (802.11ac, the chip's widest) when the chip and
      # the country allow it, else the driver's choice; no 5 GHz access point allowed here:
      # 2.4 GHz, 20 MHz (Bluetooth shares that band). WPA2 only: this is the rescue hotspot,
      # every device must join it.
      for width in 80mhz auto ""; do
        [ -n "$width" ] || break
        nmcli connection modify "$con" 802-11-wireless.band a 802-11-wireless.channel 36 802-11-wireless.channel-width "$width"
        nmcli --wait 20 connection up "$con" >/dev/null 2>&1 && break
      done
      if [ -z "$width" ]; then
        echo "5 GHz access point not allowed here: using 2.4 GHz"
        nmcli connection modify "$con" 802-11-wireless.band bg 802-11-wireless.channel 6 802-11-wireless.channel-width 20mhz
        nmcli connection up "$con" >/dev/null
      fi
      # Nobody joins within 10 minutes: back to the normal Wi-Fi (the user's own manager, so
      # no root needed; best effort when there's none, e.g. under sudo/su).
      systemd-run --user --quiet --collect --unit=sos-hotspot-guard --on-active=10min \
        "$0" guard 2>/dev/null || true
    }

    case "''${1:-status}" in
      on)
        ready
        # This SSH session itself runs over the Wi-Fi the hotspot replaces: it will drop. Finish
        # in the background (detached, so the drop doesn't stop it halfway).
        if [ -n "''${SSH_CONNECTION:-}" ] && ip route get "$(cut -d' ' -f1 <<<"$SSH_CONNECTION")" 2>/dev/null | grep -q " dev $ifc "; then
          echo "This SSH session runs over Wi-Fi: it ends now. Join Wi-Fi \"$ssid\" (password: $(psk))"
          echo "and reconnect with: mosh ${config.networking.hostName}   (or the Bluetooth serial console: sos-hotspot)"
          setsid -f "$0" _up >/dev/null 2>&1 </dev/null
          exit 0
        fi
        up; show
        command -v qrencode >/dev/null && { echo "scan to join:"; qrencode -t UTF8 "WIFI:T:WPA;S:$ssid;P:$(psk);;"; }
        ;;
      _up) up ;;
      off)
        systemctl --user stop sos-hotspot-guard.timer 2>/dev/null || true
        active && nmcli connection down "$con" >/dev/null
        echo "hotspot off: back to the saved Wi-Fi networks"
        ;;
      guard) # (the 10-minute check)
        if active && [ -z "$(clients)" ]; then nmcli connection down "$con"; echo "nobody joined: hotspot off"; fi
        ;;
      status) show ;;
      psk) ready; psk ;; # (sos-netd: the same password for the hotspot alongside Wi-Fi)
      qr) ready; qrencode -t UTF8 "WIFI:T:WPA;S:$ssid;P:$(psk);;" ;;
      # (The password is sos.hotspot.password now.)
      # password)
      #   new=''${2:?usage: sos-hotspot password NEW (8+ characters)}
      #   exists || create
      #   nmcli connection modify "$con" wifi-sec.psk "$new"
      #   if active; then nmcli connection up "$con" >/dev/null; fi
      #   echo "hotspot password changed"
      #   ;;
      *) echo "usage: sos-hotspot on|off|status|qr" >&2; exit 2 ;;
    esac
  '';

  sos-links = pkgs.writeShellScriptBin "sos-links" ''
    # Who uses the Pi over the network right now (the dashboard's remote rows, as text).
    out=$(SOS_DASHBOARD_HOTSPOT=${cfg.address} ${sos-dashboard} --print --once 2>/dev/null | sed -n 's/^link //p')
    if [ -z "$out" ]; then echo "no remote devices right now"; exit 0; fi
    echo "$out" | awk '{ printf "%-14s %-12s %-9s %s\n", $1, $3, $5, $7 }' |
      sed '1i DEVICE         ROUTE        RTT       APPS'
  '';
  sos-dashboard = "${pkgs.callPackage ../../pkgs/sos-rust { }}/bin/sos-dashboard";

  # Networks SSH accepts a password from (elsewhere: keys only). Yours by construction:
  # Tailscale (authenticated devices), this Pi's own hotspot (its password), Bluetooth (paired
  # phone), the USB-C cable (physical access), and the machine itself. Shared Wi-Fi (campus,
  # cafés) can't try passwords.
  net24 = a: "${lib.concatStringsSep "." (lib.take 3 (lib.splitString "." a))}.0/24";
  btAddress = config.sos.bluetooth.access.network.address or "10.44.0.1";
  usbAddress = config.sos.usb.access.address or "10.45.0.1";
  # trustedNets = [ "100.64.0.0/10" "fd7a:115c:a1e0::/48" (net24 ip) (net24 btAddress) "127.0.0.0/8" "::1" ];
  trustedNets = [ "100.64.0.0/10" "fd7a:115c:a1e0::/48" (net24 ip) (net24 btAddress) (net24 usbAddress) "127.0.0.0/8" "::1" ] ++ cfg.trustedExtra;

  # `sos-access`: every way into this Pi right now, with addresses and states (and the hotspot's
  # QR code with `sos-access qr`). The human-facing overview; sos-links shows who's connected.
  sos-access = pkgs.writeShellApplication {
    name = "sos-access";
    runtimeInputs = with pkgs; [ networkmanager iproute2 iw gawk gnused gnugrep coreutils bluez config.services.tailscale.package sos-links sos-hotspot ];
    text = ''
      on() { if "$@" >/dev/null 2>&1; then echo on; else echo off; fi; }
      v4() { ip -4 -o addr show "$1" 2>/dev/null | awk '{ sub("/.*", "", $4); print $4; exit }'; }
      host=$(hostname)
      ts=$(timeout 3 tailscale ip -4 2>/dev/null | head -1 || true)
      wifi=$(timeout 3 nmcli -t -f ACTIVE,SSID dev wifi list --rescan no 2>/dev/null | awk -F: '$1 == "yes" { print $2; exit }' || true)
      lan=$(ip -4 -o route get 1.1.1.1 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1) }' || true)
      # sos-netd's view: "share <ch> ...", "fallback - ...", "radio - ...", "off <why> ...".
      netd=$(cat /run/sos-netd/state 2>/dev/null || echo "off - sos-netd not running")
      hot=$(cut -d' ' -f3- <<<"$netd")
      case "$netd" in
        share*) hot="ON (channel $(cut -d' ' -f2 <<<"$netd")): $hot" ;;
        fallback*|radio*) hot="ON: $hot" ;;
        *) hot="off: $hot" ;;
      esac
      bt=$(timeout 3 bluetoothctl show 2>/dev/null | awk '/Powered:/ { p = $2 } /Discoverable:/ { d = $2 } END { print (p == "yes" ? "on" : "off") (d == "yes" ? ", visible (pairing: accept on the Pi, or bt-visible)" : "") }' || true)
      # The links themselves (what streaming gets): band, channel, rate.
      wif=$(nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" { print $1; exit }')
      wlink=$(iw dev "$wif" link 2>/dev/null | awk '/freq:/ { f = int($2) } /signal:/ { s = $2 } /tx bitrate:/ { r = int($3) }
        END { if (f) printf "%s GHz ch %d, %d Mbit/s, signal %s dBm", (f >= 5000 ? "5" : "2.4"), (f >= 5000 ? (f - 5000) / 5 : (f - 2407) / 5), r, s }' || true)
      case "$netd" in share*) ap=uap0 ;; fallback*|radio*) ap=$wif ;; *) ap="" ;; esac
      aplink=""
      if [ -n "$ap" ]; then
        aplink=$(iw dev "$ap" info 2>/dev/null | awk '/channel/ { printf "%s GHz ch %s", ($2 > 14 ? "5" : "2.4"), $2 }' || true)
        aplink+=$(iw dev "$ap" station dump 2>/dev/null | awk '/tx bitrate:/ { n++; r = r (r ? ", " : "") int($3) }
          END { printf (n ? "; devices at %s Mbit/s" : "; no device on it"), r }' || true)
      fi
      eth=$(nmcli -t -f DEVICE,TYPE,STATE dev | awk -F: '$2 == "ethernet" && $3 == "connected" { print $1; exit }')
      tsname=$(timeout 3 tailscale status --self --json 2>/dev/null | sed -n 's/.*"DNSName": "\(.*\)\.".*/\1/p' | head -1 || true)
      cat <<EOF
    $host: ways in, lowest latency first. In your apps, use the name (or the address after "=").
    (passwords: Tailscale/hotspot/Bluetooth; elsewhere SSH keys only)

    EOF
      if [ -n "$eth" ]; then cat <<EOF
      Ethernet    $(cat "/sys/class/net/$eth/speed" 2>/dev/null) Mbit/s   ssh $host.local (= $(v4 "$eth"); keys), or Tailscale's $host (direct)
    EOF
      fi
      cat <<EOF
      Hotspot     $hot
                  ''${aplink:+link: $aplink}
                  Wi-Fi "${cfg.ssid}" (${cfg.password}): ssh / mosh $host (= ${ip}), one radio hop   (QR: sos-access qr)
                  streaming, VNC, dev servers from it: Tailscale's $host (below), which goes direct over it
      Wi-Fi/LAN   ''${wifi:+"$wifi" }''${lan:-not connected}   ''${wlink:+link: $wlink}
                  same Wi-Fi: ssh $host.local (= ''${lan:-?}; keys), streaming: Tailscale's $host (direct)   join: sos-wifi
      Tailscale   ''${ts:-down}   $host = ''${tsname:-$host}   (any network, encrypted)
                  ssh / mosh / Moonlight $host   AVNC: ssh -L 5900:127.0.0.1:5900 $host   dev servers: http://$host:PORT
                  on the same Wi-Fi/hotspot it goes direct (LAN latency); sos-links: each device's route and round trip
      Bluetooth   $bt   ~2 Mbit/s, needs nothing else
                  phone: serial console "$host", or "Internet access" -> mosh izelnakri@$host (= ${btAddress})
      Screens     DisplayLink/HDMI: plug in any time   XR glasses: plug in, SUPER+G head-mouse

    Connected now:
    EOF
      timeout 15 sos-links | sed 's/^/  /' || true
      if [ "''${1:-}" = qr ]; then sos-hotspot qr; fi
    '';
  };

  # sos-tether (see the top).
  sos-tether = pkgs.writeShellApplication {
    name = "sos-tether";
    runtimeInputs = with pkgs; [ networkmanager gnused gnugrep coreutils ];
    text = ''
      # Paired devices NetworkManager can use as a network (phones: BLUETOOTH.CAPABILITIES NAP).
      phones() {
        nmcli -t -f TYPE,DEVICE dev | sed -n 's/^bt://p' | sed 's/\\:/:/g' | while read -r d; do
          if nmcli -g BLUETOOTH.CAPABILITIES dev show "$d" 2>/dev/null | grep -q NAP; then echo "$d"; fi
        done
      }
      connected() { nmcli -t -f TYPE,STATE,DEVICE dev | sed -n 's/^bt:connected://p' | sed 's/\\:/:/g'; }
      name() { nmcli -g GENERAL.CONNECTION dev show "$1" 2>/dev/null | sed 's/ Network$//'; }
      mode=''${1:-on}
      case "$mode" in
        on | auto)
          if d=$(connected | head -1) && [ -n "$d" ]; then echo "Already on $(name "$d")'s internet."; exit 0; fi
          for d in $(phones); do
            if timeout 30 nmcli device connect "$d" >/dev/null 2>&1; then
              echo "On $(name "$d")'s internet (Bluetooth). Wi-Fi stays preferred when it's back."
              exit 0
            fi
          done
          [ "$mode" = auto ] || echo "No paired phone shares its internet. On the phone: Settings > Connections > Mobile Hotspot and Tethering > Bluetooth tethering (Android); then sos-tether again." >&2
          exit 1
          ;;
        off) for d in $(connected); do nmcli device disconnect "$d" >/dev/null && echo "Left $d's internet."; done ;;
        status) d=$(connected | head -1); if [ -n "$d" ]; then echo "on: $(name "$d") ($d)"; else echo off; fi ;;
        *) echo "usage: sos-tether [on|off|status]   (the phone's internet over Bluetooth)" >&2; exit 2 ;;
      esac
    '';
  };

  # The Pi's own Wi-Fi network, wherever the chip allows: alongside a Wi-Fi uplink (sharing its
  # internet; not on DFS channels 52-144), on the whole radio with Ethernet, and after 30 s
  # without Wi-Fi (never unreachable). Policy and details: sos-netd.sh. Was pi4-net-fallback (3 min, no sharing).
  sos-netd = pkgs.writeShellScriptBin "sos-netd" ''
    export PATH=${lib.makeBinPath (with pkgs; [ networkmanager iw iproute2 hostapd dnsmasq gawk gnugrep coreutils sos-hotspot sos-tether ])}:$PATH
    export SSID=''${SSID:-${cfg.ssid}} ADDR=''${ADDR:-${cfg.address}} FALLBACK=''${FALLBACK:-${toString cfg.fallbackAfter}} ALLOW_24=''${ALLOW_24:-${if cfg.alongside24GHz then "1" else "0"}}
    ${builtins.readFile ./sos-netd.sh}
  '';
in
{
  options.sos.hotspot = {
    ssid = lib.mkOption {
      type = lib.types.str;
      # The machine's name (izels-pi4, izels-fp6-plus). Was: "izels-pi4".
      default = config.networking.hostName;
      defaultText = lib.literalExpression "config.networking.hostName";
      description = "Name of the machine's own Wi-Fi network (sos-hotspot).";
    };
    password = lib.mkOption {
      type = lib.types.strMatching ".{8,63}"; # what WPA2 allows
      # Public (as this repo is): your login password (sos.password), which SSH still asks for, is
      # the gate. WPA2 needs 8+ characters.
      default = "izelnakri";
      description = "Password of the Pi's own Wi-Fi network: always the same, so never a lockout.";
    };
    address = lib.mkOption {
      type = lib.types.str;
      default = "10.42.4.1/24";
      description = ''
        The Pi's address on its hotspot, and the hotspot's subnet. Not NetworkManager's default
        10.42.0.0/24, which other NetworkManager hotspots (a laptop's) use too.
      '';
    };
    trustedExtra = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "More of your own networks where SSH takes the password too (the Fairphone's USB cable: 172.16.42.0/24).";
    };
    fallbackAfter = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30; # was 60
      description = "Seconds without a Wi-Fi network before the Pi opens its own hotspot.";
    };
    alongside24GHz = lib.mkOption {
      type = lib.types.bool;
      # Was false (Bluetooth first); now the hotspot is there on every network, so any device
      # gets in.
      default = true;
      description = ''
        Also run the hotspot alongside a 2.4 GHz Wi-Fi uplink, as on 5 GHz. Idle it only sends
        beacons; with traffic it shares Bluetooth's band and chip, so headphones may stutter.
        Off: no hotspot on 2.4 GHz networks (unreachable there for devices without Tailscale).
      '';
    };
  };

  config = {
    # (Was: an assertion that the firewall is iptables'. The Fairphone's is nftables: its rules below.)

    environment.systemPackages = [ sos-hotspot sos-tether sos-links sos-access mosh-server (pkgs.callPackage ./sos-uplink.nix { }) ];

    systemd.services.sos-netd = {
      description = "The Pi's own hotspot whenever it costs nothing (alongside 5 GHz Wi-Fi, Ethernet, no network)";
      after = [ "NetworkManager.service" ];
      wants = [ "NetworkManager.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${sos-netd}/bin/sos-netd";
        ExecStopPost = "-${pkgs.iw}/bin/iw dev uap0 del"; # the hotspot interface goes with it
        RuntimeDirectory = "sos-netd";
        RuntimeDirectoryPreserve = "no";
        Restart = "always";
        RestartSec = 10;
      };
    };
    # The hotspot alongside Wi-Fi lives on its own interface, run by hostapd + dnsmasq (sos-netd):
    # NetworkManager must leave it alone (it would try to join Wi-Fi networks on it).
    networking.networkmanager.unmanaged = [ "interface-name:uap0" ];
    # NixOS restarts wpa_supplicant whenever a Wi-Fi interface appears or goes (wpa_supplicant.nix,
    # meant for setups without NetworkManager). For uap0 that drops the Wi-Fi uplink every time the
    # hotspot starts or stops, and sos-netd then takes the hotspot down again: a loop.
    # NetworkManager adds interfaces over D-Bus itself, so uap0 skips that restart: a later "="
    # replaces its RUN list (only other entry: IPv6 temporary addresses, unused on the hotspot).
    # DEVTYPE can't be relabelled to dodge the rule for every adapter (udevadm verify refuses), so
    # plugging a USB Wi-Fi adapter in or out still costs the uplink one quick reconnect.
    # (tests/sos-netd.nix checks the uplink stays up while the hotspot comes and goes.)
    services.udev.extraRules = lib.mkAfter ''
      ACTION=="add|remove", SUBSYSTEM=="net", KERNEL=="uap0", RUN="${pkgs.coreutils}/bin/true"
    '';
    # Its devices reach the internet through whatever the Pi uses (Wi-Fi/Ethernet): NAT.
    networking.nat = {
      enable = true;
      internalInterfaces = [ "uap0" ];
    };

    # SSH: keys everywhere; passwords only from your own links (trustedNets above).
    # NixOS gives sshd's PAM a password check only when PasswordAuthentication is on globally;
    # here it's on per address (the Match below), so without this every password was refused,
    # even from Tailscale (found by tests/sos-hotspot.nix). sshd still offers passwords only
    # where the Match allows them.
    security.pam.services.sshd.unixAuth = lib.mkForce true;
    services.openssh.settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      # Password guessing, slowed per address, roomy for a person (OpenSSH's PerSourcePenalties):
      # each connection that ends without logging in (3 tries: ssh asks 3 times) adds 5 s, which
      # wears off in real time; the address is refused only while more than 60 s are owed, at most
      # 10 min. A person retyping (seconds per try, any number of times) never owes that much; a
      # script firing connections in parallel is refused within seconds and held to about one
      # failed connection per 5 s: ~3 guesses per 5 s, ~50k a day, which a real password (not
      # "testing") makes pointless. (tests/sos-hotspot.nix: 21 wrong then the right one gets in;
      # a parallel burst is refused.)
      # Tailscale devices (yours, Tailscale-authenticated) and the Pi itself are never slowed.
      MaxAuthTries = 3;
      PerSourcePenalties = "authfail:5s noauth:1s grace-exceeded:10s crash:90s min:60s max:10m";
      PerSourcePenaltyExemptList = "100.64.0.0/10,fd7a:115c:a1e0::/48,127.0.0.0/8,::1";
    };
    services.openssh.extraConfig = ''
      Match Address ${lib.concatStringsSep "," trustedNets}
        PasswordAuthentication yes
        KbdInteractiveAuthentication yes
    '';

    # mosh: UDP 60000-61000 (as NixOS's programs.mosh opens them), after an SSH login.
    networking.firewall.allowedUDPPortRanges = [ { from = 60000; to = 61000; } ];

    # Tailnet devices are yours (Tailscale authenticated them): everything on the Pi is open to
    # them, so dev servers (http://izels-pi4:5173) work without listing ports. Other networks
    # still only see SSH (+ mosh).
    networking.firewall.trustedInterfaces = [ "tailscale0" ];

    # The Pi's own hotspot: its password is public (sos.hotspot.password), so devices on it get
    # what other networks get, SSH + mosh, plus DHCP and DNS (the izels-pi4 names). Dev servers:
    # over Tailscale, or `ssh -L 5173:localhost:5173 izels-pi4`. (It used to accept every port.)
    # uap0: the hotspot alongside Wi-Fi (sos-netd), same subnet.
    # `mosh izels-pi4` on the hotspot too (sos-netd's, alongside Wi-Fi, passes --address itself).
    environment.etc."NetworkManager/dnsmasq-shared.d/sos-name.conf".text =
      "address=/${config.networking.hostName}/${ip}\n";
    networking.firewall.extraInputRules = lib.mkIf config.networking.nftables.enable ''
      iifname { "wl*", "uap0" } udp dport 67 accept
      iifname { "wl*", "uap0" } ip saddr ${cfg.address} ip daddr ${ip} meta l4proto { tcp, udp } th dport 53 accept
    '';
    networking.firewall.extraCommands = lib.mkIf (!config.networking.nftables.enable) ''
      for i in wl+ uap0; do
        iptables -I nixos-fw -i "$i" -p udp --dport 67 -j nixos-fw-accept
        iptables -I nixos-fw -i "$i" -s ${cfg.address} -d ${ip} -p udp --dport 53 -j nixos-fw-accept
        iptables -I nixos-fw -i "$i" -s ${cfg.address} -d ${ip} -p tcp --dport 53 -j nixos-fw-accept
      done
      # iptables -I nixos-fw -i wl+ -s ${cfg.address} -d ${ip} -j nixos-fw-accept
      # iptables -I nixos-fw -i uap0 -s ${cfg.address} -d ${ip} -j nixos-fw-accept
    '';
  };
}
