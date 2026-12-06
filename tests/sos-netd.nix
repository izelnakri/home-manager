# sos-netd's policy, end to end on three virtual radios (mac80211_hwsim; like the Pi's chip it
# allows one client + one access point on ONE channel):
#   radio 0  the Pi: wlan0 managed by NetworkManager, sos-netd adds uap0 next to it
#   radio 1  a home router (own netns): WPA2 "home", DHCP, and an "internet" address behind it
#   radio 2  a phone (own netns)
# Checks: 5 GHz uplink -> hotspot alongside it on the same channel, the phone joins, gets DHCP
# and reaches the internet through the Pi (NAT: the router has no route back to the hotspot);
# router moves to 2.4 GHz -> the hotspot follows it to that channel; router gone -> fallback
# hotspot after the default 30 s.
#
#   nix build .#checks.<system>.sos-netd -L     (aarch64: runs on the Pi itself, KVM)
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "sos-netd";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/remote.nix ../modules/raspberry-pi/router.nix ];
    _module.args.inputs = inputs;
    networking.hostName = "izels-pi4";
    networking.networkmanager.enable = true;
    networking.networkmanager.settings."device-wifi-managed" = { match-device = "type:wifi"; managed = 1; };
    networking.networkmanager.unmanaged = [ "interface-name:wlan1" "interface-name:wlan2" ];
    networking.wireless.enable = lib.mkOverride 5 true; # NetworkManager's wpa_supplicant (as on the Pi)
    # A country that allows a 5 GHz access point on channel 36 (the Pi takes its time zone's; Turkey's rules here).
    hardware.wirelessRegulatoryDatabase = true;
    boot.extraModprobeConfig = "options cfg80211 ieee80211_regdom=TR";
    # sos.hotspot.fallbackAfter = 20; # (the default, 30 s, is tested now)
    services.openssh.enable = true;
    environment.systemPackages = with pkgs; [ iw wpa_supplicant hostapd dnsmasq busybox netcat-openbsd ];
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    router, phone = "ip netns exec router", "ip netns exec phone"
    machine.wait_for_unit("NetworkManager.service")
    machine.succeed("modprobe mac80211_hwsim radios=3")
    machine.wait_until_succeeds("nmcli -t -f DEVICE dev | grep -qx wlan0", timeout=60) # (sos-netd may already run its fallback hotspot on it)
    for ns, dev in (("router", "wlan1"), ("phone", "wlan2")):
        phy = machine.succeed(f"cat /sys/class/net/{dev}/phy80211/name").strip()
        machine.succeed(f"ip netns add {ns} && iw phy {phy} set netns name {ns} && ip netns exec {ns} ip link set lo up")

    def router_up(hw_mode, channel):
        machine.succeed(f"{router} pkill hostapd || true; {router} pkill dnsmasq || true; sleep 1")
        machine.succeed(
            "printf 'interface=wlan1\\ndriver=nl80211\\nssid=home\\n"
            f"hw_mode={hw_mode}\\nchannel={channel}\\nieee80211n=1\\nwpa=2\\nwpa_key_mgmt=WPA-PSK\\n"
            "rsn_pairwise=CCMP\\nwpa_passphrase=homepassword\\n"
            # 5 GHz as most routers (and yours) run it: 802.11ac, 80 MHz (channels 36-48).
            + ("ht_capab=[HT40+]\\nieee80211ac=1\\nvht_oper_chwidth=1\\nvht_oper_centr_freq_seg0_idx=42\\n" if hw_mode == "a" else "")
            + "' > /tmp/router.conf")
        machine.succeed(f"{router} hostapd -B /tmp/router.conf")
        machine.succeed(f"{router} ip addr replace 192.168.50.1/24 dev wlan1")
        machine.succeed(f"{router} ip link add internet type dummy 2>/dev/null || true; {router} ip addr replace 203.0.113.1/32 dev internet; {router} ip link set internet up")
        # IPv6 as home routers give it (router advertisements, SLAAC), and an IPv6 "internet".
        machine.succeed(f"{router} sysctl -qw net.ipv6.conf.all.forwarding=1; {router} ip -6 addr replace 2001:db8:50::1/64 dev wlan1; "
                        f"{router} ip -6 addr replace 2001:db8:ffff::1/128 dev internet")
        machine.succeed(f"{router} dnsmasq --conf-file=/dev/null --interface=wlan1 --bind-interfaces --port=0 "
                        "--dhcp-range=192.168.50.10,192.168.50.50,12h --dhcp-option=option:router,192.168.50.1 "
                        "--enable-ra --dhcp-range=2001:db8:50::,ra-only "
                        "--dhcp-leasefile=/tmp/router.leases --pid-file=/tmp/router-dnsmasq.pid")

    def state():
        return machine.succeed("cat /run/sos-netd/state").strip()

    with subtest("the Pi joins a 5 GHz home network (channel 36)"):
        router_up("a", 36)
        machine.wait_until_succeeds("nmcli dev wifi rescan; nmcli dev wifi connect home password homepassword ifname wlan0", timeout=90)
        machine.wait_until_succeeds("ip -4 addr show wlan0 | grep -q 'inet 192.168.50.'", timeout=60)

    with subtest("hotspot ALONGSIDE the Wi-Fi, same channel, internet shared"):
        try:
            machine.wait_until_succeeds("grep -q '^share 36' /run/sos-netd/state", timeout=60)
        except Exception:
            print(machine.execute("cat /run/sos-netd/state; systemctl status sos-netd --no-pager; journalctl -u sos-netd --no-pager | tail -40; iw dev; iw dev wlan0 link; iw list | grep -A4 'valid interface combinations'; cat /run/sos-netd/hostapd.log")[1])
            raise
        print(state())
        machine.succeed("iw dev uap0 info | grep -q 'type AP'")
        machine.wait_until_succeeds("iw dev uap0 info | grep -q 'channel 36'", timeout=30)
        # The best the uplink allows: its 80 MHz.
        assert "802.11ac 80 MHz" in state(), state() + machine.execute("cat /run/sos-netd/hostapd.log")[1]
        machine.succeed("nmcli -t -f DEVICE,STATE dev | grep -q '^wlan0:connected'") # uplink untouched
        psk = machine.succeed("sos-hotspot psk").strip()
        machine.succeed(f"printf 'network={{\\n ssid=\"izels-pi4\"\\n psk=\"{psk}\"\\n}}\\n' > /tmp/phone.conf")
        machine.succeed(f"{phone} wpa_supplicant -B -i wlan2 -c /tmp/phone.conf")
        machine.wait_until_succeeds(f"{phone} iw dev wlan2 link | grep -q 'SSID: izels-pi4'", timeout=60)
        machine.succeed("printf '#!/bin/sh\\ncase \"$1\" in bound) ip addr add $ip/$mask dev $interface; ip route add default via $router;; esac\\nexit 0\\n' > /tmp/udhcpc.sh && chmod +x /tmp/udhcpc.sh")
        machine.succeed(f"{phone} busybox udhcpc -i wlan2 -q -n -t 10 -s /tmp/udhcpc.sh")
        machine.succeed(f"{phone} ip -4 addr show wlan2 | grep -q 'inet 10.42.4.'")
        machine.succeed(f"{phone} nc -z -w 5 10.42.4.1 22")                      # the Pi itself
        out = machine.succeed(f"{phone} busybox nslookup -type=a izels-pi4 10.42.4.1")  # by name
        addrs = [l.split()[-1] for l in out.split("izels-pi4", 1)[1].splitlines() if l.startswith("Address")]
        assert addrs == ["10.42.4.1"], out
        machine.wait_until_succeeds(f"{phone} ping -c 1 -W 3 203.0.113.1", timeout=30) # the internet, via NAT
        # IPv6 alongside (router.nix): an address of its own on the hotspot, the Pi and its DNS
        # over IPv6, and the IPv6 internet through NAT66 (the router has no route back to fd42::,
        # so a reply proves the Pi rewrote the source).
        machine.wait_until_succeeds("ip -6 route show default | grep -q wlan0", timeout=60)  # (the Pi's own, from the router)
        machine.succeed(f"{phone} sysctl -qw net.ipv6.conf.wlan2.accept_ra=2 net.ipv6.conf.wlan2.autoconf=1")
        machine.wait_until_succeeds(f"{phone} ip -6 addr show wlan2 | grep -q 'inet6 fd42:5049:3400:1:'", timeout=60)
        machine.wait_until_succeeds(f"{phone} ping -6 -c 1 -W 3 fd42:5049:3400:1::1", timeout=30)
        out = machine.succeed(f"{phone} busybox nslookup -type=a izels-pi4 fd42:5049:3400:1::1")
        assert "10.42.4.1" in out, out
        machine.wait_until_succeeds(f"{phone} ping -6 -c 1 -W 3 2001:db8:ffff::1", timeout=60)

    with subtest("router moves to 2.4 GHz -> the hotspot follows it to channel 6"):
        router_up("g", 6)
        machine.wait_until_succeeds("ip -4 addr show wlan0 | grep -q 'inet 192.168.50.' && iw dev wlan0 link | grep -q 'freq: 24'", timeout=120)
        machine.wait_until_succeeds("grep -q '^share 6 ' /run/sos-netd/state", timeout=60)
        machine.succeed("iw dev uap0 info | grep -q 'channel 6 '")
        machine.succeed("nmcli -t -f DEVICE,STATE dev | grep -q '^wlan0:connected'")

    with subtest("no network at all -> the fallback hotspot (never unreachable)"):
        machine.succeed(f"{router} pkill hostapd")
        machine.wait_until_succeeds("nmcli -t -f NAME connection show --active | grep -qx sos-hotspot", timeout=120)
        machine.wait_until_succeeds("grep -q '^fallback' /run/sos-netd/state", timeout=30)
        print(machine.succeed("sos-access"))
  '';
}
