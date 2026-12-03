# Fast tier (KVM, ~1 min): pi4-hotspot and the remote-links indicator, end to end, on two
# virtual Wi-Fi radios (mac80211_hwsim). Radio 0 is the Pi's wlan0 (NetworkManager); radio 1
# moves into its own network namespace and plays the phone: it joins "izels-pi4" with the
# password, gets an address by DHCP, reaches SSH by name but not a dev server (the password is
# public), and shows up in pi4-links as "hotspot" with its app and round trip.
#
#   nix build .#checks.x86_64-linux.pi4-hotspot -L      (part of make pi4-test-fast)
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "pi4-hotspot";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/remote.nix ];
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
    # This test drives pi4-hotspot by hand; pi4-netd's automatic policy has its own test
    # (tests/pi4-netd.nix).
    systemd.services.pi4-netd.wantedBy = lib.mkForce [ ];
    users.users.izelnakri = {
      isNormalUser = true;
      extraGroups = [ "networkmanager" ];
    };
    environment.systemPackages = with pkgs; [ iw wpa_supplicant busybox netcat-openbsd python3 ];
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  testScript = ''
    phone = "ip netns exec phone"
    machine.wait_for_unit("NetworkManager.service")
    # Radios plugged in after boot, like a USB adapter (loaded at boot, udev's events for them
    # can come before udevd runs, and NetworkManager then ignores them as "not initialized").
    machine.succeed("modprobe mac80211_hwsim radios=2")
    # Managed once udev has seen the radio (it starts "unmanaged: not initialized by udev").
    try:
        machine.wait_until_succeeds("nmcli -t -f DEVICE,STATE dev | grep -q '^wlan0:disconnected'", timeout=20)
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

    with subtest("pi4-hotspot on, as the user (no root): an access point at 10.42.4.1, its fixed password"):
        # A Pi from before saved a random password: the configured one replaces it.
        machine.succeed("su izelnakri -c 'pi4-hotspot psk' && nmcli connection modify pi4-hotspot wifi-sec.psk oldrandompass")
        out = machine.succeed("su izelnakri -c 'pi4-hotspot on' 2>&1")
        print(out)
        assert "hotspot on" in out and "10.42.4.1" in out, out
        psk = machine.succeed("nmcli -s -g 802-11-wireless-security.psk connection show pi4-hotspot").strip()
        assert psk == "testing123", psk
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

    with subtest("from the hotspot: SSH at the name izels-pi4; other ports closed (public password)"):
        out = machine.succeed(f"{phone} busybox nslookup -type=a izels-pi4 10.42.4.1")
        addrs = [l.split()[-1] for l in out.split("izels-pi4", 1)[1].splitlines() if l.startswith("Address")]
        assert addrs == ["10.42.4.1"], out  # only it (not the Pi's /etc/hosts: 127.0.0.2)
        machine.succeed(f"{phone} nc -z -w 5 10.42.4.1 22")
        machine.succeed("systemd-run --unit devserver python3 -m http.server 5173 --bind 0.0.0.0")
        machine.wait_for_open_port(5173)
        machine.fail(f"{phone} nc -z -w 5 10.42.4.1 5173")

    with subtest("pi4-links: the phone, on the hotspot, with its app and round trip"):
        machine.succeed(f"{phone} sh -c 'sleep 60 | nc 10.42.4.1 22 >/dev/null' >/dev/null 2>&1 &")
        machine.wait_until_succeeds(f"{phone} ss -tn | grep -q '10.42.4.1:22'", timeout=10)
        out = machine.wait_until_succeeds("pi4-links | grep -E '^10\\.42\\.4\\.[0-9]+ +hotspot +[0-9.]+ms +ssh'", timeout=30)
        print(machine.succeed("pi4-links"))

    with subtest("status lists the phone; off goes back"):
        out = machine.succeed("su izelnakri -c 'pi4-hotspot status'")
        assert "10.42.4." in out.split("devices on it:")[1], out
        machine.succeed("su izelnakri -c 'pi4-hotspot off'")
        machine.fail("nmcli -t -f NAME connection show --active | grep -qx pi4-hotspot")
  '';
}
