# The Fairphone 6's sound: its stereo speakers (two AW88261 amplifiers on the ADSP's senary I2S),
# through the ADSP's AudioReach graph (q6apm), the card's mixer routes set by ALSA's UCM (so
# PipeWire offers "Speaker"). ROADMAP.md #2.
#
# What was missing (2026-12-13): only the AudioReach topology. The kernel (milos-mainline 7.3.7)
# describes the card and both amplifiers, their settings file ships with the firmware, but the card
# asked for qcom/milos/MILOS-Fairphone-Gen6-tplg.bin, failed (-ENOENT) and stayed unbound. With
# the topology (../../pkgs/fairphone-fp6/audio.nix: Jorijn van der Graaf's fp6 branch) it comes up,
# and a tone plays.
#
# In both systems, as sensors.nix: the card is made once, early in the boot, in the unlock system
# (its firmware), and the main system arrives by soft-reboot without making it again; so the
# topology is in the unlock system's firmware too, and the main system binds the card if it's
# still unbound (a firmware missing there once, as before this).
#
# The microphone, earpiece and call audio need more: the WCD9378 codec's driver (in review
# upstream) and its device-tree nodes; ROADMAP.md #2.
{ lib, pkgs, ... }:
let
  audio = pkgs.callPackage ../../pkgs/fairphone-fp6/audio.nix { };
  ucm2 = "${audio.ucm}/share/alsa/ucm2";
  settings = import ./call-audio-settings.nix;
in {
  hardware.firmware = [ audio.topology ];

  # ALSA reads its UCM profiles from here, for everything (PipeWire, WirePlumber, alsaucm), in
  # place of nixpkgs' copy, which alsa-lib links in (overriding it would rebuild most packages).
  environment.sessionVariables.ALSA_CONFIG_UCM2 = ucm2;
  environment.variables.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = ucm2;

  # The echo canceller: ./call-audio-settings.nix (why, and its settings; tests/fp6-call-audio.nix).
  services.pipewire.extraConfig.pipewire."60-sos-echo-cancel" = {
    "context.modules" = [{ name = "libpipewire-module-echo-cancel"; args = settings.echoCancel; }];
  };

  # One name for the card's output and one for its input, whichever profile is on (HiFi; Voice
  # Call's earpiece or speakerphone, which callaudiod switches to when a call starts and back after
  # it): a profile has one of each, so the names never meet. Their descriptions stay UCM's
  # ("Earpiece (top speaker)", ...), so the settings show which one plays.
  # A call on a Bluetooth headset: its microphone (headset mode, HFP) when a call records from
  # it, music mode (A2DP) back after. The headset is the default while connected (priority.session
  # 2500/2600, ../raspberry-pi/audio.nix), above the phone's own (1009, 1728), so a call starts on
  # it, and Phosh's sound menu moves it mid-call. Off on the Pi, where nothing like a call ever
  # switched it on, and a chosen headset mode went back to music within seconds; a call's recorder
  # (media.role Communication, imsd-media) is what it is made for. Was the Pi's: false.
  # The daemon with WebRTC's adaptive level control in the echo canceller (call-audio-settings.nix).
  services.pipewire.package = pkgs.callPackage ../../pkgs/fairphone-fp6/pipewire.nix { };

  services.pipewire.wireplumber.extraConfig."10-bluez"."wireplumber.settings"."bluetooth.autoswitch-to-headset-profile" = lib.mkForce true;

  services.pipewire.wireplumber.extraConfig."60-sos-fp6-names"."monitor.alsa.rules" = [
    { matches = [{ "node.name" = "~alsa_output.platform-sound.*"; }]; actions.update-props."node.name" = "sos-fp6-speaker"; }
    { matches = [{ "node.name" = "~alsa_input.platform-sound.*"; }]; actions.update-props."node.name" = "sos-fp6-mic"; }
  ];

  # The capture device opens in stereo only (hw:0,1): the microphone on the left channel, the
  # right one digital silence. So a mono recording of the raw microphone (PipeWire averages the
  # two) is 6 dB under its left channel: in float, voice and noise alike, no detail lost, and the
  # processed default above evens the level out. Labelling the channels didn't help (2026-12-13:
  # a tone, mono 6 dB under the left with either). Was:
  #   services.pipewire.wireplumber.extraConfig."60-sos-fp6-mic"."monitor.alsa.rules" = [{
  #     matches = [{ "node.name" = "alsa_input.platform-sound.HiFi__Mic__source"; }];
  #     actions.update-props."audio.position" = [ "MONO" "AUX0" ];
  #   }];

  systemd.services.sos-fp6-sound-card = {
    description = "The sound card, bound if the boot's first try failed";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" "systemd-udev-trigger.service" ];
    unitConfig.ConditionPathExists = "/sys/bus/platform/devices/sound";
    serviceConfig.Type = "oneshot";
    script = ''
      d=/sys/bus/platform/devices/sound
      if [ -e "$d/driver" ]; then echo "bound already"; exit 0; fi
      echo sound > /sys/bus/platform/drivers/snd-sc8280xp/bind && echo "bound now" \
        || echo "couldn't bind it (the kernel's log says why)"
    '';
  };
}
