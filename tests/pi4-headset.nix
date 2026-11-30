# Fast tier (seconds, no VM, no headphones): pi4-headset (and pi4-audio-test) against fake headphones.
# Only the commands it talks to are faked, with just enough state to catch wrong calls:
#   bluetoothctl  "Connected: yes" only from the 3rd poll on (pairing takes a moment)
#   wpctl         status --name lists bluez_card/bluez_output always, bluez_input only in the
#                 headset profile; set-profile/set-default only accept the headphones' ids
#   pw-cli        the profile list real BlueZ headphones report (several a2dp/headset entries)
#   pw-play       must play an existing file to the headphones' output
#   pw-record     only works with the headphones' mic as default input in the headset profile
# Scenarios: headphones connect -> chime, recording, playback, back to music mode; and
# headphones never show up -> a clear hint and exit 1 (quickly).
#
#   nix build .#checks.x86_64-linux.pi4-headset -L      (part of make pi4-test-fast)
{ pkgs }:
let
  tool = pkgs.callPackage ../modules/raspberry-pi/pi4-headset.nix { };
  fake = name: body: pkgs.writeShellScript name ''
    set -u
    echo "${name} $*" >> "$STATE/calls"
    ${body}
  '';
  fakes = pkgs.runCommand "fake-headphones" { } ''
    mkdir -p $out/bin
    ln -s ${fake "bluetoothctl" ''
      [ "$1" = info ] || exit 0
      n=$(( $(cat "$STATE/polls" 2>/dev/null || echo 0) + 1 )); echo $n > "$STATE/polls"
      if [ -e "$STATE/never" ] || [ $n -lt 3 ]; then echo "Device $2"; echo "	Connected: no"; exit 0; fi
      printf 'Device %s (public)\n\tName: JBL Tune Beam 2\n\tPaired: yes\n\tConnected: yes\n' "$2"
    ''} $out/bin/bluetoothctl
    ln -s ${fake "wpctl" ''
      prof=$(cat "$STATE/profile" 2>/dev/null || echo off)
      case "$1" in
        status)
          echo "Audio"; echo " ├─ Devices:"
          echo " │      61. bluez_card.78_20_2E_0C_40_FC  [bluez5]"
          echo " │      51. alsa_card.platform-fef00700.hdmi [alsa]"
          echo " ├─ Sinks:"
          echo " │  *   45. alsa_output.platform-fef00700.hdmi.hdmi-stereo [vol: 0.40]"
          [ "$prof" != off ] && echo " │      70. bluez_output.78_20_2E_0C_40_FC.1 [vol: 0.50]"
          echo " ├─ Sources:"
          [ "$prof" = hfp ] && echo " │      71. bluez_input.78_20_2E_0C_40_FC.0 [vol: 1.00]"
          true ;;
        set-profile)
          [ "$2" = 61 ] || { echo "BAD set-profile id $2" >> "$STATE/errors"; exit 1; }
          # indexes as listed by the fake pw-cli: 1 a2dp-sink-sbc, 2 a2dp-sink, 3 cvsd, 4 mSBC
          case "$3" in 1|2) echo a2dp ;; 3|4) echo hfp ;; 0) echo off ;; *) echo "BAD profile $3" >> "$STATE/errors"; exit 1 ;; esac > "$STATE/profile"
          echo "$3" > "$STATE/profile-index" ;;
        set-default)
          case "$2" in 70) echo "$2" > "$STATE/sink" ;; 71) echo "$2" > "$STATE/source" ;;
            *) echo "BAD set-default $2" >> "$STATE/errors"; exit 1 ;; esac ;;
      esac
    ''} $out/bin/wpctl
    ln -s ${fake "pw-cli" ''
      [ "$1 $2 $3" = "enum-params 61 EnumProfile" ] || { echo "BAD pw-cli $*" >> "$STATE/errors"; exit 1; }
      i=0  # (real order: sbc before plain a2dp-sink, cvsd before plain headset-head-unit)
      for name in off a2dp-sink-sbc a2dp-sink headset-head-unit-cvsd headset-head-unit; do
        printf '  Object: size 344, type Spa:Pod:Object:Param:Profile (262150), id Spa:Enum:ParamId:EnumProfile (8)\n'
        printf '    Prop: key Spa:Pod:Object:Param:Profile:index (1), flags 00000000\n      Int %s\n' $i
        printf '    Prop: key Spa:Pod:Object:Param:Profile:name (2), flags 00000000\n      String "%s"\n' $name
        i=$((i + 1))
      done
    ''} $out/bin/pw-cli
    ln -s ${fake "pw-play" ''
      [ -s "$1" ] || { echo "BAD pw-play: no file $1" >> "$STATE/errors"; exit 1; }
      [ "$(cat "$STATE/sink" 2>/dev/null)" = 70 ] || { echo "BAD pw-play not to the headphones" >> "$STATE/errors"; exit 1; }
      echo "played $(basename "$1") in $(cat "$STATE/profile")" >> "$STATE/heard"
    ''} $out/bin/pw-play
    ln -s ${fake "pw-record" ''
      [ "$(cat "$STATE/profile")" = hfp ] && [ "$(cat "$STATE/source" 2>/dev/null)" = 71 ] ||
        { echo "BAD pw-record: not from the headset mic" >> "$STATE/errors"; exit 1; }
      echo "RIFF fake voice" > "$1"
      exec ${pkgs.coreutils}/bin/sleep 30 # until `timeout` stops it, like a real recording
    ''} $out/bin/pw-record
    ln -s ${fake "sleep" "true"} $out/bin/sleep # the script's settle pauses: instant here
  '';
