# sos_menu: one menu for every screen and terminal: the boot menu in the unlock prompt
# (encryption.nix) and pi4-boot's, on the screen (foot in the kiosk) or over SSH (Termux too).
# Inlined into each script (writeShellApplication: shellcheck sees it there).
#
#   Keyboard: Up/Down (or vim's j/k, Ctrl+J/Ctrl+K), Ctrl+D/Ctrl+U half a page, PgUp/PgDn,
#             Home/End (or g/G), Enter, Space or l: start it; h, Esc or q: back (where there is
#             one); its number (two digits: typed together); / or any other letter: search
#             (what's typed filters the list: names, dates, cities, disks; Backspace edits it,
#             Esc clears it). Ctrl+C: to the menu's power-off item (menu_ctrl_c), Enter there
#             powers off.
#   Touch and mouse: a tap/click on an item picks it; the wheel moves; the big ▲/▼ buttons page.
#             At the bottom, on every screen down to a small phone's, rows of buttons for a
#             thumb (3 rows tall, stretched to the width): up, down, start, then search, the
#             disk filter, back, power off as the width and height allow (round 12: the bar
#             was for 100+ columns only, so a phone had no buttons at all). (Mouse reporting, SGR:
#             foot turns taps into clicks, Termux sends taps.) Where each tap lands is recorded
#             as the frame is drawn, so it always hits what it shows.
#   Sized to the terminal, again whenever it changes: lines cut to its width (never wrapped).
#   Each item is a button, as tall as the screen allows: a padding row, its line, its details
#   (menu_info), a padding row, then a spare row: a target for a thumb. Fewer rows: the spare
#   row goes, then the padding, then the details; the list scrolls when even that doesn't fit.
#   Narrow screens (a phone, the 3.5" screen): everything centered.
#   The look: "Parrots of Paradise" (static/parrots-of-paradise.yaml, the terminal's and
#   dashboard's palette), in true colour: its dark ground, ▓▒░ and a neon rule around a bold
#   yellow title, each item a card (base01), the selection lit cyan with dark text, the marked
#   one's ★ green, numbers yellow, details cyan, what can't be picked muted, notes orange.
#   (Was: the terminal's own 16 colours, black on cyan, no cards.)
#   Drawn whole in one write, inside a synchronized update (foot, kitty, Termux...: the screen
#   changes once per frame), and only once the keys already typed are read: holding a key down
#   moves without half-drawn frames.
#   The count runs on the clock (a deadline): a signal waking the key read early (a screen
#   coming up resizes the terminal; DisplayLink does, a few seconds in) used to count as a
#   whole second: the 40 s ran out in 4-10 (round 11).
#
# sos_menu TITLE SECONDS MARKED ITEM...
#   SECONDS: the count to the MARKED item (0: no count). Any key stops it.
#   In (optional): menu_why[i]  shown, not picked: said why when picked
#                  menu_info[i] its details, a second line
#                  menu_hint    the bottom line (default: how to pick)
#                  menu_hold / menu_hold_text   a command: while it succeeds the count waits
#                  menu_tick    a command run every second: its failure ends the menu (2)
#                  menu_drawn   a command run once, when the first frame is on the screen
#                  menu_drawn   a command run once, after the first frame is on the screen
#                  menu_key     a command run once, when the first key arrives (the keyboard
#                               reaches the menu: its window has the focus)
#                  menu_idle    after the count, seconds without a key before the marked one
#                               after all (0: never)
#                  menu_back    1: Esc/q leave (1)
#                  menu_ctrl_c  the item Ctrl+C selects (power off), with a note to confirm
#                  menu_keypad  1: a touch screen: a tap on search opens sos_keypad (sos-keypad.bash,
#                               inlined before this) to type the search with
#                  menu_filter  a filter's name (e.g. "all disks"): shown in the title; f, Tab or a
#                               tap on the title returns 3, for the caller to change it
#   Out: menu_picked (index), menu_auto (1: by the count, the idle time or the input's end).
#   Returns 0 picked, 1 back, 2 ended by menu_tick, 3 the filter asked to change.
sos_menu() {
  local title=$1 left=$2 marked=$3
  shift 3
  local LC_ALL=C.UTF-8 # (lengths in characters: ▲, ★, · are one column each)
  local items=("$@") n=$# sel=0 top=0 counting=1 note="" shown="" got
  # The time, monotonic (/proc/uptime: seconds since the kernel started): the wall clock jumps
  # at boot (no clock battery; timesyncd set it 34 days ahead in the middle of the count once).
  # (in hundredths of a second: whole seconds, rounded down, ended a 3 s count after 2.1 s)
  uptime_s() { local u; if read -r u _ < /proc/uptime 2>/dev/null; then REPLY=$((10#${u/./})); else REPLY=$((SECONDS * 100)); fi; }
  uptime_s
  local total=$left deadline=$((REPLY + left * 100)) idle_since=$REPLY
  local query="" searching=0 qdone=$'\001' idx=() N=0 p=0
  local rows cols avail h vis i j q r k rest due c m b x y digits w line status held buf center bar sr
  local padded spare scroll sb base t t2 chip deco info pre nm num mk bgc fn fd fm row0 sp lab a z ql
  local cand=() bl=() bline=() bh=0 maxl lines lw used xs extra share
  local tz_y0=() tz_y1=() tz_x0=() tz_x1=() tz_a=()
  # Parrots of Paradise: base00 ground, base01 cards, base02 the big buttons; the text colours.
  local e=$'\e'
  local c_bg="${e}[48;2;0;14;20m" c_card="${e}[48;2;12;36;30m" c_btn="${e}[48;2;16;48;43m" c_lit="${e}[48;2;125;175;156m" c_go="${e}[48;2;58;157;75m"
  local f_bright="${e}[38;2;245;249;245m" f_muted="${e}[38;2;94;110;94m" f_dark="${e}[38;2;0;14;20m"
  local f_green="${e}[38;2;58;157;75m" f_cyan="${e}[38;2;125;175;156m" f_yellow="${e}[38;2;255;213;128m" f_orange="${e}[38;2;239;170;50m"
  local f_purple="${e}[38;2;179;137;214m" f_red="${e}[38;2;239;93;50m"
  local c_b="${e}[1m" c_off="${e}[0m$c_bg${e}[38;2;214;227;198m" # (back to the ground and base05, not the terminal's own)
  sel=$marked
  [ "$left" -gt 0 ] || counting=0
  [ "$total" -gt 0 ] || total=1
  menu_picked="" menu_auto=0 menu_sigint=0
  trap 'menu_sigint=1' INT
  # Keys as typed: the terminal raw (no echo, no lines, Enter the CR it is, not a line feed: that
  # is Ctrl+J, down), read through a relay (cat) on a pipe: bash's own `read -n` on a terminal
  # turns CR into LF again, so Enter and Ctrl+J were one key. Ctrl+C still signals (isig): the
  # relay ignores it, the trap above takes it. The input's end (an SSH session closed) ends the
  # relay: the pipe's end. The terminal restored after (sos_menu_end). One relay for the whole
  # program (keys typed ahead carry over to the next menu: a pick, then its question), ended
  # with it (EXIT: else it would go on reading the terminal, e.g. the shell's after `pi4-boot menu`).
  menu_stty=$(stty -g 2>/dev/null || true)
  stty -icanon -echo -icrnl -inlcr min 1 time 0 2>/dev/null || true
  if [ -z "${menu_kpid:-}" ]; then
    # The keys, one relay for the program (menus after this one read on from it). What was typed
    # before the raw mode above (while the menu was still starting) the terminal had already cooked:
    # each Enter turned into a line feed, which here is Ctrl+J, down. Those first keys get their
    # Enter back; from then on everything as typed (round 11: an Enter pressed early moved down,
    # and the test that pressed Down, Down, Enter at once waited for a reboot forever).
    # shellcheck disable=SC2016
    exec {menu_kfd}< <(exec env --ignore-signal=INT LC_ALL=C "$BASH" -c 'IFS= read -r -d "" -t 0.05 a || true; printf %s "${a//$'"'"'\n'"'"'/$'"'"'\r'"'"'}"; exec cat') # (Ctrl+C: not its end)
    # (Was: exec {menu_kfd}< <(exec env --ignore-signal=INT cat): an early Enter moved down.)
    menu_kpid=$!
    trap 'kill "$menu_kpid" 2>/dev/null || true' EXIT
  fi
  printf '\e[?25l\e[?1000h\e[?1006h%s\e[H\e[2J' "$c_off" # no cursor; taps/clicks as mouse reports; the ground
  sos_menu_end() {
    trap - INT
    [ -z "${menu_stty:-}" ] || stty "$menu_stty" 2>/dev/null || true
    printf '\e[?1000l\e[?1006l\e[?25h\e[0m\e[H\e[2J'
  }
  # REPLY: $1 cut to $2 columns, padded with spaces to them ($3 = c: centered).
  padto() {
    local s=${1:0:$2} k a
    k=$(($2 - ${#s}))
    if [ "$k" -le 0 ]; then REPLY=$s
    elif [ "${3:-}" = c ]; then a=$((k / 2)); printf -v REPLY '%*s%s%*s' "$a" "" "$s" $((k - a)) ""
    else printf -v REPLY '%s%*s' "$s" "$k" ""; fi
  }
  # A tap target: rows $1..$2, columns $3..$4 (1-based, as mouse reports), action $5.
  tap() { tz_y0+=("$1"); tz_y1+=("$2"); tz_x0+=("$3"); tz_x1+=("$4"); tz_a+=("$5"); }
  # Moves within what's shown (the search's matches): by $1, or to $2 (a position).
  go() {
    [ "$N" -gt 0 ] || return 0
    if [ -n "${2:-}" ]; then p=$2; else p=$((p + $1)); fi
    if [ "$p" -lt 0 ]; then p=0; fi
    if [ "$p" -ge "$N" ]; then p=$((N - 1)); fi
    sel=${idx[$p]}
  }
  while :; do
    # What's shown: every item, or the search's matches (its text and details, any case).
    if [ "$query" != "$qdone" ]; then
      qdone=$query idx=() ql=${query,,}
      for ((i = 0; i < n; i++)); do
        t="${items[$i]} ${menu_info[$i]:-}"
        if [ -z "$ql" ] || [[ ${t,,} == *"$ql"* ]]; then idx+=("$i"); fi
      done
      N=${#idx[@]} top=0
    fi
    p=-1
    for ((j = 0; j < N; j++)); do if [ "${idx[$j]}" = "$sel" ]; then p=$j; break; fi; done
    if [ "$p" -lt 0 ] && [ "$N" -gt 0 ]; then p=0 sel=${idx[0]}; fi
    # The terminal's size now (a phone turned, a window resized).
    read -r rows cols < <(stty size 2>/dev/null || echo "24 80")
    [ "${rows:-0}" -gt 0 ] || rows=24
    [ "${cols:-0}" -gt 0 ] || cols=80
    w=$((cols - 1)) center=0 bar=0 sr=0
    if [ "$cols" -lt 64 ]; then center=1; fi
    if [ "$searching" = 1 ] || [ -n "$query" ]; then sr=1; fi # the search's own row
    # The buttons: packed in order into up to 2 rows (each 3 tall and a gap), the fewest that
    # still leave the list 3 rows; none on a screen shorter than that. Was: wide screens only:
    # if [ "$cols" -ge 100 ] && [ "$rows" -ge 24 ]; then bar=1; fi
    if [ "$cols" -lt 40 ]; then # (a small phone: the three that matter fit one row)
      cand=("▲:up" "▼:down" "↵ GO:pick" "/:search" "${menu_filter:+⇄:filter}"
        "$([ "${menu_back:-0}" = 1 ] && echo "◀:back")" "${menu_ctrl_c:+■ OFF:off}")
    elif [ "$cols" -lt 64 ]; then
      cand=("▲ UP:up" "▼ DOWN:down" "↵ START:pick" "/ FIND:search" "${menu_filter:+⇄ DISKS:filter}"
        "$([ "${menu_back:-0}" = 1 ] && echo "◀ BACK:back")" "${menu_ctrl_c:+■ OFF:off}")
    else
      cand=("▲ UP:up" "▼ DOWN:down" "↵ START:pick" "/ SEARCH:search" "${menu_filter:+⇄ DISKS:filter}"
        "$([ "${menu_back:-0}" = 1 ] && echo "◀ BACK:back")" "${menu_ctrl_c:+■ POWER OFF:off}")
    fi
    bh=0 bl=() bline=()
    for maxl in 2 1; do
      bl=() bline=() lines=1 lw=0
      for lab in "${cand[@]}"; do
        [ -n "$lab" ] || continue
        t=${lab%:*}; z=$((${#t} + 4))
        if [ "$lw" -gt 0 ] && [ $((lw + 1 + z)) -gt $((w - 1)) ]; then lines=$((lines + 1)) lw=0; fi
        [ "$lines" -le "$maxl" ] || break
        if [ "$lw" -gt 0 ]; then lw=$((lw + 1)); fi
        lw=$((lw + z)); bl+=("$lab"); bline+=("$lines")
      done
      used=${bline[${#bline[@]}-1]:-0}
      if [ $((rows - 5 - sr - 4 * used)) -ge 3 ]; then bh=$((4 * used)); break; fi
      bl=() bline=()
    done
    bar=0; [ "$bh" -gt 0 ] && bar=1
    avail=$((rows - 5 - sr - bh)) # title, rule, (search); blank, status, hint; (buttons)
    [ "$avail" -ge 1 ] || avail=1
    # Rows per item, as many as fit: a button for a thumb when there's room, a padding row above
    # and below its line and details (all lit when it's the selection), and a spare row between
    # buttons (the last one not needed). Less room: no spare row, no padding, no details.
    #   5: pad, line, details, pad, spare   4: pad, line, details, pad   3: line, details, spare
    #   2: line, details                    1: line
    # Buttons first: when they don't all fit, the list scrolls (▲/▼ buttons above and below: 3
    # rows tall, for a thumb, when there's room; a tap on one pages) rather than giving up the
    # padding; compact rows only when not even two buttons fit.
    scroll=0 sb=1
    if [ $((5 * N - 1)) -le "$avail" ]; then h=5
    elif [ $((avail - 6)) -ge 10 ]; then h=5 scroll=1 sb=3
    elif [ $((avail - 2)) -ge 10 ]; then h=5 scroll=1
    elif [ $((3 * N - 1)) -le "$avail" ]; then h=3
    elif [ $((avail - 2)) -ge 6 ]; then h=3 scroll=1
    elif [ $((2 * N)) -le "$avail" ]; then h=2
    else h=1; fi
    padded=0 spare=0
    if [ "$h" -ge 4 ]; then padded=1; fi
    if [ "$h" = 5 ] || [ "$h" = 3 ]; then spare=1; fi
    if [ "$scroll" = 1 ]; then vis=$(((avail - 2 * sb) / h)); else vis=$((avail / h)); fi
    [ "$vis" -ge 1 ] || vis=1
    if [ "$vis" -gt "$N" ]; then vis=$N; fi
    base=$((3 + sr)); if [ "$scroll" = 1 ]; then base=$((base + sb)); fi # the first item's row
    if [ "$p" -ge 0 ] && [ "$p" -lt "$top" ]; then top=$p; fi
    if [ "$p" -ge $((top + vis)) ]; then top=$((p - vis + 1)); fi
    if [ "$top" -gt $((N - vis)) ]; then top=$((N - vis)); fi
    if [ "$top" -lt 0 ]; then top=0; fi
    held=""
    if [ -n "${menu_hold:-}" ] && $menu_hold; then held=1; fi
    if [ "$counting" = 1 ] && [ -z "$held" ]; then
      # The count, and a bar of it: what's left of it, green.
      a=$((left * 16 / total)); [ "$a" -le 16 ] || a=16
      printf -v z '%*s' "$a" ""; printf -v sp '%*s' $((16 - a)) ""
      status="$f_green★$c_off starts in ${left}s  $f_green${z// /█}$f_muted${sp// /░}$c_off"
      t="★ starts in ${left}s  ................  any key: wait" # (its width, without the colours)
      if [ "${#t}" -lt "$w" ]; then status+="  ${f_muted}any key: wait$c_off"; fi
    elif [ -n "$held" ]; then status="$f_orange${menu_hold_text:-Waiting.}$c_off"
    elif [ -n "$note" ]; then status="$f_orange$note$c_off"
    else status=""; fi
    # Drawn again only when something changed (no flicker over SSH), and not while keys wait
    # (the first frame and a note, e.g. why that one can't be picked, always).
    if [ "$rows $cols $sel $top $left $counting $held $note $query $searching" != "$shown" ] && { [ -z "$shown" ] || [ -n "$note" ] || ! read -r -t 0 -u "$menu_kfd" 2>/dev/null; }; then
      shown="$rows $cols $sel $top $left $counting $held $note $query $searching"
      tz_y0=() tz_y1=() tz_x0=() tz_x1=() tz_a=()
      buf=$'\e[?2026h'"$c_off"$'\e[H'
      # The title: ▓▒░ TITLE ░▒▓, bold yellow (OCR, the boot menu test's eyes, reads it), the
      # filter's chip at the right (tapped: the next filter).
      chip=""; [ -z "${menu_filter:-}" ] || chip="[$menu_filter: f]"
      deco=1; if [ "$center" = 1 ] || [ $((${#title} + ${#chip} + 12)) -gt "$w" ]; then deco=0; fi
      if [ "$deco" = 1 ]; then
        t="  ▓▒░ $title ░▒▓"; printf -v sp '%*s' $((w - ${#t} - ${#chip} - 1)) ""
        buf+="  $f_purple▓▒░ $c_b$f_yellow$title$c_off $f_purple░▒▓$c_off$sp"
        [ -z "$chip" ] || buf+="$c_card$f_cyan$chip$c_off"
      else
        t="$title"; [ -z "$chip" ] || t="$title $chip"
        if [ "$center" = 1 ]; then padto "$t" "$w" c; else padto "  $t" "$w"; fi
        buf+="$c_b$f_yellow$REPLY$c_off"
      fi
      buf+=$'\e[K\n'
      [ -z "$chip" ] || tap 1 1 1 "$cols" filter
      # The rule: neon green, then purple, to the width.
      printf -v line '%*s' "$w" ""; line=${line// /━}
      buf+="$f_green${line:0:12}$f_purple${line:12}━$c_off"$'\n'
      if [ "$sr" = 1 ]; then
        t="  / $query"; [ "$searching" = 0 ] || t="$t█"
        fm="$N of $n · Esc: clear"; [ "$N" -gt 0 ] || fm="nothing matches · Esc: clear"
        padto "$t" $((w - ${#fm} - 1)); buf+="$c_b$f_yellow$REPLY$c_off $f_muted$fm$c_off"$'\e[K\n'
        tap 3 3 1 "$cols" search
      fi
      # ▲: the page above (when there is one).
      if [ "$scroll" = 1 ]; then
        row0=$((3 + sr))
        for ((j = 0; j < sb; j++)); do
          if [ "$top" -gt 0 ]; then
            lab=""; if [ "$j" = $((sb / 2)) ]; then lab="▲   $top more   ▲"; fi
            padto "$lab" "$w" c; buf+="$c_btn$c_b$f_yellow$REPLY"$'\e[K'"$c_off"$'\n'
          else buf+=$'\e[K\n'
          fi
        done
        if [ "$top" -gt 0 ]; then tap "$row0" $((row0 + sb - 1)) 1 "$cols" pgup; fi
      fi
      if [ "$N" = 0 ]; then buf+="$f_muted    nothing matches \"$query\"$c_off"$'\e[K\n'; fi
      printf -v sp '%*s' "$w" ""
      for ((q = top; q < top + vis; q++)); do
        i=${idx[$q]}
        row0=$((base + (q - top) * h))
        mk=" "; if [ "$i" = "$marked" ]; then mk="★"; fi
        printf -v num '%*d' "${#n}" $((i + 1))
        pre=" $mk $num  " nm=${items[$i]} info=${menu_info[$i]:-}
        if [ "$i" = "$sel" ]; then
          # The selection: the whole button lit, dark text.
          bgc=$c_lit fn="$c_b$f_dark" fd=$f_dark fm=$f_dark
        else
          bgc=$c_card fn=$f_bright fd=$f_cyan fm=$f_green
          if [ -n "${menu_why[$i]:-}" ]; then fn=$f_muted fd=$f_muted; fi
        fi
        if [ "$padded" = 1 ]; then buf+="$bgc$sp"$'\e[K'"$c_off"$'\n'; fi
        if [ "$center" = 1 ]; then
          padto "$mk $((i + 1))  $nm" "$w" c; buf+="$bgc$fn$REPLY"$'\e[K'"$c_off"$'\n'
          if [ "$h" -ge 2 ]; then padto "$info" "$w" c; buf+="$bgc$fd$REPLY"$'\e[K'"$c_off"$'\n'; fi
        else
          padto "$nm" $((w - ${#pre})); nm=$REPLY
          if [ "$i" = "$sel" ]; then buf+="$bgc$fm $mk $num  $fn$nm"
          else buf+="$bgc$fm $mk $f_yellow$num  $fn$nm"; fi
          buf+=$'\e[K'"$c_off"$'\n'
          if [ "$h" -ge 2 ]; then
            printf -v t '%*s' "${#pre}" ""; padto "$t$info" "$w"; buf+="$bgc$fd$REPLY"$'\e[K'"$c_off"$'\n'
          fi
        fi
        if [ "$padded" = 1 ]; then buf+="$bgc$sp"$'\e[K'"$c_off"$'\n'; fi
        if [ "$spare" = 1 ] && { [ "$scroll" = 1 ] || [ "$q" -lt $((top + vis - 1)) ]; }; then buf+=$'\e[K\n'; fi
        # (its padding, details and spare row count as it)
        tap "$row0" $((row0 + h - 1)) 1 "$cols" "item:$i"
      done
      # ▼: the page below.
      if [ "$scroll" = 1 ]; then
        row0=$((base + vis * h))
        for ((j = 0; j < sb; j++)); do
          if [ $((top + vis)) -lt "$N" ]; then
            lab=""; if [ "$j" = $((sb / 2)) ]; then lab="▼   $((N - top - vis)) more   ▼"; fi
            padto "$lab" "$w" c; buf+="$c_btn$c_b$f_yellow$REPLY"$'\e[K'"$c_off"$'\n'
          else buf+=$'\e[K\n'
          fi
        done
        if [ $((top + vis)) -lt "$N" ]; then tap "$row0" $((row0 + sb - 1)) 1 "$cols" pgdn; fi
      fi
      buf+=$'\e[J' # (the rest: the ground)
      # The buttons, 3 rows tall, above the status: each row's stretched to the full width.
      if [ "$bar" = 1 ]; then
        for ((lines = 1; lines <= bh / 4; lines++)); do
          y=$((rows - 1 - bh + 4 * (lines - 1))) xs=() lw=0
          for i in "${!bl[@]}"; do
            [ "${bline[$i]}" = "$lines" ] || continue
            lab=${bl[$i]}; t=${lab%:*}; z=$((${#t} + 4)); xs+=("$i"); lw=$((lw + z))
          done
          extra=$((cols - lw - (${#xs[@]} - 1))) x=1 # (was: extra=$((w - 1 - lw - (${#xs[@]} - 1))) x=2)
          for j in "${!xs[@]}"; do
            lab=${bl[${xs[$j]}]}; a=${lab##*:} t=${lab%:*}
            z=$((${#t} + 4))
            share=$((extra / ${#xs[@]})); if [ "$j" -lt $((extra % ${#xs[@]})) ]; then share=$((share + 1)); fi
            z=$((z + share))
            bgc=$c_btn fn="$c_b$f_yellow"
            if [ "$a" = pick ]; then bgc=$c_go fn="$c_b$f_dark"; fi
            if [ "$a" = off ]; then fn="$c_b$f_red"; fi
            printf -v t2 '%*s' "$z" ""; padto "$t" "$z" c
            buf+="${e}[$y;${x}H$bgc$t2${e}[$((y + 1));${x}H$bgc$fn$REPLY${e}[$((y + 2));${x}H$bgc$t2$c_off"
            tap "$y" $((y + 2)) "$x" $((x + z - 1)) "$a"
            x=$((x + z + 1))
          done
        done
      fi
      line=${menu_hint:-Up/Down + Enter, its number, or tap it. / or a letter: search.}
      if [ "$vis" -lt "$N" ]; then line="$((p + 1))/$N  $line"; fi
      padto " $line" "$w"
      buf+="${e}[$((rows - 1));1H $status$c_off"$'\e[K'"${e}[$rows;1H$f_muted$REPLY$c_off"$'\e[?2026l'
      printf '%s' "$buf"
      # Its first frame is up: tell whoever waits for it (pi4-boot-menu's test presses its keys
      # only then; keys pressed before foot had the keyboard were lost).
      if [ -n "${menu_drawn:-}" ]; then $menu_drawn || true; menu_drawn=""; fi
    fi
    r=""
    # got: 0 a key, 1 the input ended, >128 a second without one (or a signal).
    k="" got=0
    IFS= read -rn1 -d "" -t 1 -u "$menu_kfd" k || got=$? # (-d "": a line feed, Ctrl+J, is a key here)
    if [ "$menu_sigint" = 1 ] || [ "$k" = $'\x03' ]; then
      # Ctrl+C (whenever it came: while reading or drawing): to the power-off item (if there's
      # one), confirmed with Enter. A key read with it still counts (Enter right after it: off).
      uptime_s; menu_sigint=0 counting=0 idle_since=$REPLY searching=0 query=""
      if [ -n "${menu_ctrl_c:-}" ]; then sel=$menu_ctrl_c note="Enter: power off. Up/Down: back to the list."; fi
      if [ "$k" = $'\x03' ] || [ "$got" != 0 ]; then continue; fi
    fi
    if [ "$got" = 0 ]; then
      if [ -n "${menu_key:-}" ]; then $menu_key || true; menu_key=""; fi
      uptime_s; counting=0 idle_since=$REPLY note=""
      if [ "$searching" = 1 ] && [[ $k == [[:print:]] || $k == $'\x7f' || $k == $'\b' ]]; then
        # Typing into the search: every printable key, Backspace edits (empty: the list again).
        case $k in
          $'\x7f' | $'\b') if [ -n "$query" ]; then query=${query%?}; else searching=0; fi ;;
          *) if [[ $k == [[:print:]] ]]; then query+=$k; fi ;;
        esac
        continue
      fi
      case $k in
        "" | " " | $'\r' | l) if [ "$N" -gt 0 ]; then r=$sel; fi ;; # Enter (CR: the line feed is Ctrl+J here), Space, l (vim)
        [1-9])
          digits=$k
          # A second digit, typed with it: 12. (Only when there are that many.)
          if [ "$n" -ge 10 ] && IFS= read -rn1 -d "" -t 0.6 -u "$menu_kfd" c && [[ $c == [0-9] ]]; then digits=$k$c; fi
          if [ "$digits" -le "$n" ]; then r=$((digits - 1)); fi ;;
        k) go -1 ;;
        j | $'\n') go 1 ;; # (Ctrl+J: a line feed, now that Enter is a CR: stty -icrnl below)
        $'\x0b') go -1 ;; # Ctrl+K
        $'\x04') go $(((vis + 1) / 2)) ;; # Ctrl+D: half a page down, as vim
        $'\x15') go $((-(vis + 1) / 2)) ;; # Ctrl+U: half a page up
        h) if [ "${menu_back:-0}" = 1 ]; then sos_menu_end; return 1; fi ;; # (vim: left, out)
        g) go 0 0 ;;
        G) go 0 $((N - 1)) ;;
        q) if [ "${menu_back:-0}" = 1 ]; then sos_menu_end; return 1; fi ;;
        f | $'\t') if [ -n "${menu_filter:-}" ]; then sos_menu_end; return 3; fi ;;
        /) searching=1 ;;
        $'\x7f' | $'\b') if [ -n "$query" ]; then searching=1 query=${query%?}; fi ;;
        [a-zA-Z]) searching=1 query+=$k ;; # (a letter with no key of its own: the search, with it)
        $'\e')
          rest=""; IFS= read -rn2 -d "" -t 0.3 -u "$menu_kfd" rest || true # (0.3 s: on a loaded machine a key's bytes can arrive apart; was 0.1)
          case $rest in
            "") # Esc alone: the search off (and cleared), else back
              if [ "$searching" = 1 ] || [ -n "$query" ]; then searching=0 query=""
              elif [ "${menu_back:-0}" = 1 ]; then sos_menu_end; return 1; fi ;;
            "[A" | "OA") go -1 ;;
            "[B" | "OB") go 1 ;;
            "[H" | "OH") go 0 0 ;;
            "[F" | "OF") go 0 $((N - 1)) ;;
            "[1" | "[4" | "[5" | "[6")
              IFS= read -rn1 -d "" -t 0.3 -u "$menu_kfd" c || true
              case $rest in
                "[1") go 0 0 ;;
                "[4") go 0 $((N - 1)) ;;
                "[5") go "-$vis" ;;
                "[6") go "$vis" ;;
              esac ;;
            "[<") # SGR mouse: "<button>;<column>;<row>" then M (press) or m (release)
              m=""; c=""
              while IFS= read -rn1 -d "" -t 0.2 -u "$menu_kfd" c && [ "$c" != M ] && [ "$c" != m ]; do m=$m$c; done
              IFS=';' read -r b x y <<<"$m" # (button; column; row)
              if [ "$c" = M ] && [[ $b =~ ^[0-9]+$ ]] && [[ $x =~ ^[0-9]+$ ]] && [[ $y =~ ^[0-9]+$ ]]; then
                case $b in
                  64) go -1 ;; # wheel up
                  65) go 1 ;;  # wheel down
                  0)
                    # What the frame drew there (tap()).
                    a=""
                    for j in "${!tz_a[@]}"; do
                      if [ "$y" -ge "${tz_y0[$j]}" ] && [ "$y" -le "${tz_y1[$j]}" ] && [ "$x" -ge "${tz_x0[$j]}" ] && [ "$x" -le "${tz_x1[$j]}" ]; then a=${tz_a[$j]}; break; fi
                    done
                    case $a in
                      item:*) sel=${a#item:} r=${a#item:} ;;
                      filter) sos_menu_end; return 3 ;;
                      search)
                        # A touch screen (menu_keypad): the keypad (sos-keypad.bash) to type it with,
                        # then the list filtered by it (round 13b: on the phone nothing could type).
                        # (Was only: searching=1, for a keyboard.)
                        if [ -n "${menu_keypad:-}" ] && declare -F sos_keypad >/dev/null; then
                          # shellcheck disable=SC2034,SC2154 # (sos_keypad's: inlined only where there is one)
                          keypad_plain=1 keypad_initial=$query keypad_fd=$menu_kfd
                          sos_keypad "Search" "names, dates, cities, disks" || true
                          # shellcheck disable=SC2034,SC2154 # (sos_keypad's: inlined only where there is one)
                          query=$keypad_value keypad_plain="" keypad_initial="" keypad_fd="" searching=0 shown=""
                          printf '\e[?25l\e[?1000h\e[?1006h' # (the keypad turned these off)
                        else searching=1; fi ;;
                      back) sos_menu_end; return 1 ;;
                      off) sel=$menu_ctrl_c r=$menu_ctrl_c ;;
                      pick) if [ "$N" -gt 0 ]; then r=$sel; fi ;;
                      up) go -1 ;;
                      down) go 1 ;;
                      pgup) top=$((top - vis)); if [ "$top" -lt 0 ]; then top=0; fi; go 0 "$top" ;;
                      pgdn) top=$((top + vis)); if [ $((top + vis)) -gt "$N" ]; then top=$((N - vis)); fi; go 0 "$top" ;;
                    esac ;;
                esac
              fi ;;
          esac ;;
      esac
    elif [ "$got" -le 128 ]; then
      r=$marked menu_auto=1 # the input ended (an SSH session closed): the marked one
    else
      # A second without a key (or a signal woke the read: the clock decides, not the count).
      if [ -n "${menu_tick:-}" ] && ! $menu_tick; then sos_menu_end; return 2; fi
      uptime_s
      if [ -n "$held" ]; then deadline=$((REPLY + left * 100)) # (the count waits)
      elif [ "$counting" = 1 ]; then
        due=$((deadline - REPLY)); if [ "$due" -le 0 ]; then left=0 r=$marked menu_auto=1; else left=$(((due + 99) / 100)); fi
      elif [ "${menu_idle:-0}" -gt 0 ]; then
        if [ $((REPLY - idle_since)) -ge $((menu_idle * 100)) ]; then r=$marked menu_auto=1; fi
      fi
    fi
    if [ -n "$r" ]; then
      if [ "$menu_auto" = 1 ] || [ -z "${menu_why[$r]:-}" ]; then menu_picked=$r; break; fi
      sel=$r note=${menu_why[$r]}
    fi
  done
  sos_menu_end
  return 0
}
