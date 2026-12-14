# Home Manager for izelnakri on the Fairphone 6+ (izels-fp6-plus): the Pi's, whole (home/pi4.nix:
# zsh with vim's keys, nvim, herdr, git + gh, fzf, direnv, bat, the `sd` scripts, Claude Code,
# gpg-agent), minus what the phone's own shell already does:
#   - ironbar, the Pi's top bar: Phosh has its own (it would draw over Phosh's)
#   (mako, the Pi's notifications, stays: only hyprland.lua starts it; Phosh shows its own)
# Under `sos-session hyprland` (a dock) the Pi's Hyprland config isn't used yet: Hyprland's own.
{ lib, pkgs, ... }:
{
  imports = [ ./pi4.nix ];

  # ironbar: kept (round 15), for the Pi's Hyprland on a dock (sos-session hyprland): only
  # hyprland-session.target and hyprland.lua start it, never Phosh's session. Was:
  # programs.ironbar.enable = lib.mkForce false;
  # xdg.configFile."systemd/user/ironbar.service".enable = lib.mkForce false;
  # pass/gpg's passphrase: a dialog on the touch screen (Phosh), the terminal over SSH (it falls
  # back by itself). Keys and ~/.password-store copied from the Pi (round 15). Was the Pi's:
  # pinentry.package = pkgs.pinentry-curses;
  # Claude Code reachable from claude.ai/code and the Claude app at any time (home/claude-code.nix).
  sos.claudeCode.remoteControl = { enable = true; name = "izels-fp6-plus"; };
  services.gpg-agent.pinentry.package = lib.mkForce pkgs.pinentry-gnome3;
  home.sessionVariables = {
    BROWSER = lib.mkForce "epiphany"; # (the Pi's: brave)
    TERMINAL = lib.mkForce "kgx"; # GNOME Console (the Pi's: alacritty)
  };
}
