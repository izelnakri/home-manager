# sos_keypad: text typed on a touch screen (a keyboard drawn in the terminal, tapped) or on any
# keyboard: the disk password at the Fairphone's unlock prompt (modules/fairphone/unlock.nix),
# the boot menu's search on a touch screen (sos-menu.bash, menu_keypad). Over SSH it works the
# same (Termux: taps or keys). Inlined into each script (writeShellApplication: shellcheck).
#
# Why not an on-screen keyboard program: the screen's kiosk (cage) has no layer-shell for one,
# and unl0kr's (round 13b) doubled taps, couldn't show what was typed, and its theme wasn't ours.
#
# The look: Android's keyboard (Gboard), in Parrots of Paradise: rounded keys on the dark ground,
# the second row indented by half a key, ⇧ and ⌫ either side of the third, ?123 , space . ⏎ at
# the bottom; letters on the brighter keys, the others on teal ones, ⏎ green, a pressed key lit
# cyan for a moment. The field above it, rounded too, with "show" at its right (a password: a
# dot per character, and the count under it).
#
#   Touch and mouse (SGR mouse reporting; foot turns taps into clicks): ⇧ once: the next letter
#     capital; twice: all capitals (⇪); again: small. ?123 / =\< / ABC: the other keys. ⌫
#     deletes, ⏎ enters; "show" (in the field) shows the password (and "hide"). Only a press
#     counts; the same key again within 80 ms is the touchscreen bouncing (unl0kr doubled).
#   Keyboard: any character types; Backspace deletes; Ctrl+U or Ctrl+W clears; Enter enters;
#     Ctrl+C clears too; Esc (keypad_plain) leaves the text as it was.
#   Sized to the terminal, again whenever it changes: the keys at the bottom (a thumb's reach),
#   as wide as the screen, each row up to 5 lines tall; long notes wrap.
#
# sos_keypad TITLE [NOTE...]
#   NOTE: lines under the title, e.g. where else the password can be typed.
#   In (optional): keypad_status   a line above the field (a wrong password: say so), orange
#                  keypad_plain    1: plain text (a search): shown as typed, no "show", Esc
#                                  cancels; keypad_initial: the text to start with
#                  keypad_zones    a file: every key's zone written there at each frame
#                                  ("<y0> <y1> <x0> <x1> <key>"; the tests tap from it)
#   Out: keypad_value. Returns 0 (entered), 1 (Esc, keypad_plain only).
sos_keypad() {
  local title=$1; shift
  local notes=("$@")
  local LC_ALL=C.UTF-8 # (lengths in characters: ●, ⇧, ⌫, ⏎, ▄ are one column each)
  local e=$'\e'
  kp_rgb() { REPLY="${e}[48;2;$1;$2;$3m"; }
  kp_fgc() { REPLY="${e}[38;2;$1;$2;$3m"; }
  # Parrots of Paradise (static/parrots-of-paradise.yaml): base00 the ground; keys a step and two
  # up from it; teal for the function keys, its green for ⏎, its cyan for a pressed key.
  local G=(0 14 20) K=(26 64 57) S=(38 88 80) GO=(58 157 75) LIT=(125 175 156) CARD=(12 36 30)
  local c_bg; kp_rgb "${G[@]}"; c_bg=$REPLY
  local f_bright="${e}[38;2;245;249;245m" f_dark="${e}[38;2;0;14;20m" f_note="${e}[38;2;150;172;150m"
  local f_cyan="${e}[38;2;125;175;156m" f_yellow="${e}[38;2;255;213;128m" f_orange="${e}[38;2;239;170;50m" f_muted="${e}[38;2;94;110;94m"
  local c_b="${e}[1m" c_off="${e}[0m$c_bg${e}[38;2;214;227;198m"
  local kfd=${keypad_fd:-0} # (where keys come from: the menu reads its own, through a pipe)
  local plain=${keypad_plain:-} layer=abc show=0 val=${keypad_initial:-} lit="" lit_until=0 last_key="" last_t=0
  [ -z "$plain" ] || show=1
  local have rows cols buf c s seq b x y i j t kh top used wsum x0 x1 lab fg bg key w y0
  local zy0=() zy1=() zx0=() zx1=() zk=() REPLY_LINES=()
  keypad_value=""
  # The keys of each layer, a row per line, keys split on spaces. KEY~: half a key wider (the
  # second row's ends: the indent is theirs, a bigger target for a thumb at the edge).
  # (Was: PAD a s d f g h j k l PAD, half a key of ground either side, as Gboard draws it.)
  local L_abc=$'q w e r t y u i o p\na~ s d f g h j k l~\n⇧ z x c v b n m ⌫\n123 , space . ⏎'
  local L_sym1=$'1 2 3 4 5 6 7 8 9 0\n@ # $ _ & - + ( ) /\n#+= * " \' : ; ! ? ⌫\nabc , space . ⏎'
  local L_sym2=$'~ ` | \\ ^ [ ] { } %\n< = > € £ ¥ ° • § ¶\n123 « » ¿ ¡ × ÷ ¬ ⌫\nabc , space . ⏎'
  # (hundredths of a second since boot: the lit key's time, a bounce's)
  kp_now() { local u; if read -r u _ < /proc/uptime 2>/dev/null; then REPLY=$((10#${u/./})); else REPLY=$((SECONDS * 100)); fi; }
  # A key's width in half-keys (a row is 20).
  kp_weight() { case $1 in space) REPLY=10 ;; PAD) REPLY=1 ;; *~|⇧|⌫|123|abc|'#+='|⏎) REPLY=3 ;; *) REPLY=2 ;; esac; }
  kp_label() {
    case $1 in
      ⇧) if [ "$layer" = CAPS ]; then REPLY="⇪"; else REPLY="⇧"; fi ;;
      space) if [ "$cols" -ge 30 ]; then REPLY="space"; else REPLY=""; fi ;;
      123) REPLY="?123" ;;
      abc) REPLY="ABC" ;;
      '#+=') REPLY='=\<' ;;
      *) if [ "$layer" = ABC ] || [ "$layer" = CAPS ]; then REPLY=${1^^}; else REPLY=$1; fi ;;
    esac
  }
  # Blank / ▄ / ▀ runs, sliced (no subshell per key: a frame was ~0.5 s on the Pi).
  # (200 each: 40 cut a box wider than 42 columns short, e.g. the field on a 1080p screen.)
  local sp lo hi; printf -v sp '%200s' ""; lo=${sp// /▄}; hi=${sp// /▀}
  # box Y X W H R G B: a box with square corners (H >= 3: half a row above and below, ▄▄▄ / ▀▀▀,
  # in its colour on the ground). Its corners were "rounded" (▗▄▖ / ▝▀▘): at the phone's size they
  # showed as notches cut out of every key (2026-12-12), so full corners now.
  kp_box() {
    local by=$1 bx=$2 bw=$3 bh=$4 kc kf r2
    kp_rgb "$5" "$6" "$7"; kc=$REPLY; kp_fgc "$5" "$6" "$7"; kf=$REPLY
    if [ "$bh" -ge 3 ] && [ "$bw" -ge 3 ]; then
      buf+="${e}[$by;${bx}H${c_bg}${kf}${lo:0:$bw}" # (was: ▗${lo:0:$((bw - 2))}▖)
      for ((r2 = 1; r2 < bh - 1; r2++)); do buf+="${e}[$((by + r2));${bx}H${kc}${sp:0:$bw}"; done
      buf+="${e}[$((by + bh - 1));${bx}H${c_bg}${kf}${hi:0:$bw}" # (was: ▝${hi:0:$((bw - 2))}▘)
    else
      for ((r2 = 0; r2 < bh; r2++)); do buf+="${e}[$((by + r2));${bx}H${kc}${sp:0:$bw}"; done
    fi
  }
  kp_wrap() { # the notes, cut at spaces to the width: lines in REPLY_LINES
    local n word line; REPLY_LINES=()
    for n in "${notes[@]}"; do
      line=""
      for word in $n; do
        if [ -z "$line" ]; then line=$word
        elif [ $(( ${#line} + 1 + ${#word} )) -le "$cols" ]; then line+=" $word"
        else REPLY_LINES+=("$line"); line=$word; fi
      done
      REPLY_LINES+=("${line:0:$cols}")
    done
  }
  kp_draw() {
    local size; size=$(stty size 2>/dev/null) || size="24 80"
    read -r rows cols <<<"$size"; [ "${rows:-0}" -gt 0 ] || rows=24; [ "${cols:-0}" -gt 0 ] || cols=80
    while [ "${#sp}" -lt "$cols" ]; do sp+=$sp lo+=$lo hi+=$hi; done
    local lines; case $layer in sym1) lines=$L_sym1 ;; sym2) lines=$L_sym2 ;; *) lines=$L_abc ;; esac
    local krows=(); mapfile -t krows <<<"$lines"
    kp_wrap
    local fh=3; [ "$rows" -ge 16 ] || fh=1 # (the field: 3 lines, when there's room)
    top=$(( 3 + ${#REPLY_LINES[@]} + 1 + 1 + fh + 1 ))
    # The keys on a grid (2026-12-13): a half-key step of p/2 cells, p even, so every key is an odd
    # number of cells (a 2-half key p-1, a 3-half one 3p/2-1, space 5p-1) with one cell of ground
    # after it: a one-character label (and "123", "ABC", "space") sits exactly in the middle, and every
    # row (20 halves in every layer) is the same 10p-1 cells, centred; the field above as wide.
    # Was: each key from its share of the full width (3 or 4 cells, mixed), labels half a cell off.
    local p=$(( (cols + 1) / 20 )) grid=0 gx=1; p=$((p * 2)) # (whole half-steps first: the truncation is the point)
    # Edge to edge: the cells left over (cols - (10p - 1): up to 19 in a terminal of any width)
    # go to the first and last key of every row (lx to the left one, the rest to the right one: it
    # ends at the last column), so every row starts at the first column and ends at the last.
    # (Was: the grid centred, the rest margin.)
    local lx=0
    if [ "$p" -ge 4 ]; then grid=1 lx=$(( (cols - (10 * p - 1)) / 2 )); fi
    # A key row's height: what's left under the field, at most 5 rows on a phone's grid (p 4: keys
    # 3 cells wide, about 1.5 times as tall as wide, the half rows above and below as the gap) and
    # one more per 2 cells of key width beyond that (a tablet's wider keys keep their shape, not
    # flat), and the keyboard at most 55 % of the screen. (Was: at most 5, any screen.)
    local khmax=5; [ "$p" -le 4 ] || khmax=$(( 5 + (p - 4) / 2 ))
    local half=$(( rows * 55 / 100 / 4 )); [ "$half" -ge 5 ] || half=5 # (never below the phone's 5)
    [ "$khmax" -le "$half" ] || khmax=$half
    kh=$(( (rows - top - 1) / 4 )); [ "$kh" -le "$khmax" ] || kh=$khmax; [ "$kh" -ge 1 ] || kh=1
    # Odd, as the widths: a key shows from the middle of its first row to the middle of its last,
    # so with an odd height its label's row is exactly the middle (even: half a row low, as on a
    # landscape tablet, 2026-12-13).
    [ $((kh % 2)) = 1 ] || [ "$kh" -lt 3 ] || kh=$((kh - 1))
    buf="${e}[?2026h${c_off}${e}[2J"
    zy0=() zy1=() zx0=() zx1=() zk=()
    t="▓▒░ $title ░▒▓"; [ "${#t}" -le "$cols" ] || t=$title
    buf+="${e}[2;$(( (cols - ${#t}) / 2 + 1 ))H${c_b}${f_yellow}${t:0:$cols}${c_off}"
    y=3
    for s in "${REPLY_LINES[@]}"; do
      buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${f_note}${s}${c_off}"; y=$((y + 1))
    done
    y=$((y + 1))
    if [ -n "${keypad_status:-}" ]; then
      s=${keypad_status:0:$cols}; buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${c_b}${f_orange}${s}${c_off}"
    fi
    y=$((y + 1))
    # The field: rounded, the width less a margin; the text (or a dot per character), "show" at its right.
    local fw=$(( cols - 2 )) fx=2 shown tog="" room
    if [ "$grid" = 1 ]; then fx=1 fw=$cols; fi # (as wide as the keys: all of it)
    [ -n "$plain" ] || { if [ "$show" = 1 ]; then tog="hide"; else tog="show"; fi; }
    kp_box "$y" "$fx" "$fw" "$fh" "${CARD[@]}"
    local fy=$((y + fh / 2)); kp_rgb "${CARD[@]}"; bg=$REPLY
    room=$(( fw - 4 - ${#tog} - 1 ))
    if [ -z "$val" ]; then shown=${plain:+Type to search}; shown=${shown:-Disk password}; fg=$f_muted
    elif [ "$show" = 1 ]; then shown=$val; fg=$f_bright
    else shown=${val//?/●}; fg=$f_cyan; fi
    [ "${#shown}" -le "$room" ] || shown="…${shown: -$((room - 1))}"
    buf+="${e}[$fy;$((fx + 2))H${bg}${c_b}${fg}${shown}"
    if [ -n "$tog" ]; then
      buf+="${e}[$fy;$((fx + fw - 2 - ${#tog}))H${bg}${c_b}${f_cyan}${tog}"
      zy0+=("$y") zy1+=("$((y + fh - 1))") zx0+=("$((fx + fw - 4 - ${#tog}))") zx1+=("$((fx + fw - 1))") zk+=("show")
    fi
    buf+="${c_off}"
    y=$((y + fh))
    if [ -z "$plain" ]; then
      s="${#val} characters"; [ "${#val}" != 1 ] || s="1 character"; [ -n "$val" ] || s="tap the keys, or type"
      buf+="${e}[$y;$(( (cols - ${#s}) / 2 + 1 ))H${f_muted}${s}${c_off}"
    fi
    # The keys, at the bottom: row i on lines y0..y0+kh-1.
    kp_now; t=$REPLY
    for ((i = 0; i < ${#krows[@]}; i++)); do
      local ks=(); read -ra ks <<<"${krows[$i]}"
      y0=$(( rows - (${#krows[@]} - i) * kh ))
      [ "$y0" -gt "$y" ] || y0=$((y + 1 + i * kh))
      wsum=0; for key in "${ks[@]}"; do kp_weight "$key"; wsum=$((wsum + REPLY)); done
      used=0 x0=1
      for ((j = 0; j < ${#ks[@]}; j++)); do
        key=${ks[$j]}; kp_weight "$key"; kw=$REPLY; key=${key%\~}
        if [ "$grid" = 1 ] && [ "$wsum" = 20 ]; then
          x0=$(( gx + lx + used * p / 2 )); [ "$j" -gt 0 ] || x0=1
          used=$((used + kw)); x1=$(( gx + lx + used * p / 2 - 1 )) # (x1: its gap)
          [ "$j" -lt $(( ${#ks[@]} - 1 )) ] || x1=$(( cols + 1 )) # (the last: to the edge)
        else
          used=$((used + kw)) # (its width taken: the key itself)
          x1=$(( used * cols / wsum )); [ "$j" -lt $(( ${#ks[@]} - 1 )) ] || x1=$cols
        fi
        if [ "$key" != PAD ]; then
          w=$(( x1 - x0 )); [ "$w" -ge 1 ] || w=1 # (a column of ground after each key)
          local kc=("${K[@]}"); fg=$f_bright
          case $key in
            ⏎) kc=("${GO[@]}"); fg=$f_dark ;;
            ⇧) if [ "$layer" = ABC ] || [ "$layer" = CAPS ]; then kc=("${LIT[@]}"); fg=$f_dark; else kc=("${S[@]}"); fi ;;
            ⌫|123|abc|'#+=') kc=("${S[@]}") ;;
          esac
          if [ "$key" = "$lit" ] && [ "$t" -lt "$lit_until" ]; then kc=("${LIT[@]}"); fg=$f_dark; fi
          kp_box "$y0" "$x0" "$w" "$kh" "${kc[@]}"
          # "?123" where it can't have a cell either side (5 cells: it filled the key): "123".
          kp_label "$key"; lab=$REPLY
          if [ "$key" = 123 ] && [ $(( w - ${#lab} )) -lt 2 ]; then lab=123; fi
          [ "${#lab}" -le "$w" ] || lab=${lab:0:$w}
          kp_rgb "${kc[@]}"
          buf+="${e}[$((y0 + kh / 2));$(( x0 + (w - ${#lab}) / 2 ))H${REPLY}${c_b}${fg}${lab}${c_off}"
          zy0+=("$y0") zy1+=("$((y0 + kh - 1))") zx0+=("$x0") zx1+=("$x1") zk+=("$key")
        fi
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
  kp_press() { # what a key does; 0: entered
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
  local rc=""
  while [ -z "$rc" ]; do
    # Drawn once what's already typed is read, and not within 80 ms of a tap: a bounce is told by
    # how soon the same key comes again, not by how long a frame takes (on the Pi, under load,
    # longer than the bounce: it typed twice).
    c="" have=""
    kp_now
    if [ $((REPLY - last_t)) -lt 8 ] && IFS= read -rsn1 -d "" -t 0.08 -u "$kfd" c; then have=1; fi
    if [ -z "$have" ]; then
      read -r -t 0 -u "$kfd" || kp_draw
      # Read: a lit key goes dark after 0.2 s; otherwise a redraw every second (the size may change).
      kp_now; if [ "$REPLY" -lt "$lit_until" ]; then t=0.2; else t=1; fi
      IFS= read -rsn1 -d "" -t "$t" -u "$kfd" c || { [ -z "$c" ] && continue; }
    fi
    case $c in
      "$e")
        seq=""; c=""; IFS= read -rsn1 -d "" -t 0.05 -u "$kfd" c || true
        if [ "$c" = "[" ]; then
          while IFS= read -rsn1 -d "" -t 0.05 -u "$kfd" c; do seq+=$c; case $c in [@-~]) break ;; esac; done
        elif [ -z "$c" ] && [ -n "$plain" ]; then rc=1; continue # (Esc alone: cancelled)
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
          kp_now
          if [ "$key" = "$last_key" ] && [ $((REPLY - last_t)) -lt 8 ]; then continue; fi # (a bounce)
          last_key=$key last_t=$REPLY lit=$key lit_until=$((REPLY + 20))
          if kp_press "$key"; then rc=0; fi
        fi ;;
      ""|$'\r'|$'\n') rc=0 ;;
      $'\x7f'|$'\b') val=${val%?} ;;
      $'\x15'|$'\x17'|$'\x03') val="" ;;
      *) [[ $c == [[:cntrl:]] ]] || val+=$c ;;
    esac
  done
  printf '%s' "${e}[?1006l${e}[?1000l${e}[?25h${e}[?1049l${e}[0m"
  [ -z "$saved" ] || stty "$saved" 2>/dev/null || true
  if [ "$rc" = 0 ]; then keypad_value=$val; else keypad_value=${keypad_initial:-}; fi
  return "$rc"
}
