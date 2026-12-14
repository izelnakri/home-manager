# sos-fp6-timezone (modules/fairphone/fp6-timezone.py) without a phone, in seconds: the real script,
# the real mobile-broadband-provider-info and tzdata, and stand-ins for the two programs it asks
# (mmcli: the network's operator code; timedatectl: the zone, kept in a file, and what was set):
#   - home (Turkey, 286 02) on Europe/Istanbul: kept;
#   - Spain (214 07) from Istanbul: Europe/Madrid (its first of three, not the Canaries);
#   - Spain on Atlantic/Canary already: kept (a zone of the country);
#   - Portugal, Germany: Lisbon, Berlin;
#   - the US (29 zones): kept, and the log says to choose in Settings;
#   - no network: kept; timedatectl refusing: logged, no crash;
#   - running on (every 0.2 s): a reason to keep is logged once, not every look;
#   - the check of the check: a zone.tab with the Canaries first gives Atlantic/Canary, so the
#     order the test relies on is the file's, and the scenes see a wrong pick.
#
#   nix build .#checks.aarch64-linux.fp6-timezone
{ pkgs }:
pkgs.runCommand "fp6-timezone-test" { nativeBuildInputs = [ pkgs.python3Minimal ]; } ''
  set -euo pipefail
  mkdir bin
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  [ -n "$CODE" ] && echo "modem.3gpp.operator-code           : $CODE" || echo "modem.3gpp.operator-code           : --"
  EOF
  cat > bin/timedatectl <<'EOF'
  #!/bin/sh
  case "$1" in
    show) cat "$ZONE_FILE" ;;
    set-timezone) [ -z "''${REFUSE:-}" ] || { echo "Access denied" >&2; exit 1; }
                  echo "$2" > "$ZONE_FILE"; echo "$2" >> "$SET_LOG" ;;
  esac
  EOF
  chmod +x bin/*
  export MMCLI=$PWD/bin/mmcli TIMEDATECTL=$PWD/bin/timedatectl ZONE_FILE=$PWD/zone SET_LOG=$PWD/set.log
  export MBPI=${pkgs.mobile-broadband-provider-info}/share/mobile-broadband-provider-info/serviceproviders.xml
  export ZONETAB=${pkgs.tzdata}/share/zoneinfo/zone.tab
  S=${../modules/fairphone/fp6-timezone.py}

  # scene <name> <operator code> <zone now> <zone wanted after> [what the log must say]
  scene() {
    echo "$3" > zone; : > set.log
    said=$(CODE=$2 python3 -I $S --once)
    got=$(cat zone)
    [ "$got" = "$4" ] || { echo "FAIL $1: $got, wanted $4 ($said)"; exit 1; }
    [ -z "''${5:-}" ] || echo "$said" | grep -q "$5" || { echo "FAIL $1: the log: $said"; exit 1; }
    echo "ok: $1: $got  ($said)"
  }
  scene "home" 28602 Europe/Istanbul Europe/Istanbul
  scene "Spain from Istanbul" 21407 Europe/Istanbul Europe/Madrid "time zone Europe/Madrid: the network is in ES"
  scene "Spain on the Canaries" 21401 Atlantic/Canary Atlantic/Canary
  scene "Portugal" 26801 Europe/Madrid Europe/Lisbon
  scene "Germany" 26202 Europe/Lisbon Europe/Berlin
  scene "the US" 310260 Europe/Berlin Europe/Berlin "choose yours in Settings"
  scene "no network" "" Europe/Berlin Europe/Berlin
  REFUSE=1 scene "timedatectl refusing" 21407 Europe/Istanbul Europe/Istanbul "not set: Access denied"
  [ ! -s set.log ] || { echo "FAIL: a set recorded while refused"; exit 1; }

  # Running on: the US's reason once in looks every 0.2 s for ~6 s (the start parses the providers
  # file: ~2.3 s on the Pi).
  echo Europe/Berlin > zone
  CODE=310260 POLL=0.2 timeout 6 python3 -I $S > loop.log || true
  n=$(grep -c "choose yours" loop.log || true)
  [ "$(grep -c . loop.log || true)" -ge 1 ] || { echo "FAIL: no look in 6 s"; exit 1; }
  [ "$n" = 1 ] || { echo "FAIL: the reason logged $n times"; cat loop.log; exit 1; }
  echo "ok: running on, the reason once"

  # The check of the check: the Canaries first in zone.tab -> the pick follows the file.
  awk -F'\t' '$3 == "Atlantic/Canary" { print }' $ZONETAB > zt
  grep -v "Atlantic/Canary" $ZONETAB >> zt
  echo Europe/Istanbul > zone
  CODE=21407 ZONETAB=$PWD/zt python3 -I $S --once >/dev/null
  [ "$(cat zone)" = Atlantic/Canary ] || { echo "FAIL: the check of the check: $(cat zone)"; exit 1; }
  echo "ok: the check of the check: a zone.tab with the Canaries first picks them"
  touch $out
''
