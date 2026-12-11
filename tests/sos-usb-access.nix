# Fast tier (KVM, ~1 min): sos.usb.access, the Pi over a USB-C cable, end to end. dummy_hcd gives
# the VM a virtual USB device-mode controller wired to a virtual host port: the gadget binds to
# it, and the same VM's USB host side sees what a laptop would: a cdc_ncm network card and a
# ttyACM serial port. The "laptop" network card moves into its own namespace, gets an address by
# DHCP (a laptop: no route or DNS through the Pi; a phone, Android's DHCP client: the Pi as its
# router + DNS, NAT) and reaches SSH; the host end is eth* as Android needs; the serial port
# answers with `login:`.
#
#   nix build .#checks.x86_64-linux.sos-usb-access -L      (part of make pi4-test-fast)
{ pkgs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-usb-access";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/usb-access.nix ];
    networking.hostName = "izels-pi4";
    sos.usb.access.enable = true;
    services.openssh.enable = true;
    environment.systemPackages = with pkgs; [ busybox netcat-openbsd ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = let
    # udhcpc's hook: apply the lease and record what the Pi offered.
    dhcpHook = pkgs.writeShellScript "udhcpc-hook" ''
      [ "$1" = bound ] || exit 0
      ${pkgs.iproute2}/bin/ip addr add "$ip/$mask" dev "$interface"
      echo "ip=$ip router=$router dns=$dns" > /tmp/lease
    '';
  in ''
    ${builtins.readFile ./lib/limits.py}
    laptop = "ip netns exec laptop"
    machine.wait_for_unit("multi-user.target")

    with subtest("no device-mode controller: the gadget waits quietly"):
        machine.succeed("systemctl is-active usb-gadget.service")

    with subtest("a controller + a host port (dummy_hcd): the gadget binds, usb0 is 10.45.0.1"):
        machine.succeed("modprobe dummy_hcd && systemctl restart usb-gadget.service usb-gadget-dhcp.service")
        machine.wait_until_succeeds("grep -q dummy_udc /sys/kernel/config/usb_gadget/pi4/UDC", timeout=20)
        machine.wait_until_succeeds("ip -4 addr show usb0 | grep -q 10.45.0.1/24", timeout=20)

    with subtest("the laptop side: a cdc_ncm network card, moved into its own namespace"):
        host_mac = machine.succeed("cat /sys/kernel/config/usb_gadget/pi4/functions/ncm.usb0/host_addr").strip()
        machine.wait_until_succeeds(f"ip -o link | grep -qi '{host_mac}'", timeout=30)
        nic = machine.succeed(f"ip -o link | grep -i '{host_mac}' | cut -d: -f2 | tr -d ' '").strip()
        machine.succeed(f"ip netns add laptop && ip link set {nic} netns laptop")
        machine.succeed(f"{laptop} ip link set lo up && {laptop} ip link set {nic} up")

    with subtest("a phone would take it: the kernel names the host's end eth*, which Android manages"):
        # (Before udev renames it here. With the old locally administered address it was usb*,
        # which Android ignores: the phones saw nothing on the cable.)
        machine.succeed("dmesg | grep -E 'cdc_ncm .* eth[0-9]+: register' >/dev/null")

    with subtest("DHCP, a laptop: an address only, no route or DNS through the Pi"):
        machine.wait_until_succeeds(f"{laptop} busybox udhcpc -i {nic} -n -q -t 3 -s ${dhcpHook}", timeout=60)
        lease = machine.succeed("cat /tmp/lease").strip()
        print(lease)
        assert lease.startswith("ip=10.45.0.") and "router= " in lease and lease.endswith("dns="), lease

    with subtest("DHCP, a phone (Android's client): the Pi as its router and DNS, its name, NAT out"):
        machine.succeed(f"{laptop} ip addr flush dev {nic}")
        machine.wait_until_succeeds(f"{laptop} busybox udhcpc -i {nic} -n -q -t 3 -V android-dhcp-16 -s ${dhcpHook}", timeout=60)
        lease = machine.succeed("cat /tmp/lease").strip()
        print(lease)
        assert "router=10.45.0.1 " in lease and lease.endswith("dns=10.45.0.1"), lease
        machine.succeed(f"{laptop} busybox nslookup izels-pi4 10.45.0.1 > /tmp/ns; grep -q 'Address.*10.45.0.1' /tmp/ns")
        machine.succeed("sysctl -n net.ipv4.ip_forward | grep -qx 1")
        machine.succeed("iptables-save -t nat > /tmp/nat; grep -q usb0 /tmp/nat")

    with subtest("SSH answers over the cable"):
        machine.wait_until_succeeds(f"{laptop} sh -c 'echo | nc -w 5 10.45.0.1 22' | grep -q ^SSH-2.0", timeout=30)

    with subtest("serial console: the laptop's ttyACM gets a login prompt"):
        machine.wait_for_unit("serial-getty@ttyGS0.service")
        machine.wait_until_succeeds("ls /dev/ttyACM0", timeout=20)
        machine.wait_until_succeeds(
            "stty -F /dev/ttyACM0 raw -echo; (sleep 1; printf '\\r' > /dev/ttyACM0) & timeout 5 cat /dev/ttyACM0 > /tmp/acm || true; grep -q 'login:' /tmp/acm",
            timeout=60)
  '';
}
