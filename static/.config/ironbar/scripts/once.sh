#!/bin/sh
# One bar script at a time (round 13): `once.sh network` runs scripts/network.sh unless its
# previous run is still going; either way it prints the newest finished output.
#
# Why: ironbar starts a script every `interval` whether or not the last one ended. On the Pi under
# load (a build, a test VM) a run outlasted its 5 s, the next one started, both got slower: 15
# memory.sh and 20 network.sh at once, a load of 40, 87 °C, and test VMs that never booted.
n=$1
d=${XDG_RUNTIME_DIR:-/tmp}/ironbar-once
mkdir -p "$d"
flock -n "$d/$n.lock" sh -c 'sh "$HOME/.config/ironbar/scripts/$1.sh" > "$2.new" 2>/dev/null && mv "$2.new" "$2"' _ "$n" "$d/$n.last"
cat "$d/$n.last" 2>/dev/null
