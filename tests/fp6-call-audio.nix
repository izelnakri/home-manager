# The Fairphone 6's call audio, measured: the phone's own settings (modules/fairphone/
# call-audio-settings.nix: PipeWire's WebRTC echo canceller, imsd-media's gains and targets) in a
# simulated room and network, every program real:
#  - PipeWire and WirePlumber (a private session), the echo canceller loaded from the same settings;
#  - a speaker node and a microphone node in the phone's names (sos-fp6-speaker, sos-fp6-mic), the
#    session's defaults as callaudiod makes them in a call; a room between them, a filter-chain in
#    the graph (so the echo comes as soon as on the phone): what the speaker plays reaches the
#    microphone 50 ms later with 80 ms of reflections, 20 dB down (the bottom speaker beside the
#    microphone: worse than the phone's Voice Call mode), mixed with the near end's voice and a
#    little noise (fp6-call-audio/room-ir.py);
#  - imsd-media as in a call (imsd's environment), talking AMR-WB over loopback to a second
#    imsd-media as the network, which plays the far end's voice and decodes what the phone sends.
# Two voices (espeak-ng), far alone, near alone, both, far alone (fp6-call-audio/speech.py).
#
# It fails when the call sends clipped speech (imsd's own GAIN=10 did, every word), sends the echo
# back, drops the near end while the far end talks (the canceller muting it), plays at another
# gain than set, or doesn't go through the canceller (a smart filter: the call only follows the
# defaults). A headset (a second speaker and microphone) made the default mid-call must take the
# call, straight (it has its own echo cancelling), and the phone get it back after. And the test
# checks itself: the same call with GAIN=10, and a call pinned past the canceller to the raw
# devices, must fail.
#
#   nix build .#checks.aarch64-linux.fp6-call-audio     (~2 min; no VM, no KVM needed)
{ pkgs, overlay-unstable }:
let
  lib = pkgs.lib;
  settings = import ../modules/fairphone/call-audio-settings.nix;
  pipewire = pkgs.callPackage ../pkgs/fairphone-fp6/pipewire.nix { };  # the phone's daemon (its echo canceller)
  imsd = (pkgs.extend overlay-unstable).callPackage ../pkgs/imsd/imsd.nix { };
  py = pkgs.python3.withPackages (p: [ p.numpy p.scipy ]);
  conf = name: v: pkgs.writeText "${name}.conf" (builtins.toJSON v);
  echoCancel = conf "60-sos-echo-cancel" {
    "context.modules" = [{ name = "libpipewire-module-echo-cancel"; args = settings.echoCancel; }];
  };
  # The phone's speaker and microphone by their names (made by pw-cli in the script, so the
  # earpiece-to-speakerphone scene can remove and remake them, as callaudiod's profile switch
  # does on the phone): the speaker drives the graph; the microphone is fed by the room (below).
  speakerNode = builtins.toJSON {
    "factory.name" = "support.null-audio-sink"; "node.name" = "sos-fp6-speaker"; "node.description" = "Test speaker";
    "media.class" = "Audio/Sink"; "audio.position" = [ "FL" "FR" ]; "node.driver" = true; "priority.driver" = 2000;
    "object.linger" = true;
  };
  micNode = builtins.toJSON {
    "factory.name" = "support.null-audio-sink"; "node.name" = "sos-fp6-mic"; "node.description" = "Test microphone";
    "media.class" = "Audio/Source/Virtual"; "audio.position" = [ "MONO" ]; "object.linger" = true;
  };
  devices = conf "50-test-devices" {
    "context.objects" = [{
      factory = "adapter";
      args = {
        "factory.name" = "support.null-audio-sink";
        "node.name" = "test-headset";
        "node.description" = "Test headset";
        "media.class" = "Audio/Sink";
        "audio.position" = "MONO";
        "priority.session" = 1;
      };
    } {
      # The microphone's sound as it is (the room's output, as into the microphone), for the
      # analysis: anything recording the microphone itself gets the echo canceller in front.
      factory = "adapter";
      args = {
        "factory.name" = "support.null-audio-sink";
        "node.name" = "room-mic-tap";
        "media.class" = "Audio/Source/Virtual";
        "audio.position" = "MONO";
        "priority.session" = 0;
      };
    }];
    # The headset's microphone: what is played into headset-mic-in.
    "context.modules" = [{
      name = "libpipewire-module-loopback";
      args = {
        "node.description" = "Test headset microphone";
        "capture.props" = { "node.name" = "headset-mic-in"; "media.class" = "Audio/Sink"; "audio.position" = [ "MONO" ]; "priority.session" = 1; };
        "playback.props" = { "node.name" = "test-headset-mic"; "media.class" = "Audio/Source"; "audio.position" = [ "MONO" ]; "priority.session" = 1; };
      };
    }];
  };
  # The room: two inputs (left: the near end's voice, played in; right: the speaker, linked from
  # its monitor), the speaker through the echo path's impulse response, the two mixed into the
  # microphone node.
  room = conf "50-test-room" {
    "context.modules" = [{
      name = "libpipewire-module-filter-chain";
      args = {
        "node.description" = "Test room";
        "filter.graph" = {
          nodes = [
            { type = "builtin"; name = "echo"; label = "convolver"; config.filename = "@IR@"; }
            { type = "builtin"; name = "mix"; label = "mixer"; }
          ];
          links = [{ output = "echo:Out"; input = "mix:In 2"; }];
          inputs = [ "mix:In 1" "echo:In" ];
          outputs = [ "mix:Out" ];
        };
        "capture.props" = {
          "node.name" = "room-in";
          "media.class" = "Audio/Sink";
          "audio.position" = [ "FL" "FR" ];
          "priority.session" = 1;
        };
        # Into the microphone (below) by pw-link: the microphone a node of its own, outside the
        # room's link group, as the phone's (an ALSA node) is: WirePlumber puts no smart filter
        # in front of a node in a link group (the room's own source was: the canceller skipped).
        "playback.props" = {
          "node.name" = "room-out";
          "audio.position" = [ "MONO" ];
          "node.autoconnect" = false;
        };
      };
    }];
  };
  # Speakerphone's echo path (the earpiece-to-speakerphone scene): the loudspeaker into the
  # microphone, 10 dB above the earpiece's (as measured on the phone: receiver to voice profile),
  # on another path (20 ms). Silent until the scene links the speaker to it.
  room2 = conf "50-test-room2" {
    "context.modules" = [{
      name = "libpipewire-module-filter-chain";
      args = {
        "node.description" = "Test room, speakerphone";
        "filter.graph" = {
          nodes = [{ type = "builtin"; name = "echo"; label = "convolver"; config.filename = "@IR2@"; }];
        };
        "capture.props" = { "node.name" = "room2-in"; "media.class" = "Audio/Sink"; "audio.position" = [ "MONO" ]; "priority.session" = 1; };
        "playback.props" = { "node.name" = "room2-out"; "audio.position" = [ "MONO" ]; "node.autoconnect" = false; };
      };
    }];
  };
  env = lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "${k}=${v}") settings.imsdEnv);
  playGain = settings.imsdEnv.PLAY_GAIN or "1.0";
