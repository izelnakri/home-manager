# sos-fp6-wake-reason: a sleep hook (modules/fairphone/sleep.nix). Which wakeup sources fired, from
# the kernel's per-source counters (this kernel has no pm_wakeup_irq), logged at every wake. A
# timer's wake (the RTC, and nothing but timer machinery with it) is quiet: $RUN/sos-fp6-quiet-wake,
# and sos-fp6-quiet-wake.service does the rest. Every wake's kind goes to $RUN/sos-fp6-wake.decided
# (quiet | user): mobile data's and Bluetooth's return wait for it (not a fixed delay).
# tests/fp6-quiet-wake.nix runs it on fake counters.
#   $1: pre | post (systemd-sleep's)
#   SOS_WAKEUP (/sys/class/wakeup), SOS_RUN (/run): the tests' directories.
WAKEUP=${SOS_WAKEUP:-/sys/class/wakeup}
RUN=${SOS_RUN:-/run}
quiet=$RUN/sos-fp6-quiet-wake

counts() {
  for w in "$WAKEUP"/wakeup*; do
    [ -e "$w/name" ] || continue
    printf '%s\t%s\n' "$(cat "$w/name" 2>/dev/null)" "$(cat "$w/event_count" 2>/dev/null)"
  done
}

case "$1" in
  pre)
    rm -f "$quiet" "$RUN/sos-fp6-wake.decided"
    counts > "$RUN/sos-fp6-wake.counts"
    ;;
  post)
    fired=$(counts | awk -F'\t' 'NR == FNR { c[$1] = $2; next } ($1 in c) && $2 > c[$1] { print $1 }' "$RUN/sos-fp6-wake.counts" - | sort -u | paste -sd, -)
    # A timer's wake: the RTC fired, and nothing but timer machinery with it. The power key
    # (pon@1300:pwrkey), a call (3f40000.ipa), a charger (qcom-battmgr-usb/wls), a nameless
    # source: a wake for the user.
    timer=0; other=0
    while IFS= read -r n; do
      case "$n" in
        *rtc*) timer=1 ;;
        # (timer machinery; and what any resume counts: the microSD the root is on, the
        # battery's status. 2026-12-15: rtc, eventpoll, mmc0, [timerfd], qcom-battmgr-bat)
        alarmtimer*|"[timerfd]"|eventpoll|mmc[0-9]*|qcom-battmgr-bat) ;;
        *) other=1 ;;
      esac
    done < <(echo "$fired" | tr ',' '\n' | grep -v '^$')
    # (Off for sos-fp6-check --suspend's own measurement.)
    if [ "$timer" = 1 ] && [ "$other" = 0 ] && [ ! -e "$RUN/sos-fp6-quiet-wake.off" ]; then
      touch "$quiet"; echo quiet > "$RUN/sos-fp6-wake.decided"
      systemctl start --no-block sos-fp6-quiet-wake.service
      logger -t sos-fp6-sleep "woke by: $fired (a timer: quiet wake, the screen stays as it was)"
    else
      echo user > "$RUN/sos-fp6-wake.decided"
      logger -t sos-fp6-sleep "woke by: ${fired:-nothing counted}"
    fi
    ;;
esac
exit 0
