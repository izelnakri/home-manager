# bt-keepalive: keep the Pi's Bluetooth on, by itself (modules/raspberry-pi/bt-keepalive.nix).
# Every $INTERVAL s: adapter there but not powered -> rfkill unblock + power on. Power-on fails
# (the BCM4345 hung: "hci0: hardware error 0x00", "HCI Reset failed: -110") -> restart the chip
# by reloading its UART driver (fresh firmware), at most once per $RELOAD_EVERY s, then re-apply
# the headset-mic routing and restart the pairing service. No adapter at all (VMs): idle.
# Tools come from $PATH; tests/sos-bt-keepalive.nix runs this against fakes.
set -u
interval=${INTERVAL:-20}
reload_every=${RELOAD_EVERY:-120}
rounds=${ROUNDS:-0} # 0 = forever (tests: a few)
last_reload=-100000
powered() { bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; }
n=0
while true; do
  if [ -e "${SYSFS_HCI:-/sys/class/bluetooth/hci0}" ] && ! powered; then
    echo "Bluetooth is off: powering it on"
    rfkill unblock bluetooth 2>/dev/null
    bluetoothctl power on >/dev/null 2>&1
    sleep 3
    if powered; then
      echo "Bluetooth on"
    elif [ $((SECONDS - last_reload)) -ge "$reload_every" ]; then
      echo "power on failed (controller hung): restarting the chip (reloading hci_uart)"
      last_reload=$SECONDS
      modprobe -r hci_uart && sleep 2 && modprobe hci_uart
      for _ in $(seq 15); do sleep 1; [ -e "${SYSFS_HCI:-/sys/class/bluetooth/hci0}" ] && break; done
      sleep 3
      bluetoothctl power on >/dev/null 2>&1
      sleep 2
      if powered; then
        echo "Bluetooth back on after a chip restart"
        systemctl restart bt-sco-route.service bt-access.service 2>/dev/null
      else
        echo "still off after a chip restart: next try in $reload_every s"
      fi
    fi
  fi
  # Powered but not connectable (seen after a chip restart): the Pi then refuses incoming
  # connections, and Bluetooth keyboards reconnect by calling the host, so they stay away.
  if [ -e "${SYSFS_HCI:-/sys/class/bluetooth/hci0}" ] && powered &&
     ! btmgmt info 2>/dev/null | grep "current settings" | grep -qw connectable; then
    echo "Bluetooth not connectable (keyboards can't reconnect): turning it on"
    btmgmt connectable on >/dev/null 2>&1
  fi
  n=$((n + 1))
  [ "$rounds" -gt 0 ] && [ "$n" -ge "$rounds" ] && exit 0
  sleep "$interval"
done