in
pkgs.runCommand "fp6-call-audio" {
  nativeBuildInputs = [ pipewire pkgs.wireplumber pkgs.dbus pkgs.espeak-ng pkgs.jq py imsd ];
} ''
  set -euo pipefail
  export HOME=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR/run PIPEWIRE_CONFIG_DIR=$TMPDIR/pw
  mkdir -p -m 700 $XDG_RUNTIME_DIR; mkdir -p $PIPEWIRE_CONFIG_DIR/pipewire.conf.d
  cp -r ${pipewire}/share/pipewire/. $PIPEWIRE_CONFIG_DIR/; chmod -R u+w $PIPEWIRE_CONFIG_DIR  # (the clients' configs too)
  cp ${echoCancel} $PIPEWIRE_CONFIG_DIR/pipewire.conf.d/60-sos-echo-cancel.conf
  cp ${devices} $PIPEWIRE_CONFIG_DIR/pipewire.conf.d/50-test-devices.conf
  sed "s|@IR@|$TMPDIR/room-ir.wav|" ${room} > $PIPEWIRE_CONFIG_DIR/pipewire.conf.d/50-test-room.conf
  sed "s|@IR2@|$TMPDIR/room-ir2.wav|" ${room2} > $PIPEWIRE_CONFIG_DIR/pipewire.conf.d/50-test-room2.conf

  espeak-ng -v en-us -s 150 -w near1.wav "Hello, this is the phone speaking. I am testing how clear my voice sounds at the other end of the call."
  espeak-ng -v en-us -s 150 -w near2.wav "Now we are both talking at once, and the other side should still hear every word I say."
  espeak-ng -v en+f3 -s 160 -w far1.wav "Hi there, can you hear me well? I am calling from far away to see if the echo comes back."
  espeak-ng -v en+f3 -s 160 -w far2.wav "I keep talking while you talk, so the echo canceller has to keep your voice and drop mine."
  espeak-ng -v en+f3 -s 160 -w far3.wav "And now I am alone again, after the double talk, one more time."
  python3 ${./fp6-call-audio/speech.py} . . 31 ${toString settings.speakerphoneMicBoostDb}
  python3 ${./fp6-call-audio/room-ir.py} $TMPDIR/room-ir.wav -20 near.s16 near2.s16
  python3 ${./fp6-call-audio/room-ir.py} $TMPDIR/room-ir2.wav -10 nearsw.s16 nearsw2.s16 20 2
  python3 ${./fp6-call-audio/room-ir.py} $TMPDIR/room-ir2.wav -10 nearsw0.s16 nearsw02.s16 20 2

  dbus-daemon --config-file=${pkgs.dbus}/share/dbus-1/session.conf --address=unix:path=$XDG_RUNTIME_DIR/bus --nofork --nopidfile &
  export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
  sleep 1
  pipewire > $TMPDIR/pipewire.log 2>&1 &
  sleep 1
  wireplumber > $TMPDIR/wireplumber.log 2>&1 &
  nid() { pw-dump | jq -r --arg n "$1" '.[] | select(.type=="PipeWire:Interface:Node" and .info.props["node.name"]==$n) | .id'; }
  # pw-link until it holds: a node just made has no ports for a moment (a link made then fails).
  link() { for i in $(seq 1 40); do pw-link "$1" "$2" 2>/dev/null && return 0; pw-link -l | grep -A8 "^$1" | grep -q "$2" && return 0; sleep 0.1; done; echo "test setup: no link $1 -> $2"; return 1; }
  devices_up() {
    pw-cli create-node adapter '${speakerNode}' >/dev/null; pw-cli create-node adapter '${micNode}' >/dev/null
    for i in $(seq 1 40); do [ -n "$(nid sos-fp6-speaker)" ] && [ -n "$(nid sos-fp6-mic)" ] && break; sleep 0.25; done
  }
  for i in $(seq 1 60); do [ -n "$(nid room-out)" ] && break; sleep 0.5; done
  devices_up
  for i in $(seq 1 60); do [ -n "$(nid sos-echo-cancel-source)" ] && [ -n "$(nid sos-fp6-mic)" ] && [ -n "$(nid room-in)" ] && [ -n "$(nid room-out)" ] && break; sleep 0.5; done
  [ -n "$(nid sos-echo-cancel-source)" ] || { cat $TMPDIR/pipewire.log $TMPDIR/wireplumber.log; exit 1; }
  # What callaudiod does when a call starts: the raw devices the defaults.
  wpctl set-default $(nid sos-fp6-speaker); wpctl set-default $(nid sos-fp6-mic)
  sleep 1
  # The speaker into the room (its right input); the speaker's channels carry the same mono call.
  pw-link sos-fp6-speaker:monitor_FL room-in:playback_FR
  pw-link room-out sos-fp6-mic
  pw-link room-out room-mic-tap
  pw-link room2-out sos-fp6-mic
  pw-link room2-out room-mic-tap


  # One call: the room, the phone's imsd-media (its environment as given), the network's.
  call() {
    local name=$1; shift
    local d=$TMPDIR/$name; mkdir -p $d
    pw-record --raw --rate 16000 --channels 1 --format s16 --target room-mic-tap -P '{ node.dont-move = true, node.dont-reconnect = true }' $d/mic.s16 &
    local rmic=$!
    pw-record --raw --rate 16000 --channels 1 --format s16 --target sos-fp6-speaker -P '{ stream.capture.sink = true }' $d/spk.s16 &
    local rspk=$!
    pw-record --raw --rate 16000 --channels 1 --format s16 --target sos-echo-cancel-source $d/aec.s16 &
    local raec=$!
    pw-play --raw --rate 16000 --channels 2 --format s16 --target room-in ''${NEAR:-near2.s16} &
    local voice=$!
    (sleep 12; pw-link -l > $d/links.txt) &
    # Earpiece to speakerphone at 21 s: the speaker and microphone nodes go and come back (the
    # card's profile switched), the speaker into speakerphone's room from then on.
    [ -z "''${MODESW:-}" ] || (sleep 21; pw-cli destroy $(nid sos-fp6-speaker) >/dev/null; pw-cli destroy $(nid sos-fp6-mic) >/dev/null
      devices_up
      link sos-fp6-speaker:monitor_FL room2-in:playback_MONO; link room-out sos-fp6-mic; link room2-out sos-fp6-mic
      sleep 2; pw-link -l > $d/links-switch.txt) &
    [ -z "''${SWITCH:-}" ] || (sleep 11; wpctl set-default $(nid test-headset); wpctl set-default $(nid test-headset-mic);
      sleep 9.5; wpctl set-default $(nid sos-fp6-speaker); wpctl set-default $(nid sos-fp6-mic);
      sleep 2.5; pw-link -l > $d/links-back.txt; pw-metadata 0 > $d/defaults-back.txt) &
    if [ -n "''${SWITCH:-}" ]; then
      pw-record --raw --rate 16000 --channels 1 --format s16 --target test-headset -P '{ stream.capture.sink = true, node.dont-move = true, node.dont-reconnect = true }' $d/headset-spk.s16 & local rhs=$!
      pw-play --raw --rate 16000 --channels 1 --format s16 --target headset-mic-in near.s16 & local hvoice=$!
    fi
    sleep 0.3
    env -i PATH="$PATH" HOME=$HOME XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR "$@" \
      MIC=1 PLAY=1 PCM_DUMP=1 CODEC=AMR-WB OCTET_ALIGN=1 AMR_MODE=2 DTX=0 MEDIA_TIMEOUT=60 \
      imsd-media 127.0.0.1 40000 127.0.0.1 40002 107 ''${SECS:-28} $d/dut > $d/dut.log 2>&1 &
    local dut=$!
    sleep 0.3
    env -i PATH="$PATH" HOME=$HOME MIC=1 MIC_SRC=$TMPDIR/far.s16 PLAY=0 PCM_DUMP=1 GAIN=1.0 \
      CODEC=AMR-WB OCTET_ALIGN=1 AMR_MODE=2 DTX=0 MEDIA_TIMEOUT=60 \
      imsd-media 127.0.0.1 40002 127.0.0.1 40000 107 $(( ''${SECS:-28} - 1 )) $d/peer > $d/peer.log 2>&1 || true
    wait $dut || true
    kill $voice $rmic $rspk $raec ''${rhs:-} ''${hvoice:-} 2>/dev/null || true
    wait $rmic $rspk $raec 2>/dev/null || true
    # Through the canceller: the call's player feeds its sink, its recorder reads its source (with
    # the test's own of it), and no recorder reads the microphone past it.
    readers() { awk -v n="$1" '$0 == n {f=1; next} /^[^ ]/ {f=0} f && /pw-record/' $d/links.txt | wc -l; }
    feeders() { awk -v n="$1" '$0 == n {f=1; next} /^[^ ]/ {f=0} f && /pw-play/' $d/links.txt | wc -l; }
    local through=false
    [ "$(readers sos-fp6-mic:capture_MONO)" = 0 ] && [ "$(readers sos-echo-cancel-source:capture_MONO)" = 2 ] \
      && [ "$(feeders sos-echo-cancel-sink:playback_FL)" = 1 ] && through=true
    echo "-- the raw microphone's recorders: $(readers sos-fp6-mic:capture_MONO), the canceller's: $(readers sos-echo-cancel-source:capture_MONO)"
    python3 ${./fp6-call-audio/analyze.py} $d $TMPDIR/near.s16 $TMPDIR/far.s16 "$PLAY_GAIN_USED" \
      | jq --argjson t $through '. + {through_canceller: $t}' | tee $d/result.json
  }
  # The verdict on one call's numbers ("pass" or the failures).
  verdict() {
    jq -r --argjson g "$(jq .downlink_gain_expected_db $1)" '
      [ (if .through_canceller | not then "the call went past the echo canceller" else empty end),
        (if .uplink_clipped_pct >= 0.05 then "the call sent clipped speech (\(.uplink_clipped_pct)% of samples)" else empty end),
        (if .uplink_level_db < -36 or .uplink_level_db > -10 then "the near end sent at \(.uplink_level_db) dBFS" else empty end),
        (if .echo_removed_db < 25 then "the echo came back (\(.echo_removed_db) dB removed, 25 wanted)" else empty end),
        (if .double_talk_kept_db < -8 then "the near end went under while the far end talked (\(.double_talk_kept_db) dB)" else empty end),
        (if (.downlink_gain_db - $g | fabs) > 1.5 then "played at \(.downlink_gain_db) dB, \($g) set" else empty end),
        (if .speaker_clipped_pct >= 0.05 then "the speaker clipped (\(.speaker_clipped_pct)%)" else empty end)
      ] | if length == 0 then "pass" else join("; ") end' $1
  }

  echo "== the phone's settings: ${env}"
  PLAY_GAIN_USED=${playGain} call settings ${env}
  v=$(verdict $TMPDIR/settings/result.json); echo "verdict: $v"
  [ "$v" = pass ] || { echo "FAIL: $v"; exit 1; }

  echo "== the check of the check: imsd's own GAIN=10"
  PLAY_GAIN_USED=${playGain} call gain10 ${env} GAIN=10
  v=$(verdict $TMPDIR/gain10/result.json); echo "verdict: $v"
  echo "$v" | grep -q "clipped speech" || { echo "FAIL: GAIN=10 went unnoticed"; exit 1; }

  echo "== a headset made the default mid-call (11 s), the phone again after (20.5 s)"
  SWITCH=1 PLAY_GAIN_USED=${playGain} call headset ${env}
  python3 ${./fp6-call-audio/headset.py} $TMPDIR/headset 11 20.5 | tee $TMPDIR/headset/switch.json
  v=$(jq -r '[ (if .on_headset_headset_db < -40 then "no move to the headset (\(.on_headset_headset_db) dB there)" else empty end),
              (if .on_headset_phone_db > -60 then "the phone speaker kept playing with the headset on (\(.on_headset_phone_db) dB)" else empty end),
              (if .on_headset_uplink_db < -45 then "no headset microphone in the call (\(.on_headset_uplink_db) dB)" else empty end),
              (if .back_phone_db < -40 then "no move back to the phone (\(.back_phone_db) dB there)" else empty end),
              (if .back_headset_db > -60 then "the headset kept playing after (\(.back_headset_db) dB)" else empty end)
            ] | if length == 0 then "pass" else join("; ") end' $TMPDIR/headset/switch.json)
  echo "verdict: $v"
  [ "$v" = pass ] || { echo "FAIL: $v"; exit 1; }

  # Earpiece to speakerphone mid-call; its verdict ("pass" or the failures).
  modeswitch() {
    local name=$1 near=$2
    MODESW=1 NEAR=$near SECS=32 PLAY_GAIN_USED=${playGain} call $name ${env} >/dev/null
    python3 ${./fp6-call-audio/modeswitch.py} $TMPDIR/$name 21 > $TMPDIR/$name/switch.json
    cat $TMPDIR/$name/switch.json >&2
    local relinked=false
    grep -A3 "^echo-cancel-playback:output_FL" $TMPDIR/$name/links-switch.txt | grep -q "sos-fp6-speaker:playback_FL" \
      && grep -A3 "^sos-fp6-mic:capture_MONO" $TMPDIR/$name/links-switch.txt | grep -q "echo-cancel-capture" && relinked=true
    jq -r --argjson r $relinked '[ (if $r | not then "the echo canceller lost the remade devices" else empty end),
        (if .echo_path_after_db - .echo_path_before_db < 6 then "test setup: no louder echo after the switch (\(.echo_path_before_db) -> \(.echo_path_after_db) dB)" else empty end),
        (if .echo_removed_first_2s_db < 15 then "echo in the 2 s after the switch (\(.echo_removed_first_2s_db) dB removed, 15 wanted)" else empty end),
        (if .echo_removed_after_db < 25 then "the echo after the switch (\(.echo_removed_after_db) dB removed, 25 wanted)" else empty end),
        (if .near_sent_first_s_db < -7 then "the near end \(.near_sent_first_s_db) dB in its first second on the table (-7 at most)" else empty end),
        (if .near_sent_settled_db < -3 then "the near end \(.near_sent_settled_db) dB on the table, settled (-3 at most)" else empty end)
      ] | if length == 0 then "pass" else join("; ") end' $TMPDIR/$name/switch.json
  }
  echo "== earpiece to speakerphone mid-call (21 s): the devices remade, the echo 10 dB up, the near end 10 dB down (+${toString settings.speakerphoneMicBoostDb} dB speakerphone's microphone)"
  v=$(modeswitch modeswitch nearsw2.s16); echo "verdict: $v"
  [ "$v" = pass ] || { echo "FAIL: $v"; exit 1; }
  # Back to the earpiece's room for what follows: the devices remade again, the speaker into the
  # first room only (was: still into speakerphone's, a louder echo from the start).
  rooms_reset() {
    pw-cli destroy $(nid sos-fp6-speaker) >/dev/null; pw-cli destroy $(nid sos-fp6-mic) >/dev/null
    devices_up
    link sos-fp6-speaker:monitor_FL room-in:playback_FR; link room-out sos-fp6-mic; link room2-out sos-fp6-mic
    sleep 1
  }
  rooms_reset
  echo "== the check of the check: speakerphone without its microphone boost"
  v=$(modeswitch modeswitch0 nearsw02.s16); echo "verdict: $v"
  echo "$v" | grep -q "on the table, settled" || { echo "FAIL: speakerphone 10 dB quieter went unnoticed"; exit 1; }
  rooms_reset

  # The canceller turned off (WirePlumber's own switch, the filters metadata): the call goes to
  # the devices straight, and the echo with it.
  echo "== the check of the check: the echo canceller disabled"
  for n in sos-echo-cancel-source sos-echo-cancel-sink; do pw-metadata -n filters $(nid $n) filter.smart.disabled true >/dev/null; done
  sleep 1
  PLAY_GAIN_USED=${playGain} call raw ${env}
  v=$(verdict $TMPDIR/raw/result.json); echo "verdict: $v"
  echo "$v" | grep -q "echo came back" || { echo "FAIL: a call past the echo canceller went unnoticed"; exit 1; }

  mkdir -p $out; for c in settings gain10 raw; do cp $TMPDIR/$c/result.json $out/$c.json; done
  cp $TMPDIR/headset/switch.json $out/headset.json
  cp $TMPDIR/modeswitch/switch.json $out/modeswitch.json
''
