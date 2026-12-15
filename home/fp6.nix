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
  # Device identities (IMEI, ICCID, IMSI) kept out of anything shown or sent on: Claude Code here
  # pipes modem and imsd output through these (the Pi's session did it in its ssh wrapper).
  #   some-command | sos-mask       sos-masked some-command args...   (exit code kept)
  home.packages = [
    (pkgs.writeShellScriptBin "sos-mask" ''
      exec ${pkgs.gnused}/bin/sed -u -E 's/(urn:gsma:imei:)[0-9A-Fa-f-]+/\1<imei>/g; s/(^|[^0-9])[0-9]{8}-[0-9]{6}-[0-9]{1,2}([^0-9]|$)/\1<imei>\2/g; s/(^|[^0-9A-Za-z])[0-9]{14,20}([^0-9A-Za-z]|$)/\1<id>\2/g; s/((imei|imeisv|equipment id|esn|meid|iccid|imsi)[^0-9]{0,6})[0-9A-Fa-f]{8,}/\1<id>/Ig'
    '')
    (pkgs.writeShellScriptBin "sos-masked" ''
      set -o pipefail
      { "$@" 2>&1 1>&3 3>&- | sos-mask >&2; } 3>&1 1>&2 | sos-mask
    '')
  ];
  services.gpg-agent.pinentry.package = lib.mkForce pkgs.pinentry-gnome3;
  # The on-screen keyboard (Stevia) in terminals (Console, any app asking for a terminal): its
  # shortcut bar gets the arrow keys, Esc and Tab, first (shell history, editors, menus), then
  # Stevia's own defaults. Swipe the bar sideways for the rest. Elsewhere: hold the space bar and
  # slide to move the cursor.
  # The screen lights for a new text and an incoming call, as on any phone (Phosh's default: only
  # critical notifications). A timer's wake leaves it off (modules/fairphone/sleep.nix).
  dconf.settings."mobi/phosh/shell" = {
    wakeup-screen-triggers = [ "urgency" "category" ];
    wakeup-screen-categories = [ "im.received" "call.incoming" "call.unanswered" ];
  };
  dconf.settings."mobi/phosh/osk/terminal".shortcuts = [
    "Up" "Down" "Left" "Right" "Escape" "Tab"
    "<ctrl>" "<alt>" "<ctrl>r" "Home" "End" "<ctrl>w" "<alt>b" "<alt>f"
    "<ctrl>v" "<ctrl>c" "<ctrl><shift>v" "<ctrl><shift>c" "Menu"
  ];
  home.sessionVariables = {
    BROWSER = lib.mkForce "epiphany"; # (the Pi's: brave)
    TERMINAL = lib.mkForce "kgx"; # GNOME Console (the Pi's: alacritty)
  };
}
