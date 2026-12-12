# The boot menu (modules/raspberry-pi/sos-menu.bash) by itself, in a real terminal (script's pty,
# 24x80), no VM: seconds, not the 20 minutes of sos-unlock / pi4-boot-menu. Every key, a tap, the
# wheel, search, Ctrl+C, back, and the count (it waits its time, then starts the marked one).
#
#   make pi4-test T=sos-menu
{ pkgs }:
pkgs.runCommand "sos-menu-test" {
  nativeBuildInputs = with pkgs; [ bash util-linux coreutils gnugrep ];
} ''
  set -euo pipefail
  cat > harness.sh <<'EOF'
  stty rows ''${ROWS:-24} cols ''${COLS:-80}
  sleep "''${DELAY:-0}" # (EARLY: the keys arrive while this sleeps, the terminal still cooked)
  source ${../modules/raspberry-pi/sos-keypad.bash}
  source ${../modules/raspberry-pi/sos-menu.bash}
  menu_keypad=''${KEYPAD:-}
  menu_info=("one" "two" "three" "four" "five" "the usb stick")
  menu_back=''${BACK:-0}
  menu_ctrl_c=5
  rc=0
  sos_menu "Pick one" "''${COUNT:-30}" 0 alpha beta gamma delta epsilon "usb stick" || rc=$?
  echo "PICKED=$menu_picked RC=$rc AUTO=''${menu_auto:-0}"
  EOF
  n=0
  # run NAME WANT KEYS...: each KEYS argument typed once the menu is drawn, 0.3 s apart.
  run() {
    local name=$1 want=$2; shift 2
    n=$((n + 1)); rm -f out
    { if [ -z "''${EARLY:-}" ]; then until grep -q 'Pick one' out 2>/dev/null; do sleep 0.05; done; sleep 0.3; else sleep 0.3; fi
      for k in "$@"; do if [ "$k" = WAIT ]; then sleep 5; else printf "$k"; sleep 0.3; fi; done
      for _ in $(seq 1 300); do grep -q PICKED out 2>/dev/null && break; sleep 0.1; done; } \
      | timeout 40 script -qfec "bash harness.sh" out > /dev/null || true # (a menu that never ends: 40 s, then its frame below)
    got=$(grep -ao 'PICKED=[0-9]* RC=[0-9]* AUTO=[0-9]*' out | tail -1)
    case "$got" in
      *"$want"*) echo "ok   $name: $got" ;;
      *) echo "FAIL $name: want $want, got '$got'"; tail -c 2000 out | cat -v; exit 1 ;;
    esac
  }
  run "Enter: the first"            "PICKED=0 RC=0"  '\r'
  run "j, Enter"                    "PICKED=1 RC=0"  'j' '\r'
  run "j j k, Enter"                "PICKED=1 RC=0"  'j' 'j' 'k' '\r'
  run "Down arrow, Enter"           "PICKED=1 RC=0"  '\e[B' '\r'
  run "Ctrl+J Ctrl+J (down), Enter" "PICKED=2 RC=0"  '\n' '\n' '\r'
  run "Ctrl+J Ctrl+J Ctrl+K"        "PICKED=1 RC=0"  '\n' '\n' '\x0b' '\r'
  run "G: the last"                 "PICKED=5 RC=0"  'G' '\r'
  run "G g: the first"              "PICKED=0 RC=0"  'G' 'g' '\r'
  run "Ctrl+D then Ctrl+U"          "PICKED=0 RC=0"  '\x04' '\x15' '\r'
  run "j l: l starts"               "PICKED=1 RC=0"  'j' 'l'
  run "Space starts"                "PICKED=0 RC=0"  ' '
  run "its number: 3"               "PICKED=2 RC=0"  '3'
  run "search: /usb Enter"          "PICKED=5 RC=0"  '/' 'u' 's' 'b' '\r'
  run "search by a letter: us"      "PICKED=5 RC=0"  'u' 's' '\r'
  run "search, Esc clears, 3"       "PICKED=2 RC=0"  '/' 'x' '\e' '3'
  # (six items don't fit 24 rows: two cards of 5 rows, 6-10 and 11-15, then the ▼ page button,
  # 16-18; the ▲ one above them, rows 3-5, once there's something above)
  run "a tap on the second card"    "PICKED=1 RC=0"  '\e[<0;5;13M'
  # (Round 12: the bar of buttons at the bottom now on every screen, so the list is shorter: ▼ on
  # row 14, not 17. Was: '\e[<0;40;17M', and ▲ on row 4.)
  run "a tap on ▼: the next page"    "PICKED=2 RC=0"  '\e[<0;40;14M' '\r'
  run "▼ then ▲: back to the top"    "PICKED=0 RC=0"  '\e[<0;40;14M' '\e[<0;40;3M' '\r'
  # The bar: ▼ DOWN twice, then START (80x24: rows 19-21; ▼ DOWN columns 15-28, START 30-44).
  run "the bar: ▼ DOWN ▼ DOWN START" "PICKED=2 RC=0"  '\e[<0;20;20M' '\e[<0;20;20M' '\e[<0;36;20M'
  # A small phone (33x20): the bar's short labels on two rows, ▲ ▼ ↵ GO / first (rows 11-13;
  # ▼ columns 10-15, ↵ GO 17-25): every action reachable by a thumb.
  ROWS=20 COLS=33 run "phone 33x20: ▼ ▼ GO"   "PICKED=2 RC=0"  '\e[<0;12;12M' '\e[<0;12;12M' '\e[<0;20;12M'
  ROWS=12 COLS=30 run "phone 30x12: ▼ GO"     "PICKED=1 RC=0"  '\e[<0;11;9M' '\e[<0;18;9M'
  # A touch screen (menu_keypad): SEARCH opens the keypad; what's typed there filters the list.
  # (80x24: the bar's / SEARCH button on rows 19-21, columns 46-60.)
  KEYPAD=1 run "touch: SEARCH, the keypad: usb ⏎, Enter" "PICKED=5 RC=0"  '\e[<0;52;20M' 'u' 's' 'b' '\r' '\r'
  run "the wheel down, Enter"       "PICKED=1 RC=0"  '\e[<65;5;3M' '\r'
  run "Ctrl+C: power off, Enter"    "PICKED=5 RC=0"  '\x03' '\r'
  BACK=1 run "h: back"              "RC=1"           'h'
  # Typed before the menu is up (the terminal still cooked: Enter arrives as a line feed, which is
  # Ctrl+J, down, in the menu): Enter still starts. (Round 11: pi4-boot-menu's Down, Down, Enter
  # moved down three times, and the test waited for a reboot forever.)
  EARLY=1 DELAY=2 run "typed ahead: j Enter"            "PICKED=1 RC=0" 'j' '\r'
  EARLY=1 DELAY=2 run "typed ahead: Down Down Enter"    "PICKED=2 RC=0" '\e[B' '\e[B' '\r'

  # The count: untouched, the marked one, by itself, after its time (not sooner).
  s=$(date +%s%N)
  COUNT=3 run "the count: 3 s, then the marked one" "PICKED=0 RC=0 AUTO=1"
  e=$(( ($(date +%s%N) - s) / 1000000 ))
  [ "$e" -ge 2700 ] || { echo "FAIL the count ran out in $e ms, not 3 s"; exit 1; }
  echo "ok   the count took $e ms"
  # A key stops it: nothing starts by itself afterwards (WAIT: 5 s of silence, past the 2 s, then Enter).
  COUNT=2 run "a key stops the count" "PICKED=1 RC=0 AUTO=0" 'j' WAIT '\r'
  echo "$n menu checks passed"; touch $out
''
