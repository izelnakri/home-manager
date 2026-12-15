# izels-fp6-plus's unlock system (modules/fairphone/unlock.nix, role "unlock"): the phone's hardware,
# SSH over the USB cable, Wi-Fi, and the disk password prompt; nothing else. On Android's old
# `super` partition, unencrypted (so: no secrets here but the Wi-Fi networks copied from the main
# system, and SSH's host key). Built with the main system (flake.nix), from the same kernel.
{ lib, pkgs, ... }:
{
  imports = [
    ../../modules/fairphone/fp6.nix
    ../../modules/fairphone/usb-net.nix # ssh -p 2222 unlock@172.16.42.1 over the cable
    ../../modules/fairphone/unlock.nix
    ../../modules/fairphone/sensors.nix # the ADSP boots here (6 s in), so its sensor hub reads its registry from here
    ../../modules/fairphone/audio.nix # the speakers (the card is made in the unlock system: its topology here too)
    # The main system's ways in, before the disk is open (round 13b: the Pi's unlock system had
    # them, this one only the cable): its hotspot, Bluetooth (open pairing: any phone, a keyboard),
    # sharing; the Wi-Fi networks come from the main system (sos-unlock-wifi).
    ../../modules/fairphone/net.nix
  ];
  sos.fp6.enable = true;
  sos.fp6.unlock.role = "unlock";

  networking.hostName = "izels-fp6-plus";
  networking.networkmanager.enable = true; # (the main system's saved Wi-Fi networks: sos-unlock-wifi)
  networking.firewall.enable = true;
  networking.nftables.enable = true; # (as the main system: this kernel's firewall is nf_tables)
  services.avahi = { enable = true; nssmdns4 = true; settings.publish = { disable-publishing = false; publish-addresses = true; }; };
  time.timeZone = "UTC";
  i18n.defaultLocale = "en_US.UTF-8";
  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  users.mutableUsers = false;
  users.users.izelnakri = { isNormalUser = true; extraGroups = [ "wheel" ]; openssh.authorizedKeys.keys = import ../../modules/ssh-keys.nix; };
  security.sudo.wheelNeedsPassword = false; # (no password on this system: only a key gets in)

  # The power button: a press does nothing here (a pocket would power it off), a long press powers off.
  services.logind.settings.Login = { HandlePowerKey = "ignore"; HandlePowerKeyLongPress = "poweroff"; };
  # A font for the prompt; nothing else of a desktop.
  fonts.packages = [ pkgs.dejavu_fonts ];
  fonts.enableDefaultPackages = false;
  documentation.enable = false;

  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "firmware-fairphone-fp6" ];
  system.stateVersion = "26.05";
  # Pairing open here, as on the Pi's unlock system (encryption.nix): nobody has a desktop to accept.
  sos.bluetooth.access.openPairing = true;
}
