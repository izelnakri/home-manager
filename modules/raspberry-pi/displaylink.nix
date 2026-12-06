# DisplayLink USB docks/adapters on the Pi (extra screens besides HDMI): evdi kernel module +
# DisplayLinkManager (dlm.service), via nixos/modules/hardware/video/displaylink.nix.
#
#   sos.displaylink.enable = true;
#
# Off by default only because of build cost: evdi needs the kernel's `dev` output, i.e. one full
# cross rebuild of the kernel, which in turn needs a cross rustc (the kernel is built with Rust
# support). After that one-time build it's cached like everything else.
{ config, lib, inputs, ... }:
let
  cfg = config.sos.displaylink;
in
{
  imports = [ ../displaylink-sandbox.nix ];
  options.sos.displaylink.enable = lib.mkEnableOption "DisplayLink (evdi + DisplayLinkManager) on the Pi";

  config = lib.mkIf cfg.enable {
    # DisplayLinkManager unprivileged and without network (../displaylink-sandbox.nix). The Pi never
    # suspends, so nothing needs its /tmp pipes from outside.
    sos.displaylink.sandbox = lib.mkDefault true;

    # mkAfter: must come after the flake-wide overlay-unstable, which maps displaylink to
    # nixpkgs-unstable (cross-building that would need a second, unstable toolchain). The stable
    # definition supports aarch64-linux and shares this config's cross toolchain; since 26.11 it
    # is the 6.3 driver the omnibook uses (its zip already in the store; requireFile can't
    # download it).
    nixpkgs.overlays = lib.mkAfter [
      (final: prev: {
        # evdi: the NixOS module puts in the Pi kernel's.
        displaylink = prev.callPackage "${inputs.nixpkgs}/pkgs/by-name/di/displaylink/package.nix" { };
        # Before 26.11 (pkgs/os-specific/linux/displaylink, 6.2), with 6.3 put in:
        # displaylink = (prev.callPackage "${inputs.nixpkgs}/pkgs/os-specific/linux/displaylink" {
        #   inherit (final.linuxPackages) evdi;
        # }).overrideAttrs (_: {
        #   version = "6.3.0-48";
        #   src = prev.requireFile {
        #     name = "displaylink-630.zip";
        #     hash = "sha256-cmmFbHUnBgxRMhXOG1o2/vB02Oicq4m8qxPfNCrM4Jg=";
        #     url = "https://www.synaptics.com/products/displaylink-usb-graphics-software-ubuntu";
        #   };
        # });

        # evdi's postBuild also builds pyevdi (Python bindings nothing installs) by running
        # `python3 -m pybind11 --includes` at build time, which doesn't exist when cross-compiling
        # ("python3: command not found" → "Python.h: No such file"). Build only the kernel module
        # + libevdi, which is all DisplayLinkManager uses. The kernel itself stays the same.
        linuxPackages_latest = prev.linuxPackages_latest.extend (_: kprev: {
          evdi = kprev.evdi.overrideAttrs (old: {
            postBuild = "make library";
            buildInputs = lib.remove null (map (p: if lib.hasInfix "python3" (p.name or "") then null else p) old.buildInputs);
          });
        });
      })
    ];

    # The module keys off videoDrivers; no X server is enabled by this. Hyprland drives the evdi
    # DRM card directly (the tty1 launcher lists every card with connectors in AQ_DRM_DEVICES).
    services.xserver.videoDrivers = [ "displaylink" "modesetting" ];

    # One evdi card exists from boot, so Hyprland, started at login, already includes it; the
    # adapter attaches to it when plugged in. Same as the omnibook.
    boot.extraModprobeConfig = "options evdi initial_device_count=1";
  };
}
