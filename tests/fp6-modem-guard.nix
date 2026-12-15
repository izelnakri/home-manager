# sos-fp6-modem-guard (modules/fairphone/fp6-modem-guard.sh) without a phone, in seconds: the real
# script, a remoteproc directory of files, and stand-ins for mmcli (lists the modem while a file says
# so) and systemctl (records each call; a ModemManager restart lists the modem again, as on the phone
# on 2026-12-14). Looks every 0.05 s, 3 misses:
#   - the modem listed: nothing restarted;
#   - lost while running: one restart, then imsd started again, then "the modem is back";
#   - lost and a restart doesn't help: restarted once per BACKOFF, not in a loop;
#   - lost while the modem's processor is offline (restarting, or off): nothing restarted;
#   - a blip shorter than 3 looks: nothing restarted;
#   - the check of the check: with the modem listed by a stand-in that lies (lists it whatever the
#     file says), the "lost" scene sees no restart and says so; the scenes notice a guard that does
#     nothing.
#
#   nix build .#checks.aarch64-linux.fp6-modem-guard
{ pkgs }:
pkgs.runCommand "fp6-modem-guard-test" { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep ]; } ''
  set -euo pipefail
  mkdir bin rp rp/remoteproc0 rp/remoteproc1
  echo adsp > rp/remoteproc0/name; echo running > rp/remoteproc0/state
  echo modem > rp/remoteproc1/name
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  if [ -n "''${LIAR:-}" ] || [ -e "$T/listed" ]; then
    echo "    /org/freedesktop/ModemManager1/Modem/0 [QUALCOMM INCORPORATED] 0"
  else
    echo "No modems were found"
  fi
  EOF
  cat > bin/systemctl <<'EOF'
  #!/bin/sh
  echo "$*" >> "$T/calls"
  [ "$*" = "restart ModemManager.service" ] && [ -z "''${STUBBORN:-}" ] && touch "$T/listed"
  exit 0
  EOF
  chmod +x bin/*
  export PATH=$PWD/bin:$PATH T=$PWD RPROC=$PWD/rp INTERVAL=0.05 MISSES=3
  S=${../modules/fairphone/fp6-modem-guard.sh}

  # scene <name> <modem state> <listed: 1|""> <seconds> <restarts wanted> [what the log must say]
  scene() {
    echo "$2" > rp/remoteproc1/state; rm -f listed calls; touch calls
    [ -z "$3" ] || touch listed
    timeout "$4" bash $S > log || true
    n=$(grep -c "^restart ModemManager" calls || true)
    [ "$n" = "$5" ] || { echo "FAIL $1: $n restarts, wanted $5"; cat log calls; exit 1; }
    [ -z "''${6:-}" ] || grep -q "$6" log || { echo "FAIL $1: the log:"; cat log; exit 1; }
    echo "ok: $1: $n restart(s)  ($(tr '\n' ' ' < log))"
  }
  scene "listed" running 1 1 0
  BACKOFF=300 scene "lost" running "" 1 1 "the modem is back"
  grep -q "^start --no-block imsd.service" calls || { echo "FAIL lost: imsd not started again"; exit 1; }
  [ "$(grep -n . calls | grep -m1 ModemManager | cut -d: -f1)" -lt "$(grep -n . calls | grep -m1 imsd | cut -d: -f1)" ] ||
    { echo "FAIL lost: imsd before ModemManager"; exit 1; }
  BACKOFF=300 STUBBORN=1 scene "lost for good, backoff 300 s" running "" 1.5 1 "still no modem"
  BACKOFF=1 STUBBORN=1 scene "lost for good, backoff 1 s" running "" 2.8 3
  BACKOFF=300 scene "modem offline" offline "" 1 0
  BACKOFF=300 scene "modem crashed (restarting)" crashed "" 1 0

  # A blip: unlisted for 2 looks, then listed (a stand-in that lists it from the 3rd look on).
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  c=$(cat "$T/looks" 2>/dev/null || echo 0); c=$((c + 1)); echo $c > "$T/looks"
  [ "$c" -ge 3 ] && echo "    /org/freedesktop/ModemManager1/Modem/0 [QUALCOMM INCORPORATED] 0" || echo "No modems were found"
  EOF
  rm -f looks; BACKOFF=300 scene "a blip (2 looks)" running "" 1 0

  # The check of the check: a liar mmcli; the "lost" scene must fail.
  cp bin/mmcli bin/mmcli.blip
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  echo "    /org/freedesktop/ModemManager1/Modem/0 [QUALCOMM INCORPORATED] 0"
  EOF
  if (BACKOFF=300 scene "lost (liar)" running "" 1 1 > neg.log 2>&1); then
    echo "FAIL: the check of the check passed; the scenes can't see a guard doing nothing"; exit 1
  fi
  grep -q "FAIL lost (liar): 0 restarts" neg.log || { echo "FAIL: the negative failed for another reason:"; cat neg.log; exit 1; }
  echo "ok: check of the check: $(head -1 neg.log)"
  touch $out
''
