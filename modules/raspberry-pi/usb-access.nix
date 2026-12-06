# The Pi over a USB-C cable: plug its USB-C port into a laptop, and the laptop sees a network
# card and a serial port (a USB "gadget": the port is in device mode, as the Pi 4's DT sets it).
#
#   sos.usb.access.enable = true;   (on on the Pi)
#
#   * `mosh izels-pi4` (sos-route puts the name on the cable while it's in; or 10.45.0.1). The
#     laptop gets 10.45.0.x by DHCP, with no route or DNS through the Pi: its own internet stays
#     as it was. A cable is physical access, so SSH (and so mosh) takes the password here too
#     (remote.nix, trustedNets).
#   * Serial console: `screen /dev/ttyACM0` (or `picocom`; Android: "Serial USB Terminal") →
#     `login:`. Works with no network at all.
#
# It's the Pi's only USB-C port, so the laptop powers the Pi too, and a laptop port gives at most
# 5 V / 3 A without negotiation: fine for SSH, short for builds + DisplayLink + drives
# (undervoltage: in0_lcrit_alarm). A way in, not the daily setup: that stays the wall supply.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.usb.access;
  g = "/sys/kernel/config/usb_gadget/pi4";
  net = lib.removeSuffix ".1" cfg.address;
in {
  options.sos.usb.access = {
    enable = lib.mkEnableOption "SSH and a serial console over the USB-C cable (USB gadget)";
    address = lib.mkOption {
      type = lib.types.str;
      default = "10.45.0.1";
      description = "The Pi's address on the cable (/24); next to Bluetooth's 10.44.0.1.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernelModules = [ "libcomposite" ];

    # One composite device: NCM networking (built into Linux, macOS, Windows 11, Android) and an
    # ACM serial port. Fixed MAC addresses, so the laptop keeps one connection profile for it.
    systemd.services.usb-gadget = {
      description = "USB-C gadget: network (usb0) + serial console (ttyGS0)";
      wantedBy = [ "multi-user.target" ];
      after = [ "sys-kernel-config.mount" ];
      path = with pkgs; [ kmod iproute2 coreutils gnused gnugrep config.systemd.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        modprobe libcomposite
        udc=$(ls /sys/class/udc | head -1)
        [ -n "$udc" ] || { echo "no USB device-mode controller"; exit 0; }
        [ -d ${g} ] || {
          mkdir ${g} && cd ${g}
          echo 0x1d6b > idVendor  # Linux Foundation
          echo 0x0104 > idProduct # Multifunction Composite Gadget
          echo 0xEF > bDeviceClass; echo 0x02 > bDeviceSubClass; echo 0x01 > bDeviceProtocol # several functions
          mkdir strings/0x409
          echo ${config.networking.hostName} > strings/0x409/product
          echo NixOS > strings/0x409/manufacturer
          mkdir configs/c.1 configs/c.1/strings/0x409
          echo "network + serial console" > configs/c.1/strings/0x409/configuration
          echo 0xC0 > configs/c.1/bmAttributes # self-powered: never asks the laptop for bus power
          mkdir functions/ncm.usb0 functions/acm.usb0
          id=$(sha256sum /etc/machine-id | head -c 10 | sed 's/../:&/g')
          echo "02$id" > functions/ncm.usb0/dev_addr  # the Pi's end
          # The other end (laptop, phone): a universally administered address (first byte 0c: bits
          # 0 and 1 clear). With a locally administered one (06, as before) the host's cdc_ncm names
          # the link usb0, not eth0, and Android only manages eth*: a phone ignored the cable.
          # echo "06$id" > functions/ncm.usb0/host_addr # the laptop's end
          echo "0c$id" > functions/ncm.usb0/host_addr
          ln -s ${g}/functions/ncm.usb0 ${g}/functions/acm.usb0 configs/c.1/
        }
        cat ${g}/UDC | grep -q . || echo "$udc" > ${g}/UDC
        dev=$(cat ${g}/functions/ncm.usb0/ifname)
        ip addr replace ${cfg.address}/24 dev "$dev"
        ip link set "$dev" up
        systemctl start --no-block serial-getty@ttyGS0.service # the login on /dev/ttyGS0, now that it exists
      '';
    };

    # usb0 (the kernel's name for it; a .link keeps udev from renaming it).
    systemd.network.links."10-usb-gadget" = {
      matchConfig.Driver = "g_ether";
      linkConfig.Name = "usb0";
    };
    # (By driver, not name: a phone on the USB-A ports is usb0 too until udev renames it.)
    networking.networkmanager.unmanaged = [ "driver:g_ether" ];

    # DHCP + DNS on the cable: a laptop gets an address only, a phone the Pi as its way out (below).
    systemd.services.usb-gadget-dhcp = {
      description = "DHCP for a laptop on the USB-C cable";
      after = [ "usb-gadget.service" ];
      requires = [ "usb-gadget.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          "${pkgs.dnsmasq}/bin/dnsmasq" "--keep-in-foreground" "--conf-file=/dev/null"
          # A laptop: an address only (its own internet stays its own). A phone (Android's DHCP
          # client says "android-dhcp-..."): the Pi as its router and DNS, so it reaches the
          # internet through the Pi (NAT, below) and izels-pi4 resolves to the cable's end.
          # (Was: "--port=0", no DNS; no router or DNS for anyone.)
          "--interface=usb0" "--bind-dynamic" "--except-interface=lo"
          "--no-hosts" "--no-resolv" "--server=9.9.9.9" "--server=1.1.1.1"
          "--address=/${config.networking.hostName}/${cfg.address}"
          "--dhcp-range=${net}.10,${net}.50,255.255.255.0,12h"
          "--dhcp-vendorclass=set:phone,android-dhcp"
          "--dhcp-option=tag:phone,option:router,${cfg.address}" "--dhcp-option=tag:phone,option:dns-server,${cfg.address}"
          "--dhcp-option=tag:!phone,option:router" "--dhcp-option=tag:!phone,option:dns-server"
          "--dhcp-leasefile=/run/usb-gadget-dhcp/leases"
        ];
        RuntimeDirectory = "usb-gadget-dhcp";
        Restart = "always";
        RestartSec = 3;
      };
    };
    # networking.firewall.interfaces.usb0.allowedUDPPorts = [ 67 ]; # DHCP (SSH is open already)
    networking.firewall.interfaces.usb0.allowedUDPPorts = [ 53 67 ]; # DNS, DHCP (SSH is open already)
    networking.firewall.interfaces.usb0.allowedTCPPorts = [ 53 ];
    # A phone on the cable reaches the internet through whatever the Pi uses, as the hotspot's
    # and Bluetooth's devices do (without it Android counts the link as useless).
    networking.nat = {
      enable = true;
      internalInterfaces = [ "usb0" ];
    };

    # The serial login: the stock serial-getty@ttyGS0 (NixOS's template, its agetty), started by the
    # script above once bound (/dev/ttyGS0 exists only then). Not a drop-in for the instance: its
    # overrides.conf would shadow the template's, ExecStart included (agetty not found); not Wants= at
    # boot either: with no controller yet it times out waiting for the device and stays failed.
    # systemd.services.usb-gadget.wants = [ "serial-getty@ttyGS0.service" ];
    # systemd.services."serial-getty@ttyGS0" = {
    #   overrideStrategy = "asDropin";
    #   wantedBy = [ "usb-gadget.service" ];
    #   after = [ "usb-gadget.service" ];
    # };
  };
}
