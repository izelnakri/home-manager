# sos-fp6-call-guard (modules/fairphone/sleep.nix): awake while a call could come that doesn't wake
# the phone. A VoLTE call wakes it (IPA); a 2G/3G call is announced over glink, which doesn't. So:
# imsd not registered, the modem on a network and 2G/3G allowed, for SOS_GUARD_AFTER s: a sleep
# inhibitor until VoLTE is back (or no network, or 4G/5G only). With imsd the modem is 4G/5G only
# (fp6-carrier.py: a 2G/3G call has no sound on this phone): then it never holds, as no call comes
# without VoLTE and staying awake would only drain the battery. tests/fp6-quiet-wake.nix runs it.
#   SOS_GUARD_POLL (30 s), SOS_GUARD_AFTER (90 s): the tests' timings.
poll=${SOS_GUARD_POLL:-30} after=${SOS_GUARD_AFTER:-90}
log() { logger -t sos-fp6-call-guard "$*"; }
now() { date +%s.%N; }
hold=""; since=""
while true; do
  volte=$(timeout 5 busctl --system --json=short call net.catcrafts.IMS1 /net/catcrafts/IMS1 net.catcrafts.IMS1 GetStatus 2>/dev/null | grep -c '"registered":{"type":"b","data":true}' || true)
  m=$(timeout 5 mmcli -m any -K 2>/dev/null || true)
  st=$(awk -F': ' '/^modem.generic.state  / { print $2; exit }' <<<"$m")
  case "$st" in registered|connected|connecting|disconnecting|searching) net=1 ;; *) net=0 ;; esac
  cs=$(grep -E '^modem.generic.current-modes' <<<"$m" | head -1 | grep -cE 'allowed:.*[23]g' || true)
  # Was: if [ "$volte" = 0 ] && [ "$net" = 1 ]; then
  if [ "$volte" = 0 ] && [ "$net" = 1 ] && [ "$cs" = 1 ]; then
    since=${since:-$(now)}
    if [ -z "$hold" ] && awk -v a="$(now)" -v b="$since" -v t="$after" 'BEGIN { exit !(a - b >= t) }'; then
      systemd-inhibit --what=sleep --who=sos-fp6-call-guard --why="No VoLTE: a call would come over the modem's control channel, which doesn't wake the phone" --mode=block sleep infinity &
      hold=$!
      log "no VoLTE registration for ${after} s (modem: $st): staying awake so calls ring"
    fi
  else
    since=""
    if [ -n "$hold" ]; then
      # (Its child first: systemd-inhibit then ends by itself, nothing left behind. Under set -e,
      # wait's status for an ended process must not end the script.)
      pkill -P "$hold" 2>/dev/null || true; wait "$hold" 2>/dev/null || true; hold=""
      log "VoLTE registered again (or no network, or 4G/5G only): sleep allowed"
    fi
  fi
  sleep "$poll"
done
