# izels-fp6-plus's ways in, the Pi's modules (round 13b), on both of its systems: the main one and
# the unlock system on `super` (so the disk can be unlocked from a phone or laptop over any of them).
#   - its own Wi-Fi network "izels-fp6-plus" alongside any other (sos-netd; this Wi-Fi chip runs an
#     AP next to its client, as the Pi's), else on its own: password izelnakri (sos.hotspot);
#   - Bluetooth: pairing, the serial console, SSH/mosh over Bluetooth networking (bt-access);
#   - internet shared out over all of them, and in from any of them (NAT, IPv6 alongside: NAT66);
#   - the router's tuning (BBR, MSS clamping, a DNS cache, vnstat), Bluetooth kept on.
# (The USB cable: usb-net.nix, 172.16.42.1. Tailscale: tailscale-join.nix, main system only.)
# Numbered apart from the Pi's (10.42.4 / 10.44.0 / fd42:5049:3400): the phone can be on the Pi's
# hotspot while it runs its own.
{ ... }:
{
  imports = [
    ../raspberry-pi/remote.nix # sos-hotspot, sos-netd, sos-links, sos-access, mosh
    ../raspberry-pi/router.nix # MSS clamping, BBR, DNS cache, IPv6 (NAT66), vnstat
    ../raspberry-pi/bt-access.nix # sos.bluetooth.access: pairing, serial console, PAN
    ../raspberry-pi/bt-autopair.nix # sos.bluetooth.autoPair (none here yet)
    ../raspberry-pi/bt-keepalive.nix # Bluetooth always on, a hung chip restarted
  ];
  sos.hotspot.address = "10.42.6.1/24";
  sos.hotspot.trustedExtra = [ "172.16.42.0/24" ];
  sos.bluetooth.access = { enable = true; network.address = "10.44.6.1"; };
  sos.bluetooth.keepalive.chipRestart = "rfkill"; # (reloading hci_uart crashes this kernel)
  # Off on purpose for a sleep (hosts/fairphone-6-plus: the sos-fp6-bt hook's mark, removed by
  # sos-fp6-bt-back at a wake that isn't quiet): bt-keepalive leaves it off.
  sos.bluetooth.keepalive.holdFile = "/run/sos-fp6-bt-off";
  sos.router.ula = "fd42:5049:3406";
}
