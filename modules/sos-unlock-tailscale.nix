# Tailscale in the unlock phase (round 13b), as the machine itself: izels-pi4 / izels-fp6-plus
# reachable on the tailnet before the disk is open (ssh -p 2222 unlock@izels-pi4), whenever
# there's internet. One identity: the main system's Tailscale state (/var/lib/tailscale) is kept
# copied onto the unlock partition, the unlock system runs tailscaled with it, and the hand-over
# brings it back if the unlock system's copy changed (a renewed key). Only one of the two ever runs.
# (Was, briefly: a node of its own, "<host>-unlock", joined by hand. You chose one identity.)
#
# No internet: tailscaled waits in the background; nothing waits for it (the prompt, the menu and
# the hand-over never do), so the machine stays usable over the screen, USB, Bluetooth, its hotspot.
#
# The cost: the machine's tailnet key is on the unencrypted unlock partition. Whoever has the device
# in hand can copy it and act as this machine on your tailnet (until you remove it in the admin
# console), even with the disk locked. Lost device: remove it there.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.unlockTailscale;
in
{
  options.sos.unlockTailscale = {
    enable = lib.mkEnableOption "Tailscale in the unlock phase, as this machine";
    isUnlock = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "This is the unlock system (it runs tailscaled); else the main system (it keeps the copy).";
    };
    partition = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The main system: the unlock system's partition (its root), where the copy goes.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    (lib.mkIf cfg.isUnlock {
      services.tailscale.enable = true;
      # Never waited for: it connects when a network comes up (as tailscale-join.nix does).
      systemd.services.tailscaled = {
        wants = lib.mkForce [ ];
        after = lib.mkForce [ "NetworkManager.service" ];
        unitConfig.Wants = lib.mkForce [ ];
        # The main system's copy here, else nothing to run as.
        unitConfig.ConditionPathExists = "/var/lib/tailscale/tailscaled.state";
      };
      networking.firewall.trustedInterfaces = [ "tailscale0" ];
    })
    (lib.mkIf (!cfg.isUnlock && cfg.partition != null) {
      # The main system's Tailscale state onto the unlock partition: at start, and whenever it changes.
      systemd.services.sos-unlock-tailscale = {
        description = "This machine's Tailscale identity for the unlock system";
        wantedBy = [ "multi-user.target" ];
        after = [ "tailscaled.service" ];
        path = with pkgs; [ coreutils util-linux diffutils ];
        serviceConfig.Type = "oneshot";
        script = ''
          src=/var/lib/tailscale/tailscaled.state
          part=${cfg.partition}
          [ -s "$src" ] && [ -b "$part" ] || { echo "nothing to copy (no state, or no $part)"; exit 0; }
          mnt=/run/sos-unlock-tailscale
          mkdir -p "$mnt"
          mount -o noatime "$part" "$mnt" || { echo "$part: not mountable (no unlock system on it)"; exit 0; }
          trap 'umount "$mnt"; rmdir "$mnt"' EXIT
          [ -d "$mnt/nix/store" ] || { echo "$part: no unlock system on it"; exit 0; }
          dst=$mnt/var/lib/tailscale
          install -d -m 700 "$dst"
          cmp -s "$src" "$dst/tailscaled.state" || { install -m 600 "$src" "$dst/tailscaled.state"; echo "copied"; }
        '';
      };
      systemd.paths.sos-unlock-tailscale = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = "/var/lib/tailscale/tailscaled.state";
      };
    })
  ]);
}
