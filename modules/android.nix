# Android devices on a NixOS machine (the Pi, the Fairphone 6+ later, any ARM/x86 host):
#   scrcpy            show + control a USB-connected phone/headset in a window (Hyprland, VNC,
#                     so also in the VITURE/Quest through AVNC); audio follows on Android 11+
#   scrcpy --turn-screen-off --stay-awake      phone screen dark, stays on while mirrored
#   scrcpy --tcpip                              then unplug: keeps mirroring over Wi-Fi
#   adb devices / adb install / adb push        (android-tools)
# On the device: Developer options → USB debugging, then accept "Allow USB debugging" once.
#
# Access without root: one generic rule for the ADB interface every Android device exposes
# (USB class ff, subclass 42, protocol 01), so no per-vendor list (Fairphone, Samsung, Meta
# Quest ...): group adbusers, plus the user at the machine's own seat (uaccess).
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.android;
  cross = pkgs.stdenv.buildPlatform != pkgs.stdenv.hostPlatform;
  # Cross builds (the Pi's x86-built images): the binary cache's native aarch64 builds, like
  # home/pi4.nix does for nvim; built on the device itself these are the same packages.
  cached = if cross then inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system} else pkgs;
in
{
  # Was (programs.adb and android-udev-rules are gone from nixpkgs; replaced below):
  # programs.adb.enable = true;
  # services.udev.packages = [
  #  pkgs.android-udev-rules
  # ];

  options.android.enable = lib.mkEnableOption "adb + scrcpy for USB-connected Android devices" // { default = true; };
  options.android.users = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ "izelnakri" ];
    description = "Users who may use adb/scrcpy with USB-connected Android devices.";
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cached.android-tools cached.scrcpy ];
    users.groups.adbusers = { };
    users.users = lib.genAttrs cfg.users (_: { extraGroups = [ "adbusers" ]; });
    services.udev.extraRules = ''
      SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{ID_USB_INTERFACES}=="*:ff4201:*", MODE="0660", GROUP="adbusers", TAG+="uaccess"
    '';
  };
}
