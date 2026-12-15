# bt-keepalive: keep the Pi's Bluetooth on, by itself (modules/raspberry-pi/bt-keepalive.nix).
# Every $INTERVAL s: adapter there but not powered -> rfkill unblock + power on. Power-on fails
# (the BCM4345 hung: "hci0: hardware error 0x00", "HCI Reset failed: -110") -> restart the chip
# by reloading its UART driver (fresh firmware), at most once per $RELOAD_EVERY s, then re-apply
# the headset-mic routing and restart the pairing service. No adapter at all (VMs): idle.
# CHIP_RESTART=rfkill (the Fairphone): power-cycle the chip through rfkill instead (block, wait,
# unblock: its driver powers it off and loads its firmware again). Reloading hci_uart there
# crashed the kernel (hci_qca's qca_close removes a debugfs folder already freed with the
# adapter, 2026-12-14) and left Bluetooth dead until a reboot.
# HOLD_FILE (the Fairphone: the sleep hook's /run/sos-fp6-bt-off): while it exists, Bluetooth is
# off on purpose (a sleep, a quiet wake): left alone. (2026-12-15: it powered Bluetooth on at every
# quiet wake, undoing the sleep hook's pause.)
# Tools come from $PATH; tests/sos-bt-keepalive.nix runs this against fakes.
set -u
interval=${INTERVAL:-20}
reload_every=${RELOAD_EVERY:-120}
rounds=${ROUNDS:-0} # 0 = forever (tests: a few)
last_reload=-100000
chip_restart=${CHIP_RESTART:-reload}
restart_chip() {
  case $chip_restart in
    rfkill) rfkill block bluetooth; sleep 3; rfkill unblock bluetooth ;;
    *) modprobe -r hci_uart && sleep 2 && modprobe hci_uart ;;
  esac
}
powered() { bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; }
n=0
while true; do
  # Was: if [ -e "${SYSFS_HCI:-/sys/class/bluetooth/hci0}" ] && ! powered; then
  if [ -n "${HOLD_FILE:-}" ] && [ -e "$HOLD_FILE" ]; then
    : # (off on purpose)
  elif [ -e "${SYSFS_HCI:-/sys/class/bluetooth/hci0}" ] && ! powered; then
    echo "Bluetooth is off: powering it on"
    rfkill unblock bluetooth 2>/dev/null
    bluetoothctl power on >/dev/null 2>&1
    sleep 3
    if powered; then
      echo "Bluetooth on"
    elif [ $((SECONDS - last_reload)) -ge "$reload_every" ]; then
      if [ "$chip_restart" = rfkill ]; then how="power-cycling it through rfkill"; else how="reloading hci_uart"; fi
      echo "power on failed (controller hung): restarting the chip ($how)"
      last_reload=$SECONDS
      # Was: modprobe -r hci_uart && sleep 2 && modprobe hci_uart
      restart_chip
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
