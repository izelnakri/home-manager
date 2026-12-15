# Sleeping like a phone (modules/fairphone/sleep.nix) without a phone, in seconds: the real
# scripts, with stand-ins only for what they talk to (the kernel's wakeup counters as files;
# mmcli, logind's sessions and inhibitors, the screen's PowerSaveMode, systemctl, logger).
#
# sos-fp6-wake-reason (the sleep hook), on wakes seen on the phone on 2026-12-15:
#   - quiet: rtc + eventpoll + mmc0 + [timerfd]; the same with qcom-battmgr-bat (any resume's);
#   - for the user: the power key with the RTC; a VoLTE call (ipa); a charger (battmgr-usb);
#     nothing counted; and any wake with the measurement's switch (.off);
#   - "pre" clears a quiet mark left over.
# sos-fp6-quiet-wake (after a quiet wake):
#   - back to sleep: screen off, on battery, silent, no blocker (handle-power-key's block and
#     delay inhibitors don't count); on the charger with the check's on-battery switch;
#   - staying awake (mobile data and Bluetooth started again): screen on; no session; charger;
#     sound playing; a sleep blocker (named); a suspend refused (its reason logged);
#   - texts the modem kept: it waits while ModemManager still lists received ones.
# sos-fp6-call-guard (0.1 s looks, held after 0.5 s):
#   - VoLTE registered: no hold; VoLTE lost on 4G/5G only: no hold (no call can come);
#   - VoLTE lost with 2G/3G allowed: no hold before 0.5 s, held after, released when VoLTE is
#     back (the guard still running), held again, released with no network;
#   - a blip shorter than 0.5 s: never held.
#
#   nix build .#checks.aarch64-linux.fp6-quiet-wake
{ pkgs }:
pkgs.runCommand "fp6-quiet-wake-test" {
  nativeBuildInputs = with pkgs; [ bash coreutils gnugrep gawk jq procps ];
} ''
  set -euo pipefail
  T=$PWD; export T
  mkdir bin run
  fail() { echo "FAIL $*"; for f in log calls; do [ ! -s "$T/$f" ] || { echo "-- $f:"; cat "$T/$f"; }; done; exit 1; }

  cat > bin/logger <<'EOF'
  #!/bin/sh
  shift 2; echo "$*" >> "$T/log"
  EOF
  cat > bin/systemctl <<'EOF'
  #!/bin/sh
  echo "$*" >> "$T/calls"
  case "$1" in suspend) [ -z "''${REFUSE:-}" ] || { echo "$REFUSE" >&2; exit 1; } ;; esac
  exit 0
  EOF
  chmod +x bin/*
  export PATH=$T/bin:$PATH SOS_RUN=$T/run

  # ---- sos-fp6-wake-reason -------------------------------------------------------------------
  H=${../modules/fairphone/fp6-wake-reason.sh}
  mkdir wk; export SOS_WAKEUP=$T/wk
  i=0
  for n in c400000.spmi:pmic@0:rtc@6100 alarmtimer.0.auto '[timerfd]' eventpoll mmc0 \
      qcom-battmgr-bat qcom-battmgr-usb c400000.spmi:pmic@0:pon@1300:pwrkey 3f40000.ipa gpio-keys; do
    mkdir wk/wakeup$i; echo "$n" > wk/wakeup$i/name; echo 5 > wk/wakeup$i/event_count; i=$((i + 1))
  done
  bump() { for n in "$@"; do for w in wk/wakeup*; do [ "$(cat $w/name)" != "$n" ] || echo $(( $(cat $w/event_count) + 1 )) > $w/event_count; done; done; }
  # wake <name> <quiet: 1|0> <sources that fire...>
  wake() {
    name=$1 want=$2; shift 2
    rm -f log calls; touch calls
    bash $H pre; bump "$@"; bash $H post
    if [ -e run/sos-fp6-quiet-wake ]; then got=1; else got=0; fi
    [ "$got" = "$want" ] || fail "wake $name: quiet $got, wanted $want"
    k=$([ "$want" = 1 ] && echo quiet || echo user)
    [ "$(cat run/sos-fp6-wake.decided 2>/dev/null)" = "$k" ] || fail "wake $name: decided '$(cat run/sos-fp6-wake.decided 2>/dev/null)', wanted $k"
    if [ "$want" = 1 ]; then
      grep -q "^start --no-block sos-fp6-quiet-wake.service" calls || fail "wake $name: the quiet-wake service not started"
      grep -q "a timer: quiet wake" log || fail "wake $name: log"
    else
      ! grep -q quiet-wake calls || fail "wake $name: the quiet-wake service started"
    fi
    echo "ok: wake $name: quiet $got ($(cat log))"
  }
  wake "timer" 1 c400000.spmi:pmic@0:rtc@6100 eventpoll mmc0 '[timerfd]'
  wake "timer, battery status" 1 c400000.spmi:pmic@0:rtc@6100 eventpoll mmc0 qcom-battmgr-bat '[timerfd]'
  wake "timer, alarmtimer" 1 c400000.spmi:pmic@0:rtc@6100 alarmtimer.0.auto
  wake "power key (with the RTC)" 0 c400000.spmi:pmic@0:rtc@6100 c400000.spmi:pmic@0:pon@1300:pwrkey eventpoll
  wake "VoLTE call" 0 3f40000.ipa eventpoll
  wake "charger plugged in" 0 c400000.spmi:pmic@0:rtc@6100 qcom-battmgr-usb
  wake "volume key" 0 gpio-keys
  wake "machinery only (no RTC)" 0 eventpoll mmc0 '[timerfd]'
  wake "nothing counted" 0
  grep -q "woke by: nothing counted" log || fail "nothing counted: log"
  touch run/sos-fp6-quiet-wake.off
  wake "timer, measurement switch on" 0 c400000.spmi:pmic@0:rtc@6100 eventpoll
  rm run/sos-fp6-quiet-wake.off
  touch run/sos-fp6-quiet-wake run/sos-fp6-wake.decided; bash $H pre
  [ ! -e run/sos-fp6-quiet-wake ] || fail "pre: a quiet mark left over"
  [ ! -e run/sos-fp6-wake.decided ] || fail "pre: the last wake's kind left over"
  echo "ok: pre clears a quiet mark left over"

  # ---- sos-fp6-quiet-wake --------------------------------------------------------------------
  Q=${../modules/fairphone/fp6-quiet-wake.sh}
  mkdir -p ps/battery ps/usb snd/card0/pcm0p/sub0
  export SOS_POWER_SUPPLY=$T/ps SOS_ASOUND=$T/snd SOS_SETTLE=0 SOS_SOUND=3 SOS_SMS_TRIES=20
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  echo "$*" >> "$T/mmcli"
  n=$(cat "$T/kept" 2>/dev/null || echo 0)
  if [ "$n" -gt 0 ]; then echo "    /org/freedesktop/ModemManager1/SMS/$n (received)"; echo $((n - 1)) > "$T/kept"
  else echo "No sms messages were found"; fi
  EOF
  cat > bin/loginctl <<'EOF'
  #!/bin/sh
  [ -n "''${NOSESSION:-}" ] || echo "c2 1000 izel seat0 tty1 no -"
  EOF
  cat > bin/runuser <<'EOF'
  #!/bin/sh
  while [ "$1" != "--" ]; do shift; done; shift; exec "$@"
  EOF
  cat > bin/busctl <<'EOF'
  #!/bin/sh
  case "$*" in
    *PowerSaveMode*) echo "i $SCREEN" ;;
    *ListInhibitors*) printf '{"type":"a(ssssuu)","data":[[%s]]}\n' "$INHIBITORS" ;;
  esac
  EOF
  chmod +x bin/*
  delays='["sleep","NetworkManager","x","delay",0,1],["handle-power-key","izel","x","block",1000,2],["handle-power-key:handle-suspend-key:handle-hibernate-key","izel","x","block",1000,3]'
  # after <name> <back to sleep: 1|0> [what the log must say]
  after() {
    rm -f log calls mmcli; touch calls run/sos-fp6-quiet-wake; echo quiet > run/sos-fp6-wake.decided
    s0=$(date +%s.%N); bash $Q; took=$(awk -v a="$(date +%s.%N)" -v b="$s0" 'BEGIN { print a - b }')
    [ ! -e run/sos-fp6-quiet-wake ] || fail "after $1: the quiet mark kept"
    s=$(grep -c "^suspend" calls || true); b=$(grep -c "sos-fp6-data-back.service sos-fp6-bt-back.service" calls || true)
    if [ "$2" = 1 ]; then
      [ "$s" = 1 ] && [ "$b" = 0 ] && grep -q "quiet wake: back to sleep" log || fail "after $1: wanted back to sleep (suspend $s, data back $b)"
      [ "$(cat run/sos-fp6-wake.decided)" = quiet ] || fail "after $1: the wake's kind changed"
    else
      [ "$s" = 0 ] || [ -n "''${REFUSE:-}" ] || fail "after $1: suspended"
      [ "$b" = 1 ] && grep -q "staying awake" log || fail "after $1: wanted staying awake, data back (suspend $s, data back $b)"
      [ "$(cat run/sos-fp6-wake.decided)" = awake ] || fail "after $1: data and Bluetooth would see '$(cat run/sos-fp6-wake.decided)', wanted awake"
    fi
    [ -z "''${3:-}" ] || grep -qF "$3" log || fail "after $1: the log lacks '$3'"
    echo "ok: after $1 ($(cat log); $took s)"
  }
  base() { SCREEN=3; INHIBITORS=$delays; echo 0 > ps/battery/online; echo 0 > ps/usb/online
           echo "state: SETUP" > snd/card0/pcm0p/sub0/status; rm -f run/sos-fp6-quiet-wake.as-on-battery kept; }
  export SCREEN INHIBITORS
  base; after "screen off, battery, silent" 1
  awk -v t="$took" 'BEGIN { exit !(t < 3) }' || fail "no texts: took $took s (the 3 s text sound wait, with no text)"
  base; SCREEN=0; after "screen on" 0 "screen power: 0"
  base; NOSESSION=1 after "no session (screen unknown)" 0 "screen power: unknown"
  base; echo 1 > ps/usb/online; after "on the charger" 0 "charger: 1"
  base; echo 1 > ps/usb/online; touch run/sos-fp6-quiet-wake.as-on-battery; after "charger, check's on-battery switch" 1
  base; echo "state: RUNNING" > snd/card0/pcm0p/sub0/status; after "sound playing" 0 "playing: 1"
  base; INHIBITORS="$delays,"'["sleep","sos-fp6-call-guard","x","block",0,9]'; after "a sleep blocker" 0 "sleep blocked by: sos-fp6-call-guard"
  base; INHIBITORS="$delays,"'["shutdown:sleep","updater","x","block",0,9]'; after "a blocker of sleep among others" 0 "sleep blocked by: updater"
  base; INHIBITORS='["sleep","phosh","x","delay",1000,4]'; after "delay inhibitors only" 1
  base; REFUSE="Action suspend already in progress" after "a suspend refused" 0 "suspend refused: Action suspend already in progress"
  base; echo 3 > kept; after "texts the modem kept" 1
  awk -v t="$took" 'BEGIN { exit !(t >= 3) }' || fail "texts kept: took $took s, no wait for the text's sound"
  [ "$(grep -c messaging-list-sms mmcli)" -ge 4 ] || fail "texts kept: asked ModemManager $(grep -c . mmcli) times, wanted >= 4"
  echo "ok: texts kept: waited for ModemManager ($(grep -c . mmcli) looks)"

  # ---- sos-fp6-call-guard --------------------------------------------------------------------
  G=${../modules/fairphone/fp6-call-guard.sh}
  cat > bin/busctl <<'EOF'
  #!/bin/sh
  case "$*" in *GetStatus*) printf '{"type":"a{sv}","data":[{"registered":{"type":"b","data":%s}}]}\n' "$(cat "$T/volte")" ;; esac
  EOF
  # (Waits count the guard's looks, not seconds: a busy builder makes each look slower.)
  cat > bin/mmcli <<'EOF'
  #!/bin/sh
  echo . >> "$T/looks"; cat "$T/modem"
  EOF
  # (systemd-inhibit's way: runs the command, ends when it ends; notes when the hold began)
  cat > bin/systemd-inhibit <<'EOF'
  #!/bin/sh
  while [ "''${1#--}" != "$1" ]; do shift; done
  date +%s.%N > "$T/held"; "$@"; rm -f "$T/held"
  EOF
  chmod +x bin/*
  modem() { printf 'modem.generic.state                  : %s\nmodem.generic.current-modes                     : allowed: %s; preferred: 4g\n' "$1" "$2" > modem; }
  held() { [ -e held ] && echo 1 || echo 0; }
  looks() { if [ -e looks ]; then wc -l < looks; else echo 0; fi; }
  # wait_looks <n>: the guard has looked n more times (at most 60 s)
  wait_looks() { w=$(( $(looks) + $1 )); for _ in $(seq 1200); do [ "$(looks)" -ge $w ] && return 0; sleep 0.05; done; fail "guard: stuck ($(looks) looks)"; }
  # wait_held <0|1> (at most 60 s)
  wait_held() { for _ in $(seq 1200); do [ "$(held)" = "$1" ] && return 0; sleep 0.05; done; return 1; }
  expect() { [ "$(held)" = "$2" ] || fail "guard $1: held $(held), wanted $2"; kill -0 $g || fail "guard $1: the guard ended"; echo "ok: guard $1: held $2"; }
  AFTER=3
  rm -f log held looks; echo true > volte; modem connected "2g, 3g, 4g, 5g"
  SOS_GUARD_POLL=0.05 SOS_GUARD_AFTER=$AFTER bash $G & g=$!
  trap 'kill $g 2>/dev/null; pkill -f "sleep infinity" || true' EXIT
  wait_looks 3; expect "VoLTE registered" 0
  echo false > volte; modem connected "4g, 5g"
  t=$(date +%s.%N); wait_looks 3
  while awk -v a="$(date +%s.%N)" -v b="$t" -v x=$AFTER 'BEGIN { exit !(a - b < x + 1) }'; do sleep 0.1; done
  wait_looks 2; expect "VoLTE lost, 4G/5G only (past $AFTER s)" 0
  modem connected "2g, 3g, 4g, 5g"; lost=$(date +%s.%N)
  wait_looks 2; [ "$(held)" = 1 ] && ! awk -v a="$(cat held)" -v b="$lost" -v x=$AFTER 'BEGIN { exit !(a - b < x) }' || expect "VoLTE lost with 2G/3G, before $AFTER s" 0
  wait_held 1 || fail "guard: never held with VoLTE lost and 2G/3G allowed"
  awk -v a="$(cat held)" -v b="$lost" -v x=$AFTER 'BEGIN { exit !(a - b >= x) }' || fail "guard: held after $(awk -v a="$(cat held)" -v b="$lost" 'BEGIN { print a - b }') s, before $AFTER s"
  expect "VoLTE lost with 2G/3G, from $AFTER s on" 1
  echo true > volte
  wait_held 0 || fail "guard: still held with VoLTE back"
  expect "VoLTE back" 0
  grep -q "sleep allowed" log || fail "guard: no 'sleep allowed'"
  ! pgrep -f "sleep infinity" >/dev/null || fail "guard: a hold left behind"
  echo false > volte; wait_held 1 || fail "guard: not held again"; expect "lost again" 1
  modem disabled "2g, 3g, 4g, 5g"; wait_held 0 || fail "guard: still held with no network"; expect "no network" 0
  modem connected "2g, 3g, 4g, 5g"; echo true > volte; wait_looks 2
  echo false > volte; wait_looks 2; echo true > volte; wait_looks 3
  expect "a blip shorter than $AFTER s" 0
  [ "$(grep -c "staying awake" log)" = 2 ] || fail "guard: $(grep -c "staying awake" log) holds logged, wanted 2"
  echo "all passed" > $out
''
