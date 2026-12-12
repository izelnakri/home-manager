# SSH from an Android phone over a plain USB cable, nothing else: no tethering, no adapter, no
# network. The phone goes into one of the Pi's USB-A ports (a USB-C-to-A cable: the Pi's USB-C
# port is its power input), USB debugging on. The Pi asks the phone (adb) to pass port 2222 of
# the phone's own localhost to the Pi's SSH, so in Termux:
#
#   ssh -p 2222 unlock@localhost       (the unlock system: the disk password prompt)
#   ssh -p 2222 izelnakri@localhost    (the main system; its port 22 behind it)
#
# The first time, the phone asks "Allow USB debugging?" for the Pi's key: tap Allow (and "Always
# allow from this computer"). The unlock system's key lives in RAM, a new one each start (a key
# on the drive's unencrypted part could be copied and used on the phone), so there it asks each
# time; the main system's key is on the encrypted disk and asked for once.
#
# adb only lets the Pi drive the phone, never the phone the Pi, and the Pi does nothing on the
# phone but this one forward. The forward listens on the phone's localhost only.
#
#   sos.usb.phoneSsh.enable = true;   (on on the Pi)
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.usb.phoneSsh;
  port = builtins.head config.services.openssh.ports;
  # gnirehtet with the Pi's own adb (round 13). nixpkgs' wraps it with the Android SDK's
  # platform-tools adb, an x86_64 binary: on the Pi every `gnirehtet install` failed ("Exec format
  # error"), silently (its output went to /dev/null), so a phone never got the Pi's internet. And
  # one adb (android-tools) for everything: two versions kill each other's server.
  gnirehtet = pkgs.runCommand "gnirehtet-${pkgs.gnirehtet.version}" { meta.mainProgram = "gnirehtet"; } ''
    mkdir -p $out/bin
    sed "s|^export ADB=.*|export ADB='${pkgs.android-tools}/bin/adb'|" ${pkgs.gnirehtet}/bin/gnirehtet > $out/bin/gnirehtet
    chmod +x $out/bin/gnirehtet
    grep -q "ADB='${pkgs.android-tools}/bin/adb'" $out/bin/gnirehtet # (the wrapper's form changed: fail here)
  '';
  sos-phone-ssh = pkgs.writeShellApplication {
    name = "sos-phone-ssh";
    runtimeInputs = with pkgs; [ coreutils gawk gnugrep android-tools ] ++ lib.optional cfg.internet gnirehtet;
    text = ''
      # Every phone adb sees (and has allowed this Pi): its localhost:PHONE_PORT → our SSH.
      adb=''${ADB:-adb} gn=''${GNIREHTET:-gnirehtet} phone_port=''${PHONE_PORT:-${toString cfg.phonePort}} ssh_port=''${SSH_PORT:-${toString port}}
      declare -A said=() online=()
      tell() { [ "''${said[$1]:-}" = "$2" ] || { echo "$2"; said[$1]=$2; }; }
      # What the Pi's USB itself sees, below adb: each device once, and whether it offers USB
      # debugging (an interface of class ff/42/01). Nothing at all when a phone is plugged in:
      # its cable or adapter carries no data (round 5: a C-to-A adapter; the phones only charged).
      sys=''${SYS_USB:-/sys/bus/usb/devices}
      declare -A seen=()
      phone_seen=0 started=$SECONDS
      usb_scan() {
        local d port id name i ifc
        for d in "$sys"/*; do
          [ -f "$d/idVendor" ] || continue
          [ "$(cat "$d/bDeviceClass" 2>/dev/null)" != 09 ] || continue # hubs
          port=$(basename "$d"); id=$(cat "$d/idVendor"):$(cat "$d/idProduct")
          [ -z "''${seen[$port@$id]:-}" ] || continue
          seen[$port@$id]=1
          name=$(cat "$d/manufacturer" "$d/product" 2>/dev/null | tr '\n' ' ' || true)
          ifc=""
          for i in "$d/$port":*; do
            ifc="$ifc $(cat "$i/bInterfaceClass" "$i/bInterfaceSubClass" "$i/bInterfaceProtocol" 2>/dev/null | tr -d '\n' || true)"
          done
          case $ifc in
            *ff4201*) phone_seen=1; echo "USB $port: $name($id), USB debugging on" ;;
            *) echo "USB $port: $name($id)" ;; # a phone here: USB debugging off, or the phone locked
          esac
        done
      }
      "$adb" start-server >/dev/null 2>&1 || true
      while :; do
        usb_scan
        if [ "$phone_seen" = 0 ] && [ $((SECONDS - started)) -ge "''${QUIET_AFTER:-60}" ]; then
          # (Was only: "...nothing above: its cable or adapter carries no data (power only)".
          #  Android in "charging only" with USB debugging off doesn't show itself on USB at all,
          #  so the cable was blamed for a phone setting, round 8.)
          tell usb "no phone with USB debugging on USB yet. One plugged in and nothing above: the Pi's USB doesn't see it. On the phone: USB debugging on (Developer options), or USB tethering or File transfer in its USB notification: in \"charging only\" Android doesn't show itself on USB at all. Still nothing: its cable or adapter carries no data (power only)."
        fi
        while read -r serial state; do
          case $state in
            device)
              if ! "$adb" -s "$serial" reverse --list 2>/dev/null | grep -q "tcp:$phone_port tcp:$ssh_port"; then
                if "$adb" -s "$serial" reverse "tcp:$phone_port" "tcp:$ssh_port" >/dev/null 2>&1; then
                  tell "$serial" "phone $serial: in Termux, ssh -p $phone_port <user>@localhost"
                else
                  tell "$serial" "phone $serial: the forward failed, trying again"
                fi
              fi
              # The phone online through the Pi, over the same cable: gnirehtet's app (installed
              # once), a VPN on the phone that the phone asks you to allow the first time.
              if [ "''${INTERNET:-${if cfg.internet then "1" else "0"}}" = 1 ] && [ -z "''${online[$serial]:-}" ]; then
                if ! "$adb" -s "$serial" shell pm list packages com.genymobile.gnirehtet 2>/dev/null | grep gnirehtet >/dev/null; then
                  tell "$serial" "phone $serial: installing gnirehtet (internet through the Pi)"
                  # (Was: >/dev/null 2>&1, which hid round 13's failing adb: the journal shows why now.)
                  "$gn" install "$serial" 2>&1 | tail -n 3 || true
                fi
                # (-d: the Pi's relay DNS, below, not gnirehtet's 8.8.8.8, which has never heard of
                # izels-pi4. Was: "$gn" start "$serial")
                if "$gn" start "$serial" -d "''${RELAY_DNS:-${cfg.relayDns}}" >/dev/null 2>&1; then
                  online[$serial]=1
                  tell "$serial" "phone $serial: online through the Pi (allow the VPN on the phone the first time); ssh -p $phone_port <user>@localhost"
                fi
              fi ;;
            # (authorizing: what adb says while the phone shows the prompt, before "unauthorized")
            unauthorized|authorizing) tell "$serial" "phone $serial: tap Allow on its \"Allow USB debugging?\"" ;;
            *) tell "$serial" "phone $serial: $state (USB debugging on? the phone unlocked?)" ;;
          esac
        done < <("$adb" devices 2>/dev/null | awk 'NR > 1 && NF >= 2 { print $1, $2 }')
        # Unplugged: its internet starts again when it's back.
        here=" $("$adb" devices 2>/dev/null | awk 'NR > 1 && NF >= 2 { printf "%s ", $1 }')"
        for s in "''${!online[@]}"; do [[ $here == *" $s "* ]] || unset "online[$s]"; done
        sleep 2
      done
    '';
  };
in
{
  options.sos.usb.phoneSsh = {
    enable = lib.mkEnableOption "SSH from an Android phone over a USB cable (adb reverse)";
    relayDns = lib.mkOption {
      type = lib.types.str;
      default = "10.47.0.1";
      description = "The phone's DNS through gnirehtet: a dnsmasq on this address (a dummy interface) that answers the Pi's name with it and asks the internet for the rest.";
    };
    phonePort = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "The port on the phone's localhost (above 1023: an app can't use lower ones).";
    };
    persistKey = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Keep the Pi's adb key (phones allow it once); false: in RAM, new each start.";
    };
    internet = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "The phone online through the Pi over the same cable (gnirehtet: its app and a VPN the phone asks to allow once).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ sos-phone-ssh pkgs.android-tools ];
    # USB hubs never suspend (round 11). An idle external hub went to sleep with its wake-up off
    # (power/wakeup "disabled"), and a phone plugged into it after that was never seen: no USB
    # event at all, as if no cable were there. Hubs draw next to nothing awake.
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{bDeviceClass}=="09", TEST=="power/control", ATTR{power/control}="on"
    '';
    # The adb server (root's, the one holding the phone) listens on localhost:5037, and whoever
    # reaches it can drive a phone that allowed this Pi (a shell on it, its files). Only root and
    # the adbusers group (you: scrcpy, android.nix) may; any other account or service is refused.
    networking.firewall.extraCommands = lib.concatMapStrings (ipt: ''
      ${ipt} -N sos-adb 2>/dev/null || ${ipt} -F sos-adb
      ${ipt} -A sos-adb -m owner --uid-owner 0 -j RETURN
      ${lib.optionalString (config.users.groups ? adbusers) "${ipt} -A sos-adb -m owner --gid-owner adbusers --suppl-groups -j RETURN"}
      ${ipt} -A sos-adb -p tcp -j REJECT --reject-with tcp-reset
      ${ipt} -C OUTPUT -o lo -p tcp --dport 5037 -j sos-adb 2>/dev/null || ${ipt} -I OUTPUT -o lo -p tcp --dport 5037 -j sos-adb
    '') [ "iptables" "ip6tables" ];
    networking.firewall.extraStopCommands = lib.concatMapStrings (ipt: ''
      ${ipt} -D OUTPUT -o lo -p tcp --dport 5037 -j sos-adb 2>/dev/null || true
    '') [ "iptables" "ip6tables" ];
    systemd.services.sos-phone-ssh = {
      description = "SSH from a phone over a USB cable (adb reverse)";
      wantedBy = [ "multi-user.target" ];
      after = [ "sshd.service" ];
      # adb keeps its key in $HOME/.android; its server stays up: the forward lives as long as it.
      environment.HOME = if cfg.persistKey then "/var/lib/sos-phone-ssh" else "/run/sos-phone-ssh";
      serviceConfig = {
        ExecStart = lib.getExe sos-phone-ssh;
        Restart = "always";
        RestartSec = 5;
        ${if cfg.persistKey then "StateDirectory" else "RuntimeDirectory"} = "sos-phone-ssh";
        StateDirectoryMode = "0700";
        RuntimeDirectoryMode = "0700";
      };
    };
    # The Pi's end of the phone's internet: gnirehtet's relay on localhost:31416, which the
    # phone's app reaches through adb (adb reverse). Outbound only, no account of its own.
    systemd.services.sos-phone-internet = lib.mkIf cfg.internet {
      description = "Internet for a phone on a USB cable (gnirehtet relay)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${lib.getExe gnirehtet} relay";
        DynamicUser = true;
        Restart = "always";
        RestartSec = 5;
      };
    };

    # The phone's DNS through the relay (round 14). gnirehtet hands its VPN 8.8.8.8, which knows
    # nothing of izels-pi4: `ssh -p 2222 unlock@izels-pi4` over the cable failed while
    # unlock@localhost worked. The relay makes the phone's connections from the Pi itself, so any
    # address of the Pi's works; one of its own, on a dummy interface that's always up (the
    # hotspot's and the cable's come and go): izels-pi4 (and anything under it, the sites) is
    # 10.47.0.1 there, Tailscale names go to MagicDNS, the rest to the internet.
    systemd.services.sos-relay-dns = lib.mkIf cfg.internet {
      description = "DNS for a phone online through the USB relay (izels-pi4 included)";
      wantedBy = [ "multi-user.target" ];
      before = [ "sos-phone-ssh.service" ];
      path = [ pkgs.iproute2 ];
      preStart = ''
        ip link add sosrelay0 type dummy 2>/dev/null || true
        ip addr replace ${cfg.relayDns}/32 dev sosrelay0
        ip link set sosrelay0 up
      '';
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          "${pkgs.dnsmasq}/bin/dnsmasq" "--keep-in-foreground" "--conf-file=/dev/null"
          "--listen-address=${cfg.relayDns}" "--bind-dynamic" # (no --except-interface=lo: the relay asks from this Pi itself, so the queries come in on lo)
          "--no-hosts" "--no-resolv" "--server=/ts.net/100.100.100.100" "--server=9.9.9.9" "--server=1.1.1.1"
          "--address=/${config.networking.hostName}/${cfg.relayDns}"
        ];
        Restart = "always";
        RestartSec = 3;
      };
    };
    networking.networkmanager.unmanaged = lib.mkIf cfg.internet [ "interface-name:sosrelay0" ];
    # (dhcpcd, where it runs (the tests' VMs): it put a link-local address on it and the DNS went
    # silent. --bind-dynamic above: the address coming back is picked up, too.)
    networking.dhcpcd.denyInterfaces = lib.mkIf cfg.internet [ "sosrelay0" ];

    # A phone's own USB tethering (its "USB tethering" switch: the phone is the router, RNDIS on
    # Android, ipheth on an iPhone), round 12. Two things went wrong with it:
    #  - it took the Pi's internet: its link came up at metric 100, ahead of the Wi-Fi (600),
    #    with no internet behind it (the phone's own was off): the Pi, its tailnet and everyone
    #    on its hotspot went dark. Now it ranks after Wi-Fi (a phone with internet is a fallback,
    #    not your mobile data while home Wi-Fi works), and a link without internet sinks further
    #    by itself (router.nix: NetworkManager's connectivity check).
    #  - SSH with a password from the phone was refused: passwords only come from your own
    #    links, and Android numbers its tethering network anew each time (10.248.47.0/24 that
    #    day), so no fixed list has it. While the link is up its network counts as yours (a cable
    #    in your hand, like the USB-C and Bluetooth ones): `ssh izelnakri@<the Pi's address
    #    there>` (sos-uplink shows it), mosh too.
    networking.networkmanager.settings."connection-phone-tethering" = {
      match-device = "driver:rndis_host,driver:ipheth";
      "ipv4.route-metric" = 700;
      "ipv6.route-metric" = 700;
      "connection.autoconnect-retries" = 0; # (forever: below)
    };
    # A Linux phone's USB network (the Fairphone on NixOS: NCM, its DHCP gives 172.16.42.2) and
    # phones' tethering: retried forever. Round 13: NetworkManager's default (4 tries, then the
    # connection is blocked) gave up while the phone restarted, and the cable stayed dead after.
    networking.networkmanager.settings."connection-phone-usb" = {
      match-device = "driver:cdc_ncm";
      "connection.autoconnect-retries" = 0;
    };
    networking.networkmanager.dispatcherScripts = [ {
      type = "basic";
      source = pkgs.writeShellScript "sos-phone-tether-ssh" ''
        PATH=${lib.makeBinPath (with pkgs; [ coreutils iproute2 gawk systemd ])}
        dev=$1 action=$2 dir=/run/sos-phone-tether
        # (SOS_TETHER_DRIVER: tests/pi4-host.nix, whose "phone" is a veth)
        drv=''${SOS_TETHER_DRIVER:-$(basename "$(readlink -f "/sys/class/net/$dev/device/driver" 2>/dev/null)" 2>/dev/null || true)}
        case $action in
          up | dhcp4-change)
            case $drv in rndis_host | ipheth) ;; *) exit 0 ;; esac
            # The network itself (10.248.47.0/24), not the Pi's address on it.
            net=$(ip -4 route show dev "$dev" scope link proto kernel | awk '{ print $1; exit }')
            [ -n "$net" ] || exit 0
            mkdir -p "$dir"
            printf 'Match Address %s\n  PasswordAuthentication yes\n  KbdInteractiveAuthentication yes\n' "$net" > "$dir/$dev.conf.new"
            mv "$dir/$dev.conf.new" "$dir/$dev.conf" ;;
          down) [ -e "$dir/$dev.conf" ] || exit 0; rm -f "$dir/$dev.conf" ;;
          *) exit 0 ;;
        esac
        systemctl reload sshd.service 2>/dev/null || true
      '';
    } ];
    # After every other Match (a Match ends only at the next one): "Match all" first, so the
    # Include isn't itself conditional on the block before it.
    systemd.tmpfiles.rules = [ "d /run/sos-phone-tether 0755 root root -" ];
    services.openssh.extraConfig = lib.mkAfter ''
      Match all
        Include /run/sos-phone-tether/*.conf
    '';
  };
}
