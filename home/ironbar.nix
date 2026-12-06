{ config, lib, pkgs, inputs, ... }:
# The top bar (ironbar), shared by the omnibook and the Pi: config, style and widget scripts are
# static/.config/ironbar (config.corn, style.css, scripts/*.sh), the same files on both.
# Started from the compositor: the omnibook's start.sh / the Pi's hyprland.lua
# (`systemctl --user restart ironbar.service`).
{
  imports = [ inputs.ironbar.homeManagerModules.default ];

  programs.ironbar = {
    enable = true;
    # systemd = true; # probably remove
    config = ""; # config.corn below, not the module's generated config.json
    # style = "";
    # Set explicitly (non-deprecated `stdenv.hostPlatform.system`) so the module's
    # default value — `self.packages.${pkgs.hostPlatform.system}.default` in
    # ironbar/flake.nix:147 — is never evaluated; that default reads the deprecated
    # `pkgs.hostPlatform` alias and prints an evaluation warning on every rebuild.
    # The Pi overrides it with nixpkgs' (prebuilt for aarch64; home/pi4.nix).
    package = lib.mkDefault inputs.ironbar.packages.${pkgs.stdenv.hostPlatform.system}.default;
    # package = inputs.ironbar; # NOTE: does this point to master branch(?)
    # features = [];
  };

  xdg.configFile."ironbar".source = ../static/.config/ironbar;
  # Below everything else for the CPU (its widget scripts inherit it): a build or a VM gets the
  # cores first, the bar just refreshes a little later. (It took a whole core of the Pi.)
  systemd.user.services.ironbar.Service.Nice = 10;

  # What the widgets and their clicks run (scripts/*.sh, config.corn):
  home.packages = with pkgs; [
    # jq (battery.sh, low battery only): the omnibook has programs.jq; the Pi has no battery
    vnstat # network.sh: live traffic (`vnstat -tr`, no daemon needed)
    acpi # battery.sh: time left
    wl-clipboard # click the window title: copy it
    htop # click memory/cpu
    # click bluetooth/network: bluetui, wifui (each machine lists them, the Pi's prebuilt)
  ];
  # The power button: lock (hyprlock), logout, reboot, shutdown...
  programs.wlogout.enable = true;
  xdg.configFile."wlogout".source = ../static/.config/wlogout;
}
