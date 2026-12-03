#!/bin/bash

export green_background_color="#0d372d"
export green_color="#7DAF9C"
export blue_color="#6C99BB"
export red_color="#EF5D32"
export orange_color="#EFAC32"
export yellow_color="#D9D762"

get_load_color() {
	if [ $1 -gt 90 ]; then
		echo $red_color
	elif [ $1 -gt 75 ]; then
		echo $orange_color
	else
		echo $green_color
	fi
}

export -f get_load_color

# Narrow screens: a screen under 1400 px wide (logical: after scaling and rotation, e.g. 1280x720,
# 1080p at 1.5x, 960 at 2x) can't fit every widget, and the clock would fall off the right edge.
# There the widgets drop their [details] (`main | compact_if_narrow`): 💻 28% [2.80 GHz] -> 💻 28%.
# The omnibook (2880 at 2x = 1440) and 1080p screens at 1x show everything. Not under Hyprland
# (no hyprctl): everything.
narrow_screen() {
	hyprctl monitors 2>/dev/null | awk '
		/^\t[0-9]+x[0-9]+@/ { split($1, r, /[x@]/); w = r[1]; h = r[2] }
		/^\tscale:/ { s = $2 }
		/^\ttransform:/ { lw = ($2 % 2 ? h : w) / s; if (min == "" || lw < min) min = lw }
		END { exit !(min != "" && min < 1400) }'
}

compact_if_narrow() {
	if narrow_screen; then sed 's/ *\[[^]]*\]//g'; else cat; fi
}

export -f narrow_screen compact_if_narrow
