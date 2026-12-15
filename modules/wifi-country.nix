# The Wi-Fi rules (channels, power; a 5 GHz hotspot needs them) of the country of that time
# zone (the system's zone.tab: Europe/Istanbul is TR): at boot, and whenever the zone changes.
# Shared (was the Pi's): the Fairphone ran with none ("00", the world rules: low power, 5 GHz
# channels only passively; round 15).
{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.iw ]; # `iw reg get`
  hardware.wirelessRegulatoryDatabase = true; # (the rules themselves: without, every country is "00")
  systemd.services.wifi-country = {
    description = "Wi-Fi country of the time zone";
    wantedBy = [ "multi-user.target" ];
    before = [ "NetworkManager.service" ]; # the hotspot starts under the right rules
    path = with pkgs; [ iw kmod gawk coreutils ];
    serviceConfig.Type = "oneshot";
    # (No start limit: idempotent and cheap, and /etc changes many times while a phone boots: the
    # watcher below started it until systemd refused, "start-limit-hit", round 15.)
    unitConfig.StartLimitIntervalSec = 0;
    script = ''
      # (A fresh system has no zone yet: no /etc/localtime.)
      zone=$(readlink /etc/localtime || true); zone=''${zone#*zoneinfo/}
      cc=""
      [ -z "$zone" ] || cc=$(awk -v z="$zone" '!/^#/ && $3 == z { print $1; exit }' /etc/zoneinfo/zone.tab)
      if [ -z "$cc" ]; then echo "no country for time zone \"$zone\" (none yet, or UTC): keeping the Wi-Fi rules"; exit 0; fi
      modprobe cfg80211
      # Only a real change: this runs on every change in /etc (below), and setting the country
      # makes the Wi-Fi recheck its channels.
      now=$(iw reg get | awk '/^global/ { g = 1; next } g && /^country/ { print substr($2, 1, 2); exit }')
      if [ "$now" = "$cc" ]; then exit 0; fi
      iw reg set "$cc" && echo "Wi-Fi country: $cc"
    '';
  };
  # /etc, not /etc/localtime: that is a symlink, and the watch follows it to the zone file, which
  # a new zone never touches (timedatectl replaces the link; only the first zone was seen).
  systemd.paths.wifi-country = {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = "/etc";
    # pathConfig.PathChanged = "/etc/localtime";
  };
}
