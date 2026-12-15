# Mobile data counted per billing cycle, with a warning and a limit (as Android's; GNOME has no
# data-usage panel): `sos-data-usage` (./data-usage.py). vnstat (router.nix) counts rmnet_ipa0,
# the link under every mobile bearer; a timer checks every 5 minutes, notifies in Phosh and, at the
# limit, takes the NetworkManager mobile connection down until the next cycle (calls and SMS go on).
#
# Check on the phone: `sos-data-usage` (this cycle), `vnstat -i rmnet_ipa0 -d` (per day),
# `journalctl -u sos-data-usage` (the timer's lines).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
  env = {
    SOS_VNSTAT = "${pkgs.vnstat}/bin/vnstat";
    SOS_NMCLI = "${pkgs.networkmanager}/bin/nmcli";
  };
  tool = pkgs.writeShellScriptBin "sos-data-usage" ''
    ${lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${v}\n") env)}
    exec ${pkgs.python3}/bin/python3 -I ${./data-usage.py} "$@"
  '';
in
{
  config = lib.mkIf (cfg.enable && cfg.modem) {
    environment.systemPackages = [ tool ];
    services.vnstat.enable = true;
    # vnstat only counts the interfaces in its database (AlwaysAddNewInterfaces is off): the
    # mobile one added once (it exists from boot: IPA, before any bearer).
    systemd.services.vnstat.serviceConfig.ExecStartPre = [
      "-${pkgs.vnstat}/bin/vnstat --add -i rmnet_ipa0 --force"
    ];
    systemd.services.sos-data-usage = {
      description = "Mobile data: the warning and the limit (sos-data-usage)";
      after = [ "vnstat.service" "NetworkManager.service" ];
      path = [ pkgs.systemd pkgs.libnotify ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${tool}/bin/sos-data-usage --check";
      };
    };
    systemd.timers.sos-data-usage = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "2min"; OnUnitActiveSec = "5min"; };
    };
  };
}
