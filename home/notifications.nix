# Desktop notifications: mako (Wayland notification daemon) + notify-send, one config for every
# machine (static/.config/mako/config, coloured from the shared palette: ./colors.nix).
# Shared by the omnibook (users/izelnakri/default.nix; started by static/.config/hypr/start.sh)
# and the Pi (home/pi4.nix; started by hosts/izels-pi4/files/hyprland.lua).
#   notify-send "title" "body"      send one          makoctl dismiss / restore   hide / bring back
{ config, pkgs, ... }:
let
  replaceColorReferences = import ../modules/functions/replace-color-references.nix;
in
{
  imports = [ ./colors.nix ];

  home.packages = [ pkgs.mako pkgs.libnotify ];

  xdg.configFile."mako/config".text = replaceColorReferences
    (builtins.readFile ../static/.config/mako/config)
    config.colorScheme.palette;
}
