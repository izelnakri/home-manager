# Fast tier (KVM, ~2 min): a phone's USB tethering, through the kernel's real USB stack. dummy_hcd
# gives the VM a virtual USB device controller wired to a virtual host port; a USB gadget on it
# plays the phone (Android's tethering: a CDC NCM network card, "Google" ids), with the phone's
# DHCP server and its "internet" (a web server) behind it in their own namespace. The Pi's side,
# untouched by the test: the USB host sees a cdc_ncm card, NetworkManager takes it by itself,
# the default route goes through it, and sos-uplink says "a phone over USB ... online".
# (What a real phone needs on top: a data cable, and USB tethering on, MANUAL-TESTS section 13.)
#
#   nix build .#checks.aarch64-linux.sos-usb-tether -L      (part of make pi4-test-fast)
{ pkgs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-usb-tether";
  nodes.machine = { ... }: {
    networking.networkmanager.enable = true;
    environment.systemPackages = [ (pkgs.callPackage ../modules/raspberry-pi/sos-uplink.nix { }) pkgs.busybox ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    machine.wait_for_unit("NetworkManager.service")
    g = "/sys/kernel/config/usb_gadget/phone"
    phone = "ip netns exec phone"

    with subtest("the phone, plugged in with USB tethering on: a USB network card on the host"):
        machine.succeed(
            "modprobe dummy_hcd && modprobe libcomposite",
            f"mkdir {g} && cd {g} && echo 0x18d1 > idVendor && echo 0x4eec > idProduct"
            " && mkdir strings/0x409 && echo Phone > strings/0x409/product"
            " && mkdir configs/c.1 functions/ncm.usb0"
            # A phone's own addresses: universally administered, as real ones are.
            " && echo 0c:00:00:00:00:01 > functions/ncm.usb0/dev_addr"
            " && echo 0c:00:00:00:00:02 > functions/ncm.usb0/host_addr"
            " && ln -s functions/ncm.usb0 configs/c.1/ && ls /sys/class/udc > UDC",
        )
        # The phone's end of the link, its DHCP server and its internet, in their own namespace.
        pif = machine.succeed(f"cat {g}/functions/ncm.usb0/ifname").strip()
        machine.succeed(
            f"ip netns add phone && ip link set {pif} netns phone",
            f"{phone} ip addr add 192.168.42.129/24 dev {pif} && {phone} ip link set {pif} up && {phone} ip link set lo up",
            f"{phone} ${pkgs.dnsmasq}/bin/dnsmasq --conf-file=/dev/null --interface={pif} --bind-interfaces --port=0"
            " --dhcp-range=192.168.42.10,192.168.42.50,1h --dhcp-option=option:router,192.168.42.129",
            "mkdir -p /tmp/www && echo ok > /tmp/www/ok",
            f"{phone} busybox httpd -f -p 8080 -h /tmp/www >/dev/null 2>&1 & echo $! > /tmp/httpd.pid",
        )
        machine.wait_until_succeeds("dmesg | grep -E 'cdc_ncm .* register' >/dev/null", timeout=30)

    with subtest("NetworkManager takes it by itself: the Pi's way out is the phone"):
        machine.wait_until_succeeds("ip -4 route show default | grep 'via 192.168.42.129' >/dev/null", timeout=90)
        up = "SOS_UPLINK_URL=http://192.168.42.129:8080/ok sos-uplink"
        machine.wait_until_succeeds(f"{up} > /tmp/up; grep -E 'a phone over USB.*online' /tmp/up", timeout=30)
        print(machine.succeed("cat /tmp/up"))
        line = machine.succeed(f"{up} --line")
        assert line.startswith("Online: via a phone over USB"), line
        # Where the phone reaches the Pi there (it can't resolve izels-pi4 on its own network):
        # the address its DHCP gave the Pi, for `ssh -p 2222 unlock@` it before unlocking.
        assert "the Pi is 192.168.42." in line, line

    with subtest("the phone's internet gone (tethering off upstream): said so"):
        machine.succeed("kill $(cat /tmp/httpd.pid)")
        assert machine.succeed(f"{up} --line").startswith("Not online"), machine.succeed(f"{up} --line")

    with subtest("unplugged: the route goes with it"):
        machine.succeed(f"echo > {g}/UDC")  # (an empty line unbinds it: unplugged)
        machine.wait_until_succeeds("! ip -4 route show default | grep 'via 192.168.42.129' >/dev/null", timeout=30)
  '';
}
