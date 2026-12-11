# Tailscale with joining by itself (moved out of hosts/izels-pi4/configuration.nix so the fast
# VM test, tests/pi4-services.nix, imports exactly this). See the README, "Stable SSH address".
{ config, lib, pkgs, ... }:
let
  # This host's name on the tailnet (izels-pi4, izels-fp6-plus). Its tag stays tag:izels-pi4: the one
  # the tailnet's policy already owns (a new tag needs adding to it first).
  name = config.networking.hostName;
in
{
  # Stable address on your tailnet, from any network (no LAN/mDNS needed): `mosh izelnakri@izels-pi4`
  # from every tailnet device. Joins by itself on first boot when `make pi4-flash` put a key on
  # the card (secrets/tailscale-authkey.age, decrypted onto the FAT partition at flash time:
  # never in git unencrypted, never in the Nix store or the image; images build the same with
  # or without it, forever), and deletes that key once joined; the membership itself lives in
  # /var/lib/tailscale, so it survives reboots. No key: `sudo tailscale up --hostname=izels-pi4`.
  # FOSS alternative later: point the same client at a self-hosted Headscale (--login-server).
  services.tailscale = {
    enable = true;
    openFirewall = true; # WireGuard UDP port, for direct (non-relayed) connections
  };
  # 26.11's tailscaled wants network-online.target, which makes every boot wait for a network
  # (NetworkManager-wait-online: 60 s without Wi-Fi). It doesn't need one: it connects when one
  # comes up. (pi4-services asserts nothing waits.)
  systemd.services.tailscaled = {
    wants = lib.mkForce [ ];
    after = lib.mkForce [ "NetworkManager.service" ];
    unitConfig.Wants = lib.mkForce [ ];
  };
  # Two kinds of key work (see README "Stable SSH address"):
  # - tskey-client-... (OAuth client secret, recommended): never expires. Joins tagged tag:izels-pi4,
  #   pre-approved, not ephemeral; tagged devices have no key expiry, so it stays joined.
  # - tskey-auth-... (auth key): expires after <= 90 days, which only matters for joining.
  # Joined: the key is deleted from the card. Not joined (no network yet...): kept, retried.
  systemd.services.tailscale-join = {
    description = "Join the tailnet with the key make pi4-flash put on the card, then delete it";
    # Not network-online.target: that pulls in NetworkManager-wait-online, which fails (a failed
    # unit) whenever there's no network yet. Without a network this just retries every 30 s.
    after = [ "tailscaled.service" "boot.mount" ];
    wants = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = "/boot/tailscale-authkey"; # no key: nothing to do, no failure
    path = [ config.services.tailscale.package pkgs.jq pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      Restart = "on-failure";
      RestartSec = 30;
    };
    script = ''
      key=$(tr -d '[:space:]' < /boot/tailscale-authkey)
      state() { tailscale status --json --peers=false 2>/dev/null | jq -r '.BackendState // empty'; }
      for _ in $(seq 60); do [ -n "$(state)" ] && break; sleep 1; done # tailscaled ready
      # Only a node without an identity logs in. One carried over from the previous card
      # (make pi4-flash keeps /var/lib/tailscale) just reconnects: logging in again with the
      # key could register a second device.
      if [ "$(state)" = NeedsLogin ] || [ "$(state)" = NeedsMachineAuth ]; then
        case "$key" in
          tskey-client-*)
            tailscale up --timeout=120s --hostname=${name} --advertise-tags=tag:izels-pi4 \
              --auth-key "$key?ephemeral=false&preauthorized=true" ;;
          *)
            tailscale up --timeout=120s --hostname=${name} --auth-key "$key" ;;
        esac
      fi
      if [ "$(state)" != Running ]; then
        echo "not joined yet (network?): keeping the key, retrying in 30 s"
        exit 1
      fi
      rm -f /boot/tailscale-authkey
      sync
      echo "joined the tailnet as ${name}; deleted the one-time key from the card"
    '';
  };
}
