# izels-pi4's unlock system (pi4.encryption.role = "unlock", modules/raspberry-pi/encryption.nix):
# the same configuration, minus everything that isn't needed to ask for the disk password. It
# keeps the hardware, the networks (hotspot, Wi-Fi, USB-C, Bluetooth), DisplayLink, the MHS
# dashboard and the keyboards; nothing that keeps state on the encrypted disk runs here.
{ lib, pkgs, ... }:
{
  pi4.rootFs = lib.mkForce "ext4"; # its own small partition
  home-manager.users = lib.mkForce { };
  programs.hyprland.enable = lib.mkForce false;
  xdg.portal.enable = lib.mkForce false;
  services.pipewire.enable = lib.mkForce false;
  # Tailscale: as izels-pi4, the main system's identity (modules/sos-unlock-tailscale.nix; round 13b).
  # Was: services.tailscale.enable = lib.mkForce false; # its node key lives on the main system
  systemd.services.tailscale-join.enable = false;
  # Smaller (its partition: 4 GiB): no phone mirroring, no nixpkgs source in the registry, one
  # font (the prompt's), no manuals, no nixos-rebuild (make pi4-encrypt installs it whole).
  android.enable = lib.mkForce false;
  nix.registry = lib.mkForce { };
  fonts.packages = lib.mkForce [ pkgs.dejavu_fonts ];
  fonts.enableDefaultPackages = lib.mkForce false;
  documentation.enable = lib.mkForce false;
  system.disableInstallerTools = lib.mkForce true;
  tailnetSites.enable = lib.mkForce false;
  services.ttyd.enable = lib.mkForce false;
  services.bitbox-bridge.enable = lib.mkForce false;
  programs.nix-ld.enable = lib.mkForce false;
  pi4.bootMenu.enable = lib.mkForce false;
  # (Bluetooth: open pairing here, any phone, any keyboard in pairing mode: encryption.nix's
  # unlock role sets it on every machine. Was set here: sos.bluetooth.access.openPairing = true;)
  sos = {
    desktop.alwaysOn = lib.mkForce false;
    streaming.sunshine.enable = lib.mkForce false;
    streaming.moonlight.enable = lib.mkForce false;
    gnome.enable = lib.mkForce false;
    stardust.enable = lib.mkForce false;
    xrGlasses.enable = lib.mkForce false;
    printing.enable = lib.mkForce false;
    phoneLink.enable = lib.mkForce false;
    sync.enable = lib.mkForce false;
    share.enable = lib.mkForce false;
    vnc.enable = lib.mkForce false;
    dashboardWeb.enable = lib.mkForce false;
    xremap.enable = lib.mkForce false;
    route.peers = lib.mkForce { };
  };
  # Its journal on its own small partition: 32 MB at most (it had grown to 328 MB of its 4 GiB;
  # the boots that matter are the last few).
  services.journald.settings.Journal.SystemMaxUse = "32M";
}
