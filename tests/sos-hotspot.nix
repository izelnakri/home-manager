# Fast tier (KVM, ~1 min): sos-hotspot and the remote-links indicator, end to end, on two
# virtual Wi-Fi radios (mac80211_hwsim). Radio 0 is the Pi's wlan0 (NetworkManager); radio 1
# moves into its own network namespace and plays the phone: it joins "izels-pi4" with the
# password, gets an address by DHCP, reaches SSH by name but not a dev server (the password is
# public), and shows up in sos-links as "hotspot" with its app and round trip.
#
#   nix build .#checks.x86_64-linux.sos-hotspot -L      (part of make pi4-test-fast)
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-hotspot";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/remote.nix ../modules/raspberry-pi/router.nix ];
    sos.router.blockAds = true; # (checked below: the list reaches the hotspot's DNS)
    _module.args.inputs = inputs;
    networking.hostName = "izels-pi4";
    networking.networkmanager.enable = true;
    # As on the Pi (hosts/izels-pi4/configuration.nix): Wi-Fi always managed.
    networking.networkmanager.settings."device-wifi-managed" = {
      match-device = "type:wifi";
      managed = 1;
    };
    networking.networkmanager.unmanaged = [ "interface-name:wlan1" ]; # the phone's radio
    # NetworkManager's wpa_supplicant (D-Bus controlled), as on the Pi; the test framework
    # turns wireless off by default.
    networking.wireless.enable = lib.mkOverride 5 true; # beats qemu-vm.nix mkVMOverride false
    services.openssh.enable = true;
    # This test drives sos-hotspot by hand; sos-netd's automatic policy has its own test
    # (tests/sos-netd.nix).
    systemd.services.sos-netd.wantedBy = lib.mkForce [ ];
    users.users.izelnakri = {
      isNormalUser = true;
      extraGroups = [ "networkmanager" ];
      password = "right"; # (the SSH guessing check below)
    };
    environment.systemPackages = with pkgs; [ iw wpa_supplicant busybox netcat-openbsd python3 sshpass ];
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    phone = "ip netns exec phone"
    machine.wait_for_unit("NetworkManager.service")
    # Radios plugged in after boot, like a USB adapter (loaded at boot, udev's events for them
    # can come before udevd runs, and NetworkManager then ignores them as "not initialized").
    machine.succeed("modprobe mac80211_hwsim radios=2")
    # Managed once udev has seen the radio (it starts "unmanaged: not initialized by udev").
    try:
        machine.wait_until_succeeds("nmcli -t -f DEVICE,STATE dev | grep -q '^wlan0:disconnected'", timeout=90)  # (udev is slow in a VM on a busy Pi)
    except Exception:
        print(machine.execute("nmcli dev; nmcli -f GENERAL.STATE,GENERAL.REASON dev show wlan0; udevadm info /sys/class/net/wlan0; systemctl status wpa_supplicant --no-pager; journalctl -b -u NetworkManager --no-pager | tail -40")[1])
        raise

    with subtest("phone radio in its own namespace (packets really cross the air)"):
        phy = machine.succeed("cat /sys/class/net/wlan1/phy80211/name").strip()
        machine.succeed(f"ip netns add phone && iw phy {phy} set netns name phone")
        machine.succeed(f"{phone} ip link set lo up")
        # The radio leaving restarts wpa_supplicant (NixOS's udev rule, like unplugging a USB
        # adapter): wait until NetworkManager has wlan0 back.
        machine.sleep(2)
        machine.wait_until_succeeds("systemctl is-active -q wpa_supplicant && nmcli -t -f DEVICE,STATE dev | grep -Eq '^wlan0:(disconnected|connected)'", timeout=30)

    with subtest("sos-hotspot on, as the user (no root): an access point at 10.42.4.1, its fixed password"):
        # A Pi from before saved a random password: the configured one replaces it.
        machine.succeed("su izelnakri -c 'sos-hotspot psk' && nmcli connection modify sos-hotspot wifi-sec.psk oldrandompass")
        out = machine.succeed("su izelnakri -c 'sos-hotspot on' 2>&1")
        print(out)
        assert "hotspot on" in out and "10.42.4.1" in out, out
        psk = machine.succeed("nmcli -s -g 802-11-wireless-security.psk connection show sos-hotspot").strip()
        assert psk == "izelnakri", psk
        machine.succeed("ip -4 addr show wlan0 | grep -q 10.42.4.1/24")

    with subtest("the phone joins with the password and gets an address by DHCP"):
        machine.succeed(
            f"printf 'network={{\\n ssid=\"izels-pi4\"\\n psk=\"{psk}\"\\n}}\\n' > /tmp/phone.conf")
        machine.succeed(f"{phone} wpa_supplicant -B -i wlan1 -c /tmp/phone.conf")
        machine.wait_until_succeeds(f"{phone} iw dev wlan1 link | grep -q 'SSID: izels-pi4'", timeout=60)
        machine.succeed(
            "printf '#!/bin/sh\\n[ \"$1\" = bound ] && ip addr add $ip/$mask dev $interface\\nexit 0\\n'"
            " > /tmp/udhcpc.sh && chmod +x /tmp/udhcpc.sh")
        machine.succeed(f"{phone} busybox udhcpc -i wlan1 -q -n -t 10 -s /tmp/udhcpc.sh")
        print(machine.succeed(f"{phone} ip -4 addr show wlan1"))
        machine.succeed(f"{phone} ip -4 addr show wlan1 | grep -q 'inet 10.42.4.'")

    with subtest("router: BBR, MSS clamping, the DNS cache and the ad list on the hotspot"):
        assert machine.succeed("sysctl -n net.ipv4.tcp_congestion_control").strip() == "bbr"
        machine.succeed("iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu")
        machine.succeed("systemctl restart firewall")  # (a reload must not pile the rule up)
        rules = machine.succeed("iptables -t mangle -S FORWARD")
        assert rules.count("TCPMSS") == 1, rules
        out = machine.succeed(f"{phone} busybox nslookup -type=a ad.doubleclick.net 10.42.4.1")
        assert "0.0.0.0" in out, out
        # (the Pi's own DNS is untouched)
        machine.fail("grep -q doubleclick /etc/hosts")

    with subtest("from the hotspot: SSH at the name izels-pi4; other ports closed (public password)"):
        out = machine.succeed(f"{phone} busybox nslookup -type=a izels-pi4 10.42.4.1")
        addrs = [l.split()[-1] for l in out.split("izels-pi4", 1)[1].splitlines() if l.startswith("Address")]
        assert addrs == ["10.42.4.1"], out  # only it (not the Pi's /etc/hosts: 127.0.0.2)
        machine.succeed(f"{phone} nc -z -w 5 10.42.4.1 22")
        machine.succeed("systemd-run --unit devserver python3 -m http.server 5173 --bind 0.0.0.0")
        machine.wait_for_open_port(5173)
        machine.fail(f"{phone} nc -z -w 5 10.42.4.1 5173")

    with subtest("sos-links: the phone, on the hotspot, with its app and round trip"):
        machine.succeed(f"{phone} sh -c 'sleep 60 | nc 10.42.4.1 22 >/dev/null' >/dev/null 2>&1 &")
        machine.wait_until_succeeds(f"{phone} ss -tn | grep -q '10.42.4.1:22'", timeout=10)
        out = machine.wait_until_succeeds("sos-links | grep -E '^10\\.42\\.4\\.[0-9]+ +hotspot +[0-9.]+ms +ssh'", timeout=30)
        print(machine.succeed("sos-links"))

    with subtest("SSH password guessing from the hotspot: a person mistyping gets in, a parallel burst is refused"):
        # (last but one: afterwards the phone's address is refused for a while)
        ssh = (f"{phone} sshpass -p {{pw}} ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
               "-o PreferredAuthentications=password,keyboard-interactive -o ConnectTimeout=10 izelnakri@10.42.4.1 true")
        # A person: 21 wrong passwords in a row, a few seconds apart (typing), then the right one.
        # (sshpass gives up after one wrong try per connection: 21 connections.)
        for _ in range(21):
            machine.fail(ssh.format(pw="wrong"))
            machine.sleep(3)
        machine.succeed(ssh.format(pw="right"))
        # A script: 20 connections at once, each failing: the address is refused soon after.
        machine.execute(f"for i in $(seq 20); do ({ssh.format(pw='wrong')} >/dev/null 2>&1 &); done; sleep 20")
        machine.wait_until_succeeds("journalctl -u sshd -b | grep -qi penalty", timeout=60)
        print(machine.succeed("journalctl -u sshd -b | grep -i penalty | tail -3"))
        machine.fail(ssh.format(pw="right"))  # refused for now, even with the right password

    with subtest("status lists the phone; off goes back"):
        out = machine.succeed("su izelnakri -c 'sos-hotspot status'")
        assert "10.42.4." in out.split("devices on it:")[1], out
        machine.succeed("su izelnakri -c 'sos-hotspot off'")
        machine.fail("nmcli -t -f NAME connection show --active | grep -qx sos-hotspot")
  '';
}
