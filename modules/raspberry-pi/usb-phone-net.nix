# Internet both ways over the USB cable to the Fairphone (round 13b), on the Pi's main and unlock
# systems: the phone, on a USB-A port, is a USB network device (modules/fairphone/usb-net.nix:
# it 172.16.42.1, this side 172.16.42.2, by its fixed MAC addresses).
#   - The phone's internet here: a default route through it, metric 900, so it's only used when
#     the Pi has nothing better (Wi-Fi is 600, a cable 100). The phone NATs it out.
#   - The Pi's internet there: the phone routes through 172.16.42.2 the same way (metric 900 on
#     its side); this side NATs what comes from 172.16.42.0/24.
# (Was: SSH and deploys only, no internet either way: the phone's DHCP gives no gateway, so a
# laptop on its cable keeps its own internet. It still gives none: this profile adds the route.)
{ ... }:
{
  networking.networkmanager.ensureProfiles.profiles.sos-fairphone-usb = {
    connection = {
      id = "sos-fairphone-usb";
      type = "ethernet";
      autoconnect = "true";
      autoconnect-priority = "10"; # (before NetworkManager's own "Wired connection N")
    };
    ethernet.mac-address = "02:F6:00:00:00:02"; # (the phone gives this side that address)
    ipv4 = {
      method = "auto";
      route-metric = "900";
      routes1 = "0.0.0.0/0,172.16.42.1,900";
      dns = "9.9.9.9;1.1.1.1;";
      dns-priority = "200"; # (others' DNS first: these only matter when this is the way out)
    };
    ipv6.method = "ignore";
  };
  networking.nat = {
    enable = true;
    internalIPs = [ "172.16.42.0/24" ];
  };
}
