# Your keyboard + mouse and your audio across your machines, each over the fastest link
# (pi4-route: USB-C cable, then hotspot / Bluetooth / Wi-Fi, then Tailscale).
#
#   pi4.share = { enable = true; peers.omnibook = "left"; };   (where that machine's screen is)
#
# Once per pair of machines: `pi4-share pair omnibook` (over SSH: each side trusts the other's key).
# Then `pi4-share` (status + menu), or directly:
#   pi4-share input on omnibook   move the pointer off this screen's left edge: keyboard + mouse
#                                 now drive the Omnibook (back: move back, or the release keys
#                                 Ctrl+Shift+Super+Alt). Both ways: the Omnibook runs it too.
#   pi4-share audio to omnibook   this machine's sound on the Omnibook's speakers (~80 ms)
#   pi4-share audio off           back here
# Input on/off is remembered across reboots; audio isn't (it starts here).
#
# Keyboard + mouse: lan-mouse ≥ 0.11 (UDP 4242): encrypted (DTLS), and only paired keys are
# accepted, so it's fine on any network. When pi4-route switches links, a path unit moves
# lan-mouse to the new address. Audio: ROC (PipeWire, UDP 10001-10003, low latency with loss
# repair) is NOT encrypted, so it only goes over the cable or Tailscale, and only those can
# reach the receiver. Bluetooth networking (~1-2 Mbit/s) is too slow for audio (~1.4 Mbit/s raw):
# pair Bluetooth headphones directly instead.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.share;
  # 0.11 brought encryption + key pairing; NixOS 26.05 has 0.10 (plain text): unstable's there.
  lan-mouse = if lib.versionAtLeast pkgs.lan-mouse.version "0.11" then pkgs.lan-mouse else pkgs.unstable.lan-mouse;
  peerList = lib.concatStringsSep " " (lib.mapAttrsToList (n: side: "${n}:${side}") cfg.peers);
  pi4-share = pkgs.writeShellScriptBin "pi4-share" ''
    export PATH=${lib.makeBinPath (with pkgs; [ lan-mouse openssl coreutils gawk gnugrep pulseaudio
      config.services.tailscale.package openssh ])}:/run/current-system/sw/bin:$PATH
    export PI4_SHARE_PEERS=${lib.escapeShellArg peerList}
    exec ${pkgs.bash}/bin/bash ${./pi4-share.sh} "$@"
  '';
  # Each peer as a lan-mouse client, added to its config once (lan-mouse rewrites the file itself:
  # pairing keys, on/off).
  seed = pkgs.writeShellScript "lan-mouse-seed" ''
    f=''${XDG_CONFIG_HOME:-$HOME/.config}/lan-mouse/config.toml
    mkdir -p "''${f%/*}"; [ -e "$f" ] || echo "port = 4242" > "$f"
    ${lib.concatStrings (lib.mapAttrsToList (n: side: ''
      grep -q '^hostname = "${n}"' "$f" || printf '\n[[clients]]\nposition = "${side}"\nhostname = "${n}"\nactivate_on_startup = false\n' >> "$f"
    '') cfg.peers)}
  '';
  roc = "10001:10003";
in {
  options.pi4.share = {
    enable = lib.mkEnableOption "keyboard + mouse and audio sharing with your other machines (pi4-share)";
    user = lib.mkOption { type = lib.types.str; default = "izelnakri"; description = "Whose desktop."; };
    peers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.enum [ "left" "right" "top" "bottom" ]);
      default = { };
      description = "Machines to share with, by name, and where their screen is from this one.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ lan-mouse pi4-share ];
    networking.firewall.allowedUDPPorts = [ 4242 ]; # lan-mouse: encrypted, paired keys only
    # ROC audio: from the cable's network (reverse-path filtering: only a real cable can use those
    # addresses) or Tailscale. Never from Wi-Fi: it isn't encrypted.
    networking.firewall.extraCommands = lib.mkIf (!config.networking.nftables.enable) ''
      iptables -I nixos-fw -s 10.45.0.0/24 -p udp --dport ${roc} -j nixos-fw-accept
      iptables -I nixos-fw -i tailscale0 -p udp --dport ${roc} -j nixos-fw-accept
    '';
    networking.firewall.extraInputRules = lib.mkIf config.networking.nftables.enable ''
      ip saddr 10.45.0.0/24 udp dport 10001-10003 accept
      iifname "tailscale0" udp dport 10001-10003 accept
    '';

    systemd.user.services.lan-mouse = {
      description = "lan-mouse: keyboard + mouse across machines (pi4-share)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      # Needs the desktop (WAYLAND_DISPLAY): until it's up this exits and retries, like wayvnc.
      startLimitIntervalSec = 0;
      serviceConfig = {
        ExecStartPre = seed;
        ExecStart = "${lib.getExe lan-mouse} daemon";
        ExecStartPost = "-${pkgs.bash}/bin/bash -c 'sleep 2; ${lib.getExe pi4-share} refresh'";
        Restart = "always";
        RestartSec = 5;
      };
    };
    # pi4-route changed a peer's link: lan-mouse follows.
    systemd.user.paths.pi4-share-follow = lib.mkIf (cfg.peers != { }) {
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      pathConfig.PathChanged = map (n: "/run/pi4-route/${n}") (lib.attrNames cfg.peers);
    };
    systemd.user.services.pi4-share-follow = {
      description = "lan-mouse onto each peer's current link";
      serviceConfig = { Type = "oneshot"; ExecStart = "-${lib.getExe pi4-share} refresh"; };
    };
  };
}
