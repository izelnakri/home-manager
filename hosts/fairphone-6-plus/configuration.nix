# The Fairphone 6 / 6+ on NixOS, phase 1 (INSTALL.md): its mainline kernel, firmware and boot image
# (modules/fairphone/fp6.nix), its root on a microSD card or a USB stick (the image below: the
# same image for either), Phosh (the phone shell postmarketOS uses: calls, on-screen keyboard),
# Waydroid, SSH over the USB cable. Android stays installed on the phone's own storage: the first
# boots are `fastboot boot` from RAM, nothing written to the phone.
#
#   nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.bootImage   boot.img
#   nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.sdImage     the root
#
# Phase 2 (INSTALL.md): the root on `userdata`, encrypted (sos.disk, unl0kr's on-screen keyboard
# in the initrd), and a boot menu over UFS, microSD and USB, as the Pi's.
{ config, lib, pkgs, modulesPath, ... }:
let
  # The same password as the Pi's (sos.password there: "testing"), hashed at build time.
  hash = pkgs.runCommand "fp6-password-hash" { nativeBuildInputs = [ pkgs.mkpasswd ]; } ''
    printf '%s' testing | mkpasswd --stdin -m sha-512 -S Fp6nasSaltFixed1 > $out
  '';
in
{
  imports = [
    "${modulesPath}/installer/sd-card/sd-image.nix" # the root image (microSD or USB stick)
    ../../modules/fairphone/fp6.nix
    ../../modules/android.nix # scrcpy + adb (shared with the Pi)
    ../../modules/disk.nix # sos.disk: phase 2's encrypted userdata, the Pi's declaration
  ];

  sos.fp6.enable = true;
  # (Was: "NOT a flashable image yet": no kernel, DTB, firmware or boot image. Those are here now.)

  # The root: ext4 labelled NIXOS_FP6, found by its label on the microSD card or a USB stick (OTG).
  # Its first partition (FAT) carries this generation's boot.img too, for `fastboot boot` from
  # any computer the card is read on.
  image.baseName = "nixos-fp6";
  sdImage = {
    rootVolumeLabel = "NIXOS_FP6";
    firmwarePartitionName = "FP6BOOT";
    # Room for boot.img (35 MB: the kernel and a 23 MB initrd) and the next one; the default
    # 30 MB stopped the first image build ("Disk full").
    firmwareSize = 128;
    compressImage = false;
    populateFirmwareCommands = ''
      cp ${config.system.build.bootImage} firmware/boot.img
    '';
    populateRootCommands = "";
  };

  networking.hostName = "fairphone-6-plus";
  networking.networkmanager.enable = true;
  networking.firewall.enable = true;

  # The time zone follows the phone, as on the Pi (tzupdate: by its address).
  time.timeZone = null;
  services.tzupdate.enable = true;
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.trusted-users = [ "root" "@wheel" ];

  users.mutableUsers = false;
  users.users.izelnakri = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "render" "input" "feedbackd" "dialout" ];
    shell = pkgs.zsh;
    hashedPasswordFile = "${hash}";
    openssh.authorizedKeys.keys = import ../../modules/ssh-keys.nix;
  };
  users.users.root.hashedPasswordFile = "${hash}";

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = true;
  security.polkit.enable = true;

  # The phone's shell: Phosh (touch first, squeekboard's on-screen keyboard, the lock screen).
  services.desktopManager.phosh = {
    enable = true;
    user = "izelnakri";
    group = "users";
  };
  # Android apps: Waydroid (the kernel has binder and binderfs: pkgs/fairphone-fp6/kernel.config).
  virtualisation.waydroid.enable = true;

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
        ln -s $g/functions/ncm.usb0 $g/configs/c.1/
      fi
      udc=$(ls /sys/class/udc | head -1)
      [ -n "$udc" ] || { echo "no USB device controller (the port is a host now?)"; exit 0; }
      echo "$udc" > $g/UDC || true
      dev=$(cat $g/functions/ncm.usb0/ifname)
      ip link set "$dev" up
      ip addr replace 172.16.42.1/24 dev "$dev"
    '';
  };
  services.dnsmasq = {
    enable = true;
    resolveLocalQueries = false;
    settings = {
      interface = "usb0";
      bind-dynamic = true;
      dhcp-range = [ "172.16.42.2,172.16.42.2,255.255.255.0,1h" ];
      dhcp-option = [ "3" "6" ]; # (no gateway or DNS: the computer keeps its own internet)
      port = 0; # (DHCP only)
    };
  };
  networking.networkmanager.unmanaged = [ "usb0" ];
  networking.firewall.interfaces.usb0.allowedUDPPorts = [ 67 ];

  services.openssh = {
    enable = true;
    settings.PermitRootLogin = "no";
  };

  environment.systemPackages = with pkgs; [
    git vim htop fastfetch usbutils pciutils
  ];

  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "firmware-fairphone-fp6" ];

  # The disk, declared like the Pi's (modules/disk.nix): Android's partitions stay as they are
  # (boot, vendor, modem: the boot chain needs them); NixOS takes `userdata`, all of it LUKS2 →
  # btrfs, unlocked in the initrd (phase 2: unl0kr's on-screen keyboard). Off in phase 1: the root
  # is the microSD/USB image above.
  sos.disk = {
    enable = false;
    device = "/dev/disk/by-partlabel/userdata";
    table = false;
    root = { label = "NIXOS_FP6"; cryptLabel = "CRYPT_FP6"; };
  };

  system.stateVersion = "26.05";
}
