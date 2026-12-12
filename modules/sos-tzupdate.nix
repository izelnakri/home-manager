# tzupdate, trusted only when it agrees with itself (round 14). It takes the first geolocation
# service that answers, and one of them now and then puts this connection in Asia/Shanghai: the
# Fairphone spent a night on China's time while six asks in a row from the same network said
# Europe/Istanbul. Three asks; the zone at least two of them name, else nothing changes.
# (Shared by the Pi and the Fairphone, which both follow wherever they are.)
{ config, lib, pkgs, ... }:
{
  config = lib.mkIf config.services.tzupdate.enable {
    # (Was NixOS's: timezone="$(tzupdate --print-only)", then set it, whatever came back.)
    systemd.services.tzupdate.script = lib.mkForce ''
      votes=""
      for _ in 1 2 3; do
        z=$(${lib.getExe config.services.tzupdate.package} --print-only 2>/dev/null || true)
        [ -n "$z" ] && votes="$votes$z"$'\n'
      done
      timezone=$(printf '%s' "$votes" | sort | uniq -c | sort -rn | ${pkgs.gawk}/bin/awk '$1 >= 2 { print $2; exit }')
      if [ -z "$timezone" ]; then
        echo "no zone two of three asks agree on ($(printf '%s' "$votes" | tr '\n' ' ')): unchanged"
      elif [ "$timezone" != "$(timedatectl show -p Timezone --value)" ]; then
        echo "Setting timezone to '$timezone'"
        timedatectl set-timezone "$timezone"
      fi
    '';
  };
}
