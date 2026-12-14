# sos-fp6-modem-guard: ModemManager has the modem whenever the modem itself runs.
#
# 2026-12-14, after suspend cycles: the modem's processor stayed up ("running"), ModemManager's
# re-probe after a resume failed ("couldn't reset QMI port 'qrtr0'") and it listed no modem; nothing
# tried again, imsd gave up ("no modem after 120 s"), and callers heard "busy" for over 10 minutes.
# A ModemManager restart brought it back in seconds (5G, VoLTE registered).
#
# So: every INTERVAL seconds, if a remoteproc named "modem" is running and `mmcli -L` lists no modem
# MISSES times in a row, restart ModemManager (at most once per BACKOFF seconds: a modem that never
# comes back isn't restarted in a loop), then start imsd again if it gave up meanwhile.
# Stand-ins for a test: PATH (mmcli, systemctl), RPROC (the remoteproc class directory).
set -u
INTERVAL=${INTERVAL:-20} MISSES=${MISSES:-3} BACKOFF=${BACKOFF:-300}
RPROC=${RPROC:-/sys/class/remoteproc}

modem_running() {
  local r
  for r in "$RPROC"/*; do
    [ "$(cat "$r/name" 2>/dev/null)" = modem ] && [ "$(cat "$r/state" 2>/dev/null)" = running ] && return 0
  done
  return 1
}
modem_listed() { mmcli -L 2>/dev/null | grep -q '/Modem/'; }

misses=0 last=-$BACKOFF lost=
while :; do
  if ! modem_running; then
    misses=0 # (the modem off or restarting: its own business, not ModemManager's)
  elif modem_listed; then
    [ -z "$lost" ] || echo "the modem is back"
    misses=0 lost=
  else
    misses=$((misses + 1))
    if [ "$misses" -eq "$MISSES" ]; then
      now=$SECONDS
      if [ $((now - last)) -ge "$BACKOFF" ]; then
        echo "the modem runs but ModemManager lists none ($MISSES looks, $INTERVAL s apart): restarting ModemManager"
        last=$now
        systemctl restart ModemManager.service || echo "the restart failed"
        # imsd waits 120 s for a modem, then fails; start it again (a no-op if it's running).
        systemctl reset-failed imsd.service 2>/dev/null || true
        systemctl start --no-block imsd.service 2>/dev/null || true
      else
        echo "still no modem; the last restart was $((now - last)) s ago (next after $BACKOFF s)"
      fi
      misses=0 lost=1
    fi
  fi
  sleep "$INTERVAL"
done
