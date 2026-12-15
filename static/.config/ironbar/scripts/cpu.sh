#!/bin/bash

source ~/.config/ironbar/scripts/variables.sh

# The same CPU entry as the herdr/tmux bar (~/scripts/cpu/check: usage, clock speed, CAPPED,
# LOW-V; its comments explain them), in ironbar's colours: the text by usage, the warnings
# orange/red. "CPU 93% 🔴 [1.80 GHz] CAPPED 1.2/1.8GHz LOW-V" -> "💻 93% [1.80 GHz] CAPPED.. LOW-V"
main() {
    line=$(sh ~/scripts/cpu/check)
    percent=$(sed -n 's/^CPU \([0-9]*\)%.*/\1/p' <<< "$line")
    detail=$(grep -o '\[[^]]*\]' <<< "$line")
    warnings=""
    if capped=$(grep -o 'CAPPED [^ ]*' <<< "$line"); then
        warnings+=" <span color='$orange_color'>$capped</span>"
    fi
    if grep -q 'LOW-V' <<< "$line"; then
        warnings+=" <span color='$red_color'>LOW-V</span>"
    fi
    echo "<span color='$(get_load_color "${percent:-0}")'>💻 ${percent:-?}% $detail</span>$warnings"
}

main | compact_if_narrow
