# `sos-headset [status|music|mic|test] [MAC]` (+ `sos-audio-test` = `sos-headset test`): the
# script is sos-headset.sh. Its tools come *after* $PATH, so tests/sos-headset.nix can put fake
# bluetoothctl/wpctl/pw-* in front (no headphones needed).
{ lib, writeShellScriptBin, symlinkJoin, bluez, wireplumber, pipewire, coreutils, gawk, gnugrep, gnused, sound-theme-freedesktop }:
let
  headset = writeShellScriptBin "sos-headset" ''
    export PATH=$PATH:${lib.makeBinPath [ bluez wireplumber pipewire coreutils gawk gnugrep gnused ]}
    export SOS_AUDIO_SOUND=''${SOS_AUDIO_SOUND:-${sound-theme-freedesktop}/share/sounds/freedesktop/stereo/complete.oga}
    ${builtins.readFile ./sos-headset.sh}
  '';
in
symlinkJoin {
  name = "sos-headset";
  paths = [ headset (writeShellScriptBin "sos-audio-test" ''exec ${headset}/bin/sos-headset test "$@"'') ];
}
