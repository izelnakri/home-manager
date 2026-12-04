# GNOME as a second desktop: a boot menu entry next to each Hyprland one ("NixOS - Configuration
# 42-gnome", see the README's "Boot menu"). Switching to it from a running Hyprland doesn't work:
# Hyprland keeps the screen, so GDM's login never shows.
# GDM's login screen instead of the auto-locked Hyprland session; the GNOME shell, Settings,
# Files and a terminal, none of GNOME's other apps (they cost SD card space and memory).
#
# Native builds only (izels-pi4, built on the Pi: cache.nixos.org has GNOME prebuilt for ARM).
# Cross-compiled from the laptop (izels-pi4-cross, its image), GNOME would be hundreds of extra
# compiles, so those leave it out; the Pi's next own rebuild adds it.
{ config, lib, pkgs, ... }:
let
  native = pkgs.stdenv.buildPlatform == pkgs.stdenv.hostPlatform;
  breezy = pkgs.callPackage ../../pkgs/breezy-desktop.nix { };
in
{
  options.pi4.gnome.enable = lib.mkEnableOption "GNOME as an alternative desktop (a boot menu entry)";

  config = lib.mkIf (config.pi4.gnome.enable && native) {
    specialisation.gnome.configuration = {
      system.nixos.tags = [ "gnome" ];
      pi4.desktop.alwaysOn = lib.mkForce false; # GDM logs you in, not tty1's autologin
      services.displayManager.gdm.enable = true;
      # GDM starts with graphical.target; the host forces multi-user (mkForce = priority 50).
      systemd.defaultUnit = lib.mkOverride 49 "graphical.target";
      services.desktopManager.gnome.enable = true;
      services.gnome.core-apps.enable = false; # GNOME's own app set (Maps, Weather, Music, ...)
      # Background services the Pi pays for and you'd hardly use: the file indexer (reads all of
      # ~ again and again: CPU and SD card), the first-login wizard, file and media sharing,
      # remote desktop (wayvnc/Sunshine do that), printer colour profiles.
      services.gnome.localsearch.enable = false;
      services.gnome.tinysparql.enable = false;
      services.gnome.gnome-initial-setup.enable = false;
      services.gnome.gnome-user-share.enable = false;
      services.gnome.rygel.enable = false;
      services.gnome.gnome-remote-desktop.enable = false;
      services.gnome.gnome-browser-connector.enable = false;
      services.colord.enable = false;
      environment.gnome.excludePackages = [ pkgs.gnome-tour pkgs.gnome-user-docs ];
      environment.systemPackages = with pkgs; [ nautilus gnome-console gnome-text-editor ]
        ++ lib.optional config.pi4.xrGlasses.enable breezy;

      # Breezy Desktop (pkgs/breezy-desktop.nix, in the list above): with the XR glasses on, this desktop and extra
      # virtual screens float in front of you and stay put as you turn your head. The extension is
      # on from the first login; set it up in the "Breezy Desktop" app. Ctrl+Super+\ turns the
      # effect on/off, Ctrl+Super+Space recenters. Breezy drives the glasses through its own build
      # of the head-tracking driver (the xr-driver user service, modules/raspberry-pi/xr-glasses.nix).
      pi4.xrGlasses.package = breezy.xrDriver;
      programs.dconf.profiles.user.databases = lib.mkIf config.pi4.xrGlasses.enable [{
        settings."org/gnome/shell".enabled-extensions = [ breezy.uuid ];
      }];
    };
  };
}
