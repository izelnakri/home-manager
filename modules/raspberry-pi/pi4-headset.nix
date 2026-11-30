# `pi4-headset [status|music|mic|test] [MAC]` (+ `pi4-audio-test` = `pi4-headset test`): the
# script is pi4-headset.sh. Its tools come *after* $PATH, so tests/pi4-headset.nix can put fake
# bluetoothctl/wpctl/pw-* in front (no headphones needed).
{ lib, writeShellScriptBin, symlinkJoin, bluez, wireplumber, pipewire, coreutils, gawk, gnugrep, gnused, sound-theme-freedesktop }:
let
  headset = writeShellScriptBin "pi4-headset" ''
    export PATH=$PATH:${lib.makeBinPath [ bluez wireplumber pipewire coreutils gawk gnugrep gnused ]}
    export PI4_AUDIO_SOUND=''${PI4_AUDIO_SOUND:-${sound-theme-freedesktop}/share/sounds/freedesktop/stereo/complete.oga}
    ${builtins.readFile ./pi4-headset.sh}
  '';
in
symlinkJoin {
  name = "pi4-headset";
  paths = [ headset (writeShellScriptBin "pi4-audio-test" ''exec ${headset}/bin/pi4-headset test "$@"'') ];
}
