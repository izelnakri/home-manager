#!/bin/bash

source ~/.config/ironbar/scripts/variables.sh

# The same Bluetooth entry as the herdr/tmux bar (~/scripts/bluetooth/check, read over D-Bus:
# bluetoothctl would add a line to bluetoothd's log on every poll):
# "BT off" / "BT on" / "BT JBL 80% Keyboard" -> " off" / " on" / " JBL 80% Keyboard" (green)
line=$(sh ~/scripts/bluetooth/check)
case "$line" in
    "") ;;
    "BT off" | "BT on") echo " ${line#BT }" ;;
    *) echo "<span color='$green_color'> ${line#BT }</span>" ;;
esac
