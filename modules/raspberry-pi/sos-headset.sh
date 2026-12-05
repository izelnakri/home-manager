# sos-headset [status|music|mic|test] [MAC]: Bluetooth headphones' two modes, by hand.
#   status   connected?, which mode, what's the default output/input
#   music    A2DP: good sound, no microphone (what headphones use by default)
#   mic      headset mode (HFP): microphone on (calls, Brave), sound in phone quality
#   test     guided check: a chime in the headphones, then 5 s recorded and played back
# Default MAC: the JBL Tune Beam 2 (hosts/izels-pi4: sos.bluetooth.autoPair). Bluetooth
# headphones are the default output (and their mic the default input) while connected
# (audio.nix: priority.session), so apps like Brave use them without choosing.
# Tested without headphones: tests/sos-headset.nix (fake bluetoothctl/wpctl/pw-*).
# Env: SOS_AUDIO_SOUND (the chime), SOS_AUDIO_SECONDS (recording, 5), SOS_AUDIO_WAIT (90 s).
set -u
cmd=${1:-status}
mac=${2:-78:20:2E:0C:40:FC}
u=${mac//:/_}
sound=${SOS_AUDIO_SOUND:?}
secs=${SOS_AUDIO_SECONDS:-5}
wait=${SOS_AUDIO_WAIT:-90}

connected() { bluetoothctl info "$mac" 2>/dev/null | grep -q "Connected: yes"; }
wait_connected() {
  connected && return
  echo "Headphones $mac not connected."
  echo "Disconnect them from the Quest/phone, then put them in pairing mode. Waiting up to $wait s..."
  for _ in $(seq $(( (wait + 1) / 2 ))); do connected && return; sleep 2; done
  echo "Still not connected. Try: bt-pair \"JBL Tune Beam 2\"   (log: journalctl -u bt-autopair -f)"
  exit 1
}
node() { wpctl status --name | grep -m1 "$1" | grep -o '[0-9]\+\.' | head -1 | tr -d .; } # name -> id
card() {
  local id=""
  for _ in $(seq 10); do id=$(node "bluez_card.$u"); [ -n "$id" ] && break; sleep 1; done
  [ -n "$id" ] || { echo "PipeWire doesn't see them (systemctl --user status wireplumber)"; exit 1; }
  echo "$id"
}
profile() { # card id, name -> profile index: that exact name, else the first starting with it
  # (headset-head-unit = wideband mSBC, preferred over headset-head-unit-cvsd; a2dp-sink over
  # a2dp-sink-sbc...). Indexes are opaque (e.g. 196865): always look them up.
  pw-cli enum-params "$1" EnumProfile 2>/dev/null | awk -v want="$2" '
    /Profile:index/ { getline; idx = $2 }
    /Profile:name/  { getline; gsub(/"/, "", $2)
                      if ($2 == want) { exact = idx } else if (!first && index($2, want) == 1) { first = idx } }
    END { print (exact != "" ? exact : first) }'
}
music() {
  local id a2dp sink; id=$(card); a2dp=$(profile "$id" a2dp-sink)
  [ -n "$a2dp" ] && wpctl set-profile "$id" "$a2dp"; sleep 2
  sink=$(node "bluez_output.$u"); [ -n "$sink" ] && wpctl set-default "$sink"
}
mic() {
  local id hfp src sink; id=$(card); hfp=$(profile "$id" headset-head-unit)
  [ -n "$hfp" ] || { echo "These headphones offer no headset (microphone) mode."; return 1; }
  wpctl set-profile "$id" "$hfp"; sleep 3
  src=$(node "bluez_input.$u"); [ -n "$src" ] && wpctl set-default "$src"
  sink=$(node "bluez_output.$u"); [ -n "$sink" ] && wpctl set-default "$sink"
}

case "$cmd" in
  status)
    if ! connected; then echo "not connected ($mac)"; exit 1; fi
    if [ -n "$(node "bluez_input.$u")" ]; then echo "connected, headset mode (microphone on)"
    else echo "connected, music mode (no microphone; sos-headset mic)"; fi
    wpctl status --name | sed -n '/Audio/,/Video/p' | grep -E '^\s*│\s+\*' | sed 's/^[ │]*\*/default:/'
    ;;
  music) wait_connected; music; echo "music mode: sound in full quality, no microphone" ;;
  mic) wait_connected; mic && echo "headset mode: microphone on (sos-headset music to switch back)" ;;
  test)
    wait_connected
    echo "connected: $(bluetoothctl info "$mac" | sed -n 's/^\s*Name: //p')"
    echo; echo "1/3  Sound: you should hear a chime in the headphones."
    music
    for _ in 1 2 3; do pw-play "$sound"; done
    read -rp "     Heard it? [y/n] " heard
    echo; echo "2/3  Microphone: switching to headset mode (lower quality, normal for Bluetooth calls)."
    voice="-"
    if mic; then
      out=$(mktemp --suffix=.wav)
      echo "     Speak now: recording $secs seconds..."
      timeout "$secs" pw-record "$out"
      echo "     Playing it back..."
      pw-play "$out"
      read -rp "     Heard your voice? [y/n] " voice
      rm -f "$out"
    fi
    echo; echo "3/3  Back to music mode."
    music
    echo; echo "result: sound=${heard:-?} microphone=${voice:-?}"
    ;;
  *) echo "usage: sos-headset [status|music|mic|test] [MAC]" >&2; exit 2 ;;
esac
