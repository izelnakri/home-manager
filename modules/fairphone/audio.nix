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
{ pkgs, ... }:
let
  audio = pkgs.callPackage ../../pkgs/fairphone-fp6/audio.nix { };
  ucm2 = "${audio.ucm}/share/alsa/ucm2";
in {
  hardware.firmware = [ audio.topology ];

  # ALSA reads its UCM profiles from here, for everything (PipeWire, WirePlumber, alsaucm), in
  # place of nixpkgs' copy, which alsa-lib links in (overriding it would rebuild most packages).
  environment.sessionVariables.ALSA_CONFIG_UCM2 = ucm2;
  environment.variables.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = ucm2;

  # Echo cancellation, noise suppression and automatic gain (WebRTC's, in PipeWire), as the
  # default microphone and speaker: Android does this on the ADSP (Qualcomm's Fluence), which
  # mainline doesn't have. On speakerphone the other side doesn't hear itself back; quiet or loud
  # talkers, near or at arm's length, come out at one level. The raw devices stay selectable.
  services.pipewire.extraConfig.pipewire."60-sos-echo-cancel" = {
    "context.modules" = [{
      name = "libpipewire-module-echo-cancel";
      args = {
        "library.name" = "aec/libspa-aec-webrtc";
        "aec.args" = {
          "webrtc.gain_control" = true;
          "webrtc.noise_suppression" = true;
          "webrtc.high_pass_filter" = true;
          # (Was also "webrtc.extended_filter" = true: not an option in PipeWire 1.6's WebRTC.)
        };
        # Wired to the phone's own microphone and speakers by name: left to "the default", the
        # capture side found the canceller's own source (the default now) and recorded silence
        # (-70 dBFS while talking, "target not found"; 2026-12-13). Was: { "node.passive" = true; }.
        # The microphone side in mono (one microphone; half the work), the speaker side stereo.
        # By the names below, which stay the same in a call (UCM's Voice Call verb: the earpiece
        # or the top speaker): by the profile's own names the canceller lost both devices when a
        # call switched the profile. Was "alsa_input.platform-sound.HiFi__Mic__source" and
        # "alsa_output.platform-sound.HiFi__Speaker__sink".
        "capture.props" = { "node.passive" = true; "target.object" = "sos-fp6-mic"; "audio.position" = [ "MONO" ]; };
        "playback.props" = { "node.passive" = true; "target.object" = "sos-fp6-speaker"; };
        "source.props" = {
          "node.name" = "sos-echo-cancel-source";
          "node.description" = "Microphone (echo and noise cancelled)";
          "audio.position" = [ "MONO" ];
          "priority.session" = 2100;
        };
        "sink.props" = {
          "node.name" = "sos-echo-cancel-sink";
          "node.description" = "Speakers (echo cancelled)";
          "priority.session" = 2100;
        };
      };
    }];
  };

  # One name for the card's output and one for its input, whichever profile is on (HiFi; Voice
  # Call's earpiece or speakerphone, which callaudiod switches to when a call starts and back after
  # it): a profile has one of each, so the names never meet. Their descriptions stay UCM's
  # ("Earpiece (top speaker)", ...), so the settings show which one plays.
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
