# Fast tier (KVM, ~1-2 min): sos-route, the one name on the fastest link. Two VMs joined by three
# virtual networks standing in for the USB-C cable, the Pi's hotspot and Bluetooth (the Pi's
# real addresses on each). The laptop's `izels-pi4` follows: the cable while it's there, then
# the faster of hotspot / Bluetooth (delays from tc netem, and back when they swap), then no entry
# (DNS, i.e. Tailscale). The Pi finds the laptop by its DHCP lease. Stopping the service leaves
# /etc/hosts as it was.
#
#   nix build .#checks.x86_64-linux.sos-route -L      (part of make pi4-test-fast)
{ pkgs }:
let
  links = { eth1 = "10.45.0"; eth2 = "10.42.4"; eth3 = "10.44.0"; }; # usb, hotspot, bluetooth
  node = host: peers: { lib, ... }: {
    imports = [ ../modules/sos-route.nix ];
    virtualisation.vlans = [ 1 2 3 ];
    networking.interfaces = lib.mapAttrs (_: net: {
      ipv4.addresses = [ { address = "${net}.${toString host}"; prefixLength = 24; } ];
    }) links;
    sos.route.peers = peers;
    environment.systemPackages = [ pkgs.iproute2 pkgs.shellcheck ];
  };
in
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-route";

  nodes.pi = node 1 {
    omnibook = [
      { route = "usb"; tier = 1; lease = "/run/usb-gadget-dhcp/leases"; }
      { route = "hotspot"; lease = "/run/sos-netd/leases /var/lib/NetworkManager/dnsmasq-*.leases"; }
    ];
  };
  nodes.laptop = { config, ... }: {
    imports = [ (node 2 { izels-pi4 = builtins.filter (c: c.mdns or null == null) config.sos.route.pi4Links; }) ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    def pi_is(addr):
        laptop.wait_until_succeeds(f"getent hosts izels-pi4 | grep -q '^{addr} '", timeout=40)
        print(laptop.succeed("sos-route"))

    start_all()
    laptop.wait_for_unit("sos-route.service")
    pi.wait_for_unit("sos-route.service")
    laptop.succeed("shellcheck -s bash ${../modules/sos-route.sh}")

    with subtest("all links up: the cable (tier 1)"):
        pi_is("10.45.0.1")

    with subtest("cable out: the faster of hotspot and Bluetooth"):
        laptop.succeed("tc qdisc add dev eth3 root netem delay 30ms")  # Bluetooth slow
        laptop.succeed("ip link set eth1 down")
        pi_is("10.42.4.1")

    with subtest("they swap: Bluetooth, now clearly faster"):
        laptop.succeed("tc qdisc del dev eth3 root && tc qdisc add dev eth2 root netem delay 30ms")
        pi_is("10.44.0.1")

    with subtest("no direct link: no entry, the name is DNS's (Tailscale)"):
        laptop.succeed("ip link set eth2 down && ip link set eth3 down")
        laptop.wait_until_succeeds("! grep -q sos-route /etc/hosts", timeout=40)
        laptop.succeed("sos-route | grep 'izels-pi4 → tailscale' >/dev/null")

    with subtest("cable back in: straight to it"):
        laptop.succeed("ip link set eth1 up")
        pi_is("10.45.0.1")

    with subtest("the Pi finds the laptop by its DHCP lease"):
        pi.succeed("mkdir -p /run/usb-gadget-dhcp && echo '9999999999 06:00:00:00:00:02 10.45.0.2 omnibook *' > /run/usb-gadget-dhcp/leases")
        pi.wait_until_succeeds("getent hosts omnibook | grep -q '^10.45.0.2 '", timeout=40)

    with subtest("stopped: its lines are gone, the rest of /etc/hosts as it was"):
        laptop.succeed("systemctl stop sos-route")
        laptop.succeed("! grep -q sos-route /etc/hosts && grep -q localhost /etc/hosts")
  '';
}
