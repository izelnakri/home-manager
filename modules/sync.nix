# One folder, ~/Sync, the same on all your devices (Syncthing): nothing else is synced, so it
# takes only as much space as what you put in it.
#
#   sos.sync.enable = true;
#
# Pair once: `sos-sync pair omnibook` (over SSH, each machine adds the other); the phone: install
# Syncthing-Fork (F-Droid), scan `sos-sync qr`, then `sos-sync accept` here. Then any change in
# ~/Sync shows up on the others within seconds, whenever they're on the same network or
# Tailscale. `sos-sync` shows the status; http://127.0.0.1:8384 is Syncthing's own page.
#
# Data plan: a metered connection (phone tethering, a mobile hotspot: NetworkManager's metered
# flag) pauses it, and it resumes by itself on Wi-Fi/Ethernet. On the phone: Syncthing-Fork →
# Settings → Run conditions → Wi-Fi only. No relays (no third-party servers carrying the data):
# devices connect directly or over Tailscale, by name (sos-route: the fastest link).
#
# Security: TLS with both devices' keys (nothing connects unpaired); the web page is on
# 127.0.0.1 only; ports 22000 (TCP/UDP) + 21027 (UDP, finding devices on the network).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.sync;
  home = config.users.users.${cfg.user}.home;
  sos-sync = pkgs.writeShellScriptBin "sos-sync" ''
    export PATH=${lib.makeBinPath (with pkgs; [ curl jq gnused gawk coreutils qrencode systemd openssh ])}:$PATH
    export SOS_SYNC_HOME=${config.services.syncthing.configDir} SOS_SYNC_FOLDER=${home}/Sync
    exec ${pkgs.bash}/bin/bash ${./sync.sh} "$@"
  '';
in {
  options.sos.sync = {
    enable = lib.mkEnableOption "~/Sync on all your devices (Syncthing)";
    user = lib.mkOption { type = lib.types.str; default = "izelnakri"; description = "Whose ~/Sync."; };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ sos-sync ];
    services.syncthing = {
      enable = true;
      inherit (cfg) user;
      dataDir = home;
      # (group and configDir: the module's defaults, ~/.config/syncthing: a machine that already ran
      # Syncthing keeps its identity, devices and folders, e.g. the Omnibook's phone + Camera folders.)
      openDefaultPorts = true;
      # Devices + ~/Sync are added at run time (sos-sync pair/accept) and kept by Syncthing: the module
      # mustn't delete them on every start (devices/folders declared in Nix still apply).
      overrideDevices = false;
      overrideFolders = false;
      settings.options = {
        relaysEnabled = false; # direct or over Tailscale only
        urAccepted = -1; # no usage reports
      };
    };
    systemd.services.syncthing.serviceConfig.ExecStartPost = "-${lib.getExe sos-sync} init"; # ~/Sync + metered check
    # Its start-up scan in the background, not against the desktop and the screen.
    systemd.services.syncthing.serviceConfig.Nice = 10;
    systemd.services.syncthing.serviceConfig.CPUWeight = 20;
    systemd.services.syncthing.serviceConfig.IOWeight = 20;
    # Every network change: paused on metered connections, running otherwise.
    networking.networkmanager.dispatcherScripts = [ {
      source = pkgs.writeShellScript "sos-sync-metered" ''
        case "$2" in up | down | connectivity-change) ${lib.getExe sos-sync} network ;; esac
      '';
    } ];
  };
}