in
pkgs.runCommand "pi4-headset-check" { nativeBuildInputs = [ pkgs.coreutils ]; } ''
  export PATH=${fakes}/bin:$PATH PI4_AUDIO_SECONDS=1 PI4_AUDIO_WAIT=6

  echo "== headphones connect after a moment"
  export STATE=$(mktemp -d)
  printf 'y\ny\n' | ${tool}/bin/pi4-audio-test | tee out
  [ ! -e $STATE/errors ] || { echo "wrong calls:"; cat $STATE/errors; exit 1; }
  grep -q "result: sound=y microphone=y" out
  grep -q "^played complete.oga in a2dp" $STATE/heard       # the chime, music profile
  grep -q "^played tmp.*\.wav in hfp" $STATE/heard            # the recording, headset profile
  [ "$(cat $STATE/profile)" = a2dp ]                          # back to music mode
  grep -q "wpctl set-profile 61 4" $STATE/calls               # headset-head-unit (mSBC), not -cvsd
  grep -q "wpctl set-profile 61 2" $STATE/calls               # a2dp-sink, not a2dp-sink-sbc

  echo "== mic / music / status by hand"
  export STATE=$(mktemp -d); echo 9 > $STATE/polls   # already connected
  # (outputs captured first: the build shell has pipefail, and grep -q closes pipes early)
  o=$(${tool}/bin/pi4-headset mic); grep -q "microphone on" <<<"$o"
  [ "$(cat $STATE/profile)" = hfp ] && [ "$(cat $STATE/source)" = 71 ] && [ "$(cat $STATE/sink)" = 70 ]
  o=$(${tool}/bin/pi4-headset status || true); grep -q "headset mode" <<<"$o"
  o=$(${tool}/bin/pi4-headset music); grep -q "music mode" <<<"$o"
  [ "$(cat $STATE/profile)" = a2dp ]
  o=$(${tool}/bin/pi4-headset status || true); grep -q "music mode" <<<"$o"
  [ ! -e $STATE/errors ] || { cat $STATE/errors; exit 1; }

  echo "== headphones never show up"
  export STATE=$(mktemp -d); touch $STATE/never
  if ${tool}/bin/pi4-audio-test </dev/null > out2; then echo "should have failed"; exit 1; fi
  grep -q 'bt-pair "JBL Tune Beam 2"' out2
  [ ! -e $STATE/heard ]

  touch $out
''
