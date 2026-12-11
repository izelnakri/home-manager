# The Pi's passwords, in one place:
#
#   sos.password           "testing"    login, sudo, root's console, the lock screen, VNC/noVNC, the
#                                       web terminal, Sunshine's web UI, (once encrypted) the disk
#   sos.hotspot.password   "izelnakri"  its own Wi-Fi network (remote.nix; WPA2 needs 8+ characters)
#
# Change one here, `nixos-rebuild switch`, and it changes everywhere: users are declarative
# (users.mutableUsers = false), so `passwd` is not the way any more (its change would be undone at
# the next switch). Both are public in this repo, like before; what keeps the Pi yours is that
# password logins are only accepted from your own links (remote.nix: Tailscale, its hotspot,
# Bluetooth) and SSH keys everywhere else.
#
# Later, secret instead of public: an age file (ragenix, as the omnibook does) holding the hash,
# decrypted on the Pi at activation with its SSH host key: hashedPasswordFile = the decrypted path.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos;
  # The Pi's desktop user (sos.desktop.user); hosts without that module (the Fairphone): izelnakri.
  user = config.sos.desktop.user or "izelnakri";
  # SHA-512 crypt with a fixed salt: the same hash on every build (no rebuild churn).
  hash = pkgs.runCommand "sos-password-hash" { nativeBuildInputs = [ pkgs.mkpasswd ]; } ''
    printf '%s' ${lib.escapeShellArg cfg.password} | mkpasswd --stdin -m sha-512 -S Pi4nasSaltFixed1 > $out
  '';
in
{
  options.sos.password = lib.mkOption {
    type = lib.types.str;
    default = "testing";
    description = "The one password of the Pi: login, sudo, root, lock screen, VNC, Sunshine, disk.";
  };

  config = {
    users.mutableUsers = false;
    users.users.${user}.hashedPasswordFile = "${hash}"; # (was: users.users.${cfg.desktop.user})
    # Root too, so the console's emergency shell is usable (an empty one gave "System error").
    # mkForce: the image's installer profile sets an empty one.
    users.users.root.hashedPasswordFile = lib.mkForce "${hash}";
    users.users.root.hashedPassword = lib.mkForce null;
    users.users.root.initialHashedPassword = lib.mkForce null;
  };
}
