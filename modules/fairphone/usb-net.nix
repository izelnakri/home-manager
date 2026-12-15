# SSH over the USB cable (the phone a USB network device, 172.16.42.1) and awake while a computer
# holds that link: the main system and the unlock system (modules/fairphone/unlock.nix) both.
# (Was in hosts/fairphone-6-plus/configuration.nix; moved here for the unlock system, round 13b.)
{ pkgs, ... }:
{
  # SSH over the USB cable, as postmarketOS does: the phone is a USB network device (NCM) at
  # 172.16.42.1, the computer gets 172.16.42.2 from it: `ssh izelnakri@172.16.42.1`. The way in
  # when the screen doesn't come up.
  boot.kernelModules = [ "libcomposite" ];
  systemd.services.sos-fp6-usb-net = {
    description = "SSH over the USB cable (NCM gadget, 172.16.42.1)";
    wantedBy = [ "multi-user.target" ];
    after = [ "sys-kernel-config.mount" ];
    path = [ pkgs.coreutils pkgs.iproute2 pkgs.kmod ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      modprobe libcomposite || true
      g=/sys/kernel/config/usb_gadget/sos
      if [ ! -d $g ]; then
        mkdir -p $g/strings/0x409 $g/configs/c.1/strings/0x409 $g/functions/ncm.usb0
        echo 0x1d6b > $g/idVendor; echo 0x0104 > $g/idProduct # (Linux Foundation, multifunction)
        echo Fairphone > $g/strings/0x409/manufacturer
        echo "fairphone-6-plus (NixOS)" > $g/strings/0x409/product
        echo NCM > $g/configs/c.1/strings/0x409/configuration
        # The same MAC addresses every boot (round 13: random ones each boot, and the computer's old
        # lease held the one address: "no address available").
        echo 02:f6:00:00:00:01 > $g/functions/ncm.usb0/dev_addr  # the phone's side
        echo 02:f6:00:00:00:02 > $g/functions/ncm.usb0/host_addr # the computer's side
        ln -s $g/functions/ncm.usb0 $g/configs/c.1/
      fi
      udc=$(ls /sys/class/udc | head -1)
      [ -n "$udc" ] || { echo "no USB device controller (the port is a host now?)"; exit 0; }
      # Only while something is plugged in (a Type-C partner; udev below re-runs this on plug-in
      # and detaches on unplug): bound, the controller never powers down, and kept the SoC's CX
      # rail at its 256 vote asleep: 79 mA suspended against 53 with it off (2026-12-13). With no
      # Type-C reporting at all (no port), bound always, as before. Was: always `echo "$udc" > UDC`.
      if ls -d /sys/class/typec/port* >/dev/null 2>&1 && ! ls -d /sys/class/typec/port*-partner >/dev/null 2>&1; then
        echo "" > $g/UDC 2>/dev/null || true
        echo "nothing plugged in: the gadget waits (the USB controller may power down)"; exit 0
      fi
      # A partner with no USB host behind it (a wall charger) leaves the controller unbindable
      # ("Device or resource busy") and no usb0: nothing to set up, not a failure (2026-12-13).
      # Was: `[ "$(cat $g/UDC)" = "$udc" ] || echo "$udc" > $g/UDC || true`, then usb0 assumed.
      [ "$(cat $g/UDC)" = "$udc" ] || echo "$udc" > $g/UDC 2>/dev/null || true
      dev=$(cat $g/functions/ncm.usb0/ifname 2>/dev/null) || dev=""
      [ -n "$dev" ] || { echo "the gadget isn't bound (a charger, no USB host?): nothing to set up"; exit 0; }
      ip link set "$dev" up
      ip addr replace 172.16.42.1/24 dev "$dev"
      # The computer's internet here, when this phone has none better (Wi-Fi 600, mobile data 700):
      # the Pi NATs it (modules/raspberry-pi/usb-phone-net.nix). Unplugged, the link is down and
      # the route skipped (ignore_routes_with_linkdown below). (Round 13b: no internet either way.)
      ip route replace default via 172.16.42.2 dev "$dev" metric 900
    '';
  };
  # The USB controller may power down when idle: DWC3 leaves runtime PM off ("on") for userspace
  # to allow (Android does), and the plug-in and unplug of a Type-C partner attach and detach the
  # gadget above (the UCSI firmware keeps the role at "device" after an unplug, so nothing else
  # tells the controller). Re-run on plug-in, not just bound: binding makes usb0 anew, without
  # its address.
  services.udev.extraRules = let
    detach = pkgs.writeShellScript "sos-usb-detach" ''
      echo "" > /sys/kernel/config/usb_gadget/sos/UDC 2>/dev/null; true
    '';
  in ''
    ACTION=="add", SUBSYSTEM=="platform", DRIVER=="dwc3-qcom", ATTR{power/control}="auto"
    ACTION=="add", SUBSYSTEM=="typec", KERNEL=="port[0-9]*-partner", RUN+="${pkgs.systemd}/bin/systemctl --no-block restart sos-fp6-usb-net.service"
    ACTION=="remove", SUBSYSTEM=="typec", KERNEL=="port[0-9]*-partner", RUN+="${detach}"
  '';
  # Awake while a computer holds the cable's data link (the gadget "configured"): deploys, SSH and
  # fastboot work without waking the phone by hand (round 13: it slept on battery mid-session;
  # the Pi's USB-A port doesn't charge it, so it counted as on battery). Unplugged, or on a
  # plain charger, it suspends as always.
  systemd.services.sos-fp6-awake-on-usb = {
    description = "No suspend while a computer is connected over USB";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils pkgs.systemd ];
    serviceConfig.Restart = "always";
    script = ''
      held=""
      while :; do
        state=$(cat /sys/class/udc/*/state 2>/dev/null | head -1)
        if [ "$state" = configured ] && [ -z "$held" ]; then
          systemd-inhibit --what=sleep:idle --who="USB link" --why="a computer is connected" sleep infinity &
          held=$!; echo "a computer is connected: staying awake"
        elif [ "$state" != configured ] && [ -n "$held" ]; then
          kill "$held" 2>/dev/null; held=""; echo "the computer is gone: suspend allowed again"
        fi
        sleep 5
      done
    '';
  };
  services.dnsmasq = {
    enable = true;
    resolveLocalQueries = false;
    settings = {
      interface = "usb0";
      bind-dynamic = true;
      # The computer gets .2; a second one (another cable, a stale lease) up to .9.
      # Was: [ "172.16.42.2,172.16.42.2,255.255.255.0,1h" ]
      dhcp-range = [ "172.16.42.2,172.16.42.9,255.255.255.0,1h" ];
      dhcp-host = [ "02:f6:00:00:00:02,172.16.42.2" ];
      dhcp-authoritative = true; # (a lease from a previous boot doesn't block a new one)
      dhcp-option = [ "3" "6" ]; # (no gateway or DNS: the computer keeps its own internet)
      port = 0; # (DHCP only)
    };
  };
  networking.networkmanager.unmanaged = [ "usb0" ];
  boot.kernel.sysctl."net.ipv4.conf.all.ignore_routes_with_linkdown" = 1;
  boot.kernel.sysctl."net.ipv4.conf.default.ignore_routes_with_linkdown" = 1;
  # DNS when the cable is the way out (no Wi-Fi or mobile network to get one from): after theirs.
  networking.networkmanager.appendNameservers = [ "9.9.9.9" "1.1.1.1" ];
  # This phone's internet to the computer on the cable (the Pi routes through it, metric 900).
  networking.nat = {
    enable = true;
    internalIPs = [ "172.16.42.0/24" ];
  };
  networking.firewall.interfaces.usb0.allowedUDPPorts = [ 67 ];
}
