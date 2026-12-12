# The touch keypad (modules/raspberry-pi/sos-keypad.bash) by itself, in a real terminal (script's
# pty), no VM: seconds. Typed keys, taps on its drawn keys (where it says each one is), the shift
# and the other layers, a touchscreen's bounce, "show", and phone-sized screens.
#
#   make pi4-test T=sos-keypad
{ pkgs }:
pkgs.runCommand "sos-keypad-test" {
  nativeBuildInputs = with pkgs; [ bash util-linux coreutils gnugrep gawk ];
} ''
  set -euo pipefail
  cat > harness.sh <<'EOF'
  stty rows ''${ROWS:-24} cols ''${COLS:-80}
  source ${../modules/raspberry-pi/sos-keypad.bash}
  keypad_zones=$PWD/zones
  sos_keypad "izels-fp6-plus is encrypted" "or over SSH: ssh -p 2222 unlock@172.16.42.1"
  echo "VALUE=[$keypad_value]"
  EOF
  # run NAME WANT ACTIONS...: each action once the keypad is drawn, 0.3 s apart. An action is
  # typed as is, or "tap:KEY" (a tap in the middle of KEY's zone, from the frame just drawn), or
  # "tap2:KEY" (two taps on it 10 ms apart: a bouncing touchscreen).
  run() {
    local name=$1 want=$2; shift 2
    rm -f out zones
    { until [ -s zones ]; do sleep 0.05; done; sleep 0.3
      for a in "$@"; do
        case $a in
          tap:*|tap2:*)
            k=''${a#*:}
            read -r y0 y1 x0 x1 _ < <(awk -v k="$k" '$5 == k { print; exit }' zones)
            [ -n "''${y0:-}" ] || { echo "no key '$k' on the screen" >&2; cat zones >&2; }
            p=$(printf '\e[<0;%d;%dM' $(( (x0 + x1) / 2 )) $(( (y0 + y1) / 2 )))
            printf '%s' "$p"; [ "''${a%%:*}" != tap2 ] || { sleep 0.01; printf '%s' "$p"; } ;;
          *) printf "$a" ;;
        esac
        sleep 0.3
      done
      for _ in $(seq 1 100); do grep -q VALUE= out 2>/dev/null && break; sleep 0.1; done; } \
      | timeout 30 script -qfec "bash harness.sh" out > /dev/null || true
    got=$(grep -ao 'VALUE=\[[^]]*\]' out | tail -1)
    if [ "$got" = "VALUE=[$want]" ]; then echo "ok   $name: $got"
    else echo "FAIL $name: want VALUE=[$want], got '$got'"; tail -c 1500 out | cat -v; exit 1; fi
  }
  run "typed, Enter"                     "hunter2"  'hunter2' '\r'
  run "Backspace"                        "ab"       'abX' '\x7f' '\r'
  run "Ctrl+U clears"                    "d"        'abc' '\x15' 'd' '\r'
  run "a line feed is Enter too"         "x"        'x' '\n'
  run "taps: q w, ⏎"                     "qw"       tap:q tap:w tap:⏎
  run "⇧ once: one capital"              "Qw"       tap:⇧ tap:q tap:w tap:⏎
  run "⇧ twice: all capitals"            "QW"       tap:⇧ tap:⇧ tap:q tap:w tap:⏎
  run "123, #+=, abc"                    "1[a"      tap:123 tap:1 tap:'#+=' tap:'[' tap:abc tap:a tap:⏎
  run "⌫ and space"                      "a b"      tap:a tap:space tap:b tap:c tap:⌫ tap:⏎
  run "a bounce is one tap"              "a"        tap2:a tap:⏎
  run "two real taps are two"            "aa"       tap:a tap:a tap:⏎
  run "taps and keys together"           "zQ9"      'z' tap:⇧ tap:q '9' '\r'
  ROWS=40 COLS=33 run "phone 33x40"      "pin"      tap:p tap:i tap:n tap:⏎
  ROWS=14 COLS=30 run "tiny 30x14"       "ok"       tap:o tap:k tap:⏎

  # Hidden unless "show": the text appears on the screen only after a tap on it.
  run "hidden" "zq9zq" 'zq9zq' '\r'
  [ "$(grep -ao 'zq9zq' out | wc -l)" = 1 ] || { echo "FAIL the password was on the screen"; exit 1; }
  echo "ok   hidden: only dots on the screen"
  run "show" "zq9zq" 'zq9zq' tap:show '\r'
  [ "$(grep -ao 'zq9zq' out | wc -l)" -gt 1 ] || { echo "FAIL show didn't show it"; exit 1; }
  echo "ok   show: the text on the screen"
  # Every key fits the screen and none overlaps another (80x24, and a phone's 33x40).
  for size in "24 80" "40 33"; do
    read -r R C <<<"$size"
    ROWS=$R COLS=$C run "zones $C x $R" "" '\r'
    awk -v R="$R" -v C="$C" '
      { if ($1 < 1 || $2 > R || $3 < 1 || $4 > C || $1 > $2 || $3 > $4) { print "off the screen: " $0; bad = 1 }
        y0[NR] = $1; y1[NR] = $2; x0[NR] = $3; x1[NR] = $4 }
      END { for (i = 1; i <= NR; i++) for (j = i + 1; j <= NR; j++)
              if (y0[i] <= y1[j] && y0[j] <= y1[i] && x0[i] <= x1[j] && x0[j] <= x1[i]) { print "overlap: " i " " j; bad = 1 }
            exit bad }' zones || { echo "FAIL zones at $C x $R"; cat zones; exit 1; }
    echo "ok   zones at $C x $R: $(wc -l < zones) keys, on the screen, no overlap"
  done
  touch $out
''
