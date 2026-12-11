# Home Manager for izelnakri on the Fairphone 6+ (izels-fp6-plus): the Pi's, whole (home/pi4.nix:
# zsh with vim's keys, nvim, herdr, git + gh, fzf, direnv, bat, the `sd` scripts, Claude Code,
# gpg-agent), minus what the phone's own shell already does:
#   - ironbar, the Pi's top bar: Phosh has its own (it would draw over Phosh's)
#   (mako, the Pi's notifications, stays: only hyprland.lua starts it; Phosh shows its own)
# Under `sos-session hyprland` (a dock) the Pi's Hyprland config isn't used yet: Hyprland's own.
{ lib, ... }:
{
  imports = [ ./pi4.nix ];

  programs.ironbar.enable = lib.mkForce false;
  # pi4.nix tunes ironbar's user service: with the bar off that left a unit with no ExecStart
  # (round 13: forcing it empty made Home Manager's activation fail in the phone's VM test). No
  # unit file at all instead.
  xdg.configFile."systemd/user/ironbar.service".enable = lib.mkForce false;
  home.sessionVariables = {
    BROWSER = lib.mkForce "epiphany"; # (the Pi's: brave)
    TERMINAL = lib.mkForce "kgx"; # GNOME Console (the Pi's: alacritty)
  };
}
