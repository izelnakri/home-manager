# sos_keypad: a password typed on a touch screen (the keyboard drawn in the terminal, tapped) or
# on any keyboard, in the boot menu's look. The Fairphone's unlock prompt (modules/fairphone/
# unlock.nix) asks with it on its screen; over SSH it works the same (Termux: taps or keys).
# Inlined into each script (writeShellApplication: shellcheck sees it there).
#
# Why not an on-screen keyboard program: the screen's kiosk (cage) has no layer-shell for one,
# and unl0kr's (round 13b) doubled taps, had no way to see what was typed, and its theme wasn't
# ours. Drawn here, every key is a button as big as the screen allows, a tap is one character
# (only the press counts, a second press of the same key within 80 ms is the touchscreen
# bouncing), and the field shows a dot per character, the count, and the text on "show".
#
#   Touch and mouse (SGR mouse reporting; foot turns taps into clicks): the keys. ⇧ once: the
#     next letter capital; twice: all capitals (⇪); again: small. 123 / #+= / abc: the other
#     keys. ⌫ deletes, "show" shows what's typed (and "hide"), ⏎ (or GO) is Enter.
#   Keyboard: any character types; Backspace deletes; Ctrl+U or Ctrl+W clears; Enter enters.
#     Ctrl+C clears too (a prompt that waits for a password has nothing else to stop).
#   Sized to the terminal, again whenever it changes: the keys at the bottom (a thumb's reach),
#   each row stretched to the width, as tall as the rows allow (1-5 lines each).
#
# sos_keypad TITLE [NOTE...]
#   NOTE: lines under the title (dim), e.g. where else to type the password.
#   In (optional): keypad_status   a line above the field (a wrong password: say so), orange
#                  keypad_zones    a file: every key's zone written there at each frame
#                                  ("<y0> <y1> <x0> <x1> <key>"; the tests tap from it)
#   Out: keypad_value. Returns 0 (entered).
sos_keypad() {
  local title=$1; shift
  local notes=("$@")
  local LC_ALL=C.UTF-8 # (lengths in characters: ●, ⇧, ⌫, ⏎ are one column each)
  local e=$'\e'
  # Parrots of Paradise (static/parrots-of-paradise.yaml), as sos_menu draws it.
  local c_bg="${e}[48;2;0;14;20m" c_card="${e}[48;2;12;36;30m" c_btn="${e}[48;2;16;48;43m" c_lit="${e}[48;2;125;175;156m" c_go="${e}[48;2;58;157;75m"
  local c_mod="${e}[48;2;28;62;56m"
  local f_bright="${e}[38;2;245;249;245m" f_muted="${e}[38;2;94;110;94m" f_dark="${e}[38;2;0;14;20m"
  local f_cyan="${e}[38;2;125;175;156m" f_yellow="${e}[38;2;255;213;128m" f_orange="${e}[38;2;239;170;50m"
  local c_b="${e}[1m" c_off="${e}[0m$c_bg${e}[38;2;214;227;198m"
  local layer=abc show=0 val="" lit="" lit_until=0 last_key="" last_t=0
  local rows cols buf c s seq b x y i j t kh gap top avail used wsum wk x0 lab fg bg key
  local zy0=() zy1=() zx0=() zx1=() zk=()
  keypad_value=""
  # The keys of each layer, a row per line, keys split on spaces ("space" and "show" are words).
  local L_abc=$'q w e r t y u i o p\na s d f g h j k l\n⇧ z x c v b n m ⌫\n123 show space ⏎'
  local L_sym1=$'1 2 3 4 5 6 7 8 9 0\n@ # $ % & * - + ( )\n#+= ! " \' : ; / ? ⌫\nabc show space ⏎'
  local L_sym2=$'[ ] { } < > ^ ~ | \\\n_ = ` € £ ¥ . , ° §\n123 . , ? ! \' ⌫\nabc show space ⏎'
  # (hundredths of a second since boot: the lit key's time, a bounce's)
  now() { local u; if read -r u _ < /proc/uptime 2>/dev/null; then REPLY=$((10#${u/./})); else REPLY=$((SECONDS * 100)); fi; }
  # A key's share of its row's width.
  weight() { case $1 in space) REPLY=4 ;; ⏎) REPLY=2 ;; ⇧|⌫|123|abc|'#+='|show) REPLY=3 ;; *) REPLY=2 ;; esac; }
  # The label a key shows (in this layer and state).
  label() {
    case $1 in
      ⇧) case $layer in ABC) REPLY="⇧" ;; CAPS) REPLY="⇪" ;; *) REPLY="⇧" ;; esac ;;
      show) if [ "$show" = 1 ]; then REPLY="hide"; else REPLY="show"; fi ;;
      space) REPLY="space" ;;
      ⏎) if [ "$cols" -ge 40 ]; then REPLY="⏎ GO"; else REPLY="⏎"; fi ;;
      *) if [ "$layer" = ABC ] || [ "$layer" = CAPS ]; then REPLY=${1^^}; else REPLY=$1; fi ;;
    esac
  }
  draw() {
    local size; size=$(stty size 2>/dev/null) || size="24 80"
    read -r rows cols <<<"$size"; [ "${rows:-0}" -gt 0 ] || rows=24; [ "${cols:-0}" -gt 0 ] || cols=80
    local lines; case $layer in sym1) lines=$L_sym1 ;; sym2) lines=$L_sym2 ;; *) lines=$L_abc ;; esac
    local krows=(); mapfile -t krows <<<"$lines"
    # The top: title, notes, status, the field and its count. The rest: the keys (at most 5 lines each).
    top=$(( 4 + ${#notes[@]} + 4 ))
    avail=$(( rows - top - 1 )); [ "$avail" -ge 4 ] || avail=4
    kh=$(( avail / 4 )); [ "$kh" -le 5 ] || kh=5; [ "$kh" -ge 1 ] || kh=1
    gap=0; [ "$kh" -lt 3 ] || gap=1 # (a row of ground between rows of keys, when they're tall enough)
    buf="${e}[?2026h${c_off}${e}[2J"
    # Blanks by slicing one long run of them: no subshell per key (a frame was ~0.5 s on the Pi).
    local sp="                                                                                "
    while [ "${#sp}" -lt "$cols" ]; do sp+=$sp; done
    zy0=() zy1=() zx0=() zx1=() zk=()
    # The title, centred, in the menu's ▓▒░ frame.
    t="▓▒░ $title ░▒▓"; [ "${#t}" -le "$cols" ] || t=$title
    buf+="${e}[2;$(( (cols - ${#t}) / 2 + 1 ))H${c_b}${f_yellow}${t:0:$cols}${c_off}"
    y=3
    for s in "${notes[@]}"; do
      [ "${#s}" -le "$cols" ] || s=${s:0:$cols}
      buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${f_muted}${s}${c_off}"; y=$((y + 1))
    done
    y=$((y + 1))
    if [ -n "${keypad_status:-}" ]; then
      s=${keypad_status:0:$cols}; buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${c_b}${f_orange}${s}${c_off}"
    fi
    y=$((y + 1))
    # The field: a card the width of the screen (less a margin), a dot per character or the text.
    local fw=$(( cols - 4 )); [ "$fw" -ge 8 ] || fw=$cols
    local fx=$(( (cols - fw) / 2 + 1 )) shown
    if [ -z "$val" ]; then shown="Disk password"; fg=$f_muted
    elif [ "$show" = 1 ]; then shown=$val; fg=$f_bright
    else shown=${val//?/●}; fg=$f_cyan; fi
    [ "${#shown}" -le $((fw - 2)) ] || shown="…${shown: -$((fw - 3))}"
    buf+="${e}[$y;${fx}H${c_card}${sp:0:$fw}${e}[$y;$((fx + 1))H${c_b}${fg}${shown}${c_off}"
    y=$((y + 1))
    s="${#val} characters"; [ "${#val}" != 1 ] || s="1 character"; [ -n "$val" ] || s="tap the keys, or type"
    buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${f_muted}${s}${c_off}"
    # The keys, from the bottom up: row r on lines y0..y0+kh-1.
    now; t=$REPLY
    for ((i = 0; i < ${#krows[@]}; i++)); do
      local ks=(); read -ra ks <<<"${krows[$i]}"
      local y0=$(( rows - (${#krows[@]} - i) * (kh + gap) + 1 + gap ))
      [ "$y0" -gt $((y + 1)) ] || y0=$((y + 2 + i * (kh + gap)))
      wsum=0; for key in "${ks[@]}"; do weight "$key"; wsum=$((wsum + REPLY)); done
      used=0 x0=1
      for ((j = 0; j < ${#ks[@]}; j++)); do
        key=${ks[$j]}; weight "$key"; used=$((used + REPLY))
        local x1=$(( used * cols / wsum )); [ "$j" -lt $(( ${#ks[@]} - 1 )) ] || x1=$cols
        wk=$(( x1 - x0 + 1 )); local inner=$(( wk - 1 )); [ "$inner" -ge 1 ] || inner=$wk # (a column of ground between keys)
        label "$key"; lab=$REPLY
        case $key in
          ⏎) bg=$c_go fg=$f_dark ;;
          ⇧) if [ "$layer" = ABC ] || [ "$layer" = CAPS ]; then bg=$c_lit fg=$f_dark; else bg=$c_mod fg=$f_bright; fi ;;
          ⌫|123|abc|'#+='|show|space) bg=$c_mod fg=$f_bright ;;
          *) bg=$c_btn fg=$f_bright ;;
        esac
        if [ "$key" = "$lit" ] && [ "$t" -lt "$lit_until" ]; then bg=$c_lit fg=$f_dark; fi
        [ "${#lab}" -le "$inner" ] || lab=${lab:0:$inner}
        local r
        for ((r = 0; r < kh; r++)); do
          buf+="${e}[$((y0 + r));${x0}H${bg}${sp:0:$inner}"
        done
        buf+="${e}[$((y0 + kh / 2));$(( x0 + (inner - ${#lab}) / 2 ))H${bg}${c_b}${fg}${lab}${c_off}"
        local y1=$((y0 + kh - 1 + gap)); [ "$y1" -le "$rows" ] || y1=$rows # (its zone: the key and the gap below it)
        zy0+=("$y0") zy1+=("$y1") zx0+=("$x0") zx1+=("$x1") zk+=("$key")
        x0=$((x1 + 1))
      done
    done
    buf+="${e}[?2026l"
    printf '%s' "$buf"
    if [ -n "${keypad_zones:-}" ]; then
      for i in "${!zk[@]}"; do printf '%s %s %s %s %s\n' "${zy0[$i]}" "${zy1[$i]}" "${zx0[$i]}" "${zx1[$i]}" "${zk[$i]}"; done > "$keypad_zones.new"
      mv -f "$keypad_zones.new" "$keypad_zones" # (whole: a reader never sees it half written)
    fi
  }
  # What a key does.
  press() {
    case $1 in
      ⏎) return 0 ;;
      ⌫) val=${val%?} ;;
      ⇧) case $layer in abc) layer=ABC ;; ABC) layer=CAPS ;; *) layer=abc ;; esac ;;
      123) layer=sym1 ;;
      '#+=') layer=sym2 ;;
      abc) layer=abc ;;
      show) show=$((1 - show)) ;;
      space) val+=" " ;;
      *) if [ "$layer" = ABC ]; then val+=${1^^}; layer=abc; elif [ "$layer" = CAPS ]; then val+=${1^^}; else val+=$1; fi ;;
    esac
    return 1
  }
  local saved; saved=$(stty -g 2>/dev/null || true)
  stty -echo -icanon -isig 2>/dev/null || true
  # The other screen, no cursor, taps as clicks (press and release, SGR coordinates).
  printf '%s' "${e}[?1049h${e}[?25l${e}[?1000h${e}[?1006h"
  local rc=1
  while [ "$rc" != 0 ]; do
    draw
    # Read: a lit key goes dark after 0.2 s; otherwise a redraw every second (the size may change).
    now; if [ "$REPLY" -lt "$lit_until" ]; then t=0.2; else t=1; fi
    IFS= read -rsn1 -t "$t" c || { [ -z "$c" ] && continue; }
    case $c in
      "$e")
        seq=""; IFS= read -rsn1 -t 0.05 c || true
        if [ "$c" = "[" ]; then
          while IFS= read -rsn1 -t 0.05 c; do seq+=$c; case $c in [@-~]) break ;; esac; done
        fi
        # A tap (a press; not its release, not a drag): which key is there.
        if [[ $seq =~ ^\<([0-9]+)\;([0-9]+)\;([0-9]+)M$ ]]; then
          b=${BASH_REMATCH[1]} x=${BASH_REMATCH[2]} y=${BASH_REMATCH[3]}
          [ $((b & 35)) = 0 ] || continue # (left button or a touch; not motion, not the wheel)
          key=""
          for i in "${!zk[@]}"; do
            if [ "$y" -ge "${zy0[$i]}" ] && [ "$y" -le "${zy1[$i]}" ] && [ "$x" -ge "${zx0[$i]}" ] && [ "$x" -le "${zx1[$i]}" ]; then key=${zk[$i]}; break; fi
          done
          [ -n "$key" ] || continue
          now
          if [ "$key" = "$last_key" ] && [ $((REPLY - last_t)) -lt 8 ]; then continue; fi # (a bounce)
          last_key=$key last_t=$REPLY lit=$key lit_until=$((REPLY + 20))
          if press "$key"; then rc=0; fi
        fi ;;
      ""|$'\r') rc=0 ;;
      $'\x7f'|$'\b') val=${val%?} ;;
      $'\x15'|$'\x17'|$'\x03') val="" ;;
      *) [[ $c == [[:cntrl:]] ]] || val+=$c ;;
    esac
  done
  printf '%s' "${e}[?1006l${e}[?1000l${e}[?25h${e}[?1049l${e}[0m"
  [ -z "$saved" ] || stty "$saved" 2>/dev/null || true
  keypad_value=$val
  return 0
}
