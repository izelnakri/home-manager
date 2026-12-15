# sos-fp6-quiet-wake (modules/fairphone/sleep.nix): after a quiet wake (a timer's), ModemManager
# takes in the texts the modem kept, then the phone goes back to sleep: unless the screen is on, a
# charger is in, sound plays, or something blocks sleep (named in the log). Otherwise mobile data
# and Bluetooth come back. tests/fp6-quiet-wake.nix runs it with stand-ins for the peers.
#   SOS_RUN (/run), SOS_POWER_SUPPLY (/sys/class/power_supply), SOS_ASOUND (/proc/asound),
#   SOS_SETTLE (2 s), SOS_SOUND (2 s), SOS_SMS_TRIES (20): the tests' directories and timings.
RUN=${SOS_RUN:-/run}
PS=${SOS_POWER_SUPPLY:-/sys/class/power_supply}
SND=${SOS_ASOUND:-/proc/asound}
log() { logger -t sos-fp6-sleep "$*"; }

# (ModemManager takes the modem's news in after the resume. Was 6 s: mobile data's and Bluetooth's
# return ran at 4 s and had to see the mark first; they wait for the wake's kind now.)
# Was: sleep 6
sleep "${SOS_SETTLE:-2}"
# What the modem kept: ModemManager reads each text, Chats stores it and deletes it there.
texts=0
for _ in $(seq "${SOS_SMS_TRIES:-20}"); do
  timeout 5 mmcli -m any --messaging-list-sms 2>/dev/null | grep -q "(received)" || break
  texts=1; sleep 1
done
# (a new text's sound; only when one came. Was: always 2 s)
[ "$texts" = 0 ] || sleep "${SOS_SOUND:-2}"
sess=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$4 == "seat0" { print $2 " " $3; exit }')
screen=""
if [ -n "$sess" ]; then
  uid=${sess%% *}; user=${sess#* }
  screen=$(runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/"$uid"/bus \
    busctl --user get-property org.gnome.Mutter.DisplayConfig /org/gnome/Mutter/DisplayConfig \
    org.gnome.Mutter.DisplayConfig PowerSaveMode 2>/dev/null | awk '{ print $2 }')
fi
ac=$(cat "$PS"/*/online 2>/dev/null | grep -c '^1' || true)
[ ! -e "$RUN/sos-fp6-quiet-wake.as-on-battery" ] || ac=0 # (sos-fp6-check --sms-sleep, on the charger)
playing=$(cat "$SND"/card*/pcm*p/sub*/status 2>/dev/null | grep -c "state: RUNNING" || true)
rm -f "$RUN/sos-fp6-quiet-wake"
refused=""
if [ -n "$screen" ] && [ "$screen" != 0 ] && [ "$ac" = 0 ] && [ "$playing" = 0 ]; then
  # Whoever blocks sleep keeps the phone awake (sos-fp6-call-guard, a download, a call).
  # Checked here: systemctl's own check (--check-inhibitors=yes) also refused whenever
  # anyone was logged in over SSH, and root's suspend without it passes over blockers.
  # Was: systemctl suspend --check-inhibitors=yes 2>/dev/null
  blockers=$(busctl --json=short call org.freedesktop.login1 /org/freedesktop/login1 \
      org.freedesktop.login1.Manager ListInhibitors 2>/dev/null |
    jq -r '.data[0][] | select(.[3] == "block" and (.[0] | split(":") | index("sleep"))) | .[1]' |
    paste -sd, -)
  if [ -n "$blockers" ]; then
    refused=", sleep blocked by: $blockers"
  elif refused=$(systemctl suspend --check-inhibitors=no 2>&1); then
    log "quiet wake: back to sleep"
    exit 0
  else
    refused=", suspend refused: $(echo "$refused" | head -1)"
  fi
fi
log "quiet wake: staying awake (screen power: ${screen:-unknown}, charger: $ac, playing: $playing$refused)"
echo awake > "$RUN/sos-fp6-wake.decided" # (so mobile data's and Bluetooth's return go ahead)
systemctl start --no-block sos-fp6-data-back.service sos-fp6-bt-back.service
