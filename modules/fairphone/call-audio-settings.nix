# The Fairphone 6's call audio settings, in one place for the phone (./audio.nix, ./voice.nix) and
# for the test that checks them (../../tests/fp6-call-audio.nix: the same PipeWire echo canceller
# and the same imsd-media settings, a simulated room and network around them).
{
  # Echo cancellation, noise suppression and automatic gain (WebRTC's, in PipeWire), as the
  # default microphone and speaker: Android does this on the ADSP (Qualcomm's Fluence), which
  # mainline doesn't have. On speakerphone the other side doesn't hear itself back; quiet or loud
  # talkers, near or at arm's length, come out at one level. The raw devices stay selectable.
  # libpipewire-module-echo-cancel's arguments:
  echoCancel = {
    "library.name" = "aec/libspa-aec-webrtc";
    "aec.args" = {
      "webrtc.gain_control" = true;
      # The level control that follows the talker (WebRTC's AGC2, adaptive): from the ear to the
      # table (speakerphone) the voice came out 13.7 dB quieter with the gain control alone (AGC1:
      # slow, +9 dB at most; fp6-call-audio's earpiece-to-speakerphone scene, 2026-12-14). Our
      # PipeWire patch (../../pkgs/fairphone-fp6/pipewire.nix).
      "webrtc.agc2_adaptive" = true;
      "webrtc.noise_suppression" = true;
      "webrtc.high_pass_filter" = true;
      # (Was also "webrtc.extended_filter" = true: not an option in PipeWire 1.6's WebRTC.)
    };
    # A smart filter (WirePlumber's): not a device of its own but put in front of the phone's
    # microphone and speaker, for whatever plays to or records from them: a call through imsd,
    # any VoIP app, the browser, all by the default devices, with no target of their own. Only the
    # phone's own (filter.smart.target): a headset (Bluetooth, USB) has its own echo cancelling,
    # and a call follows it straight when it becomes the default. The phone's devices keep one
    # name across UCM's profiles (./audio.nix), the earpiece's and speakerphone's in a call too.
    # (Was: wired to the phone's devices by target.object, its own nodes the defaults at priority
    # 2100: callaudiod made the raw devices the defaults in a call, which a call then followed past
    # it, and no headset could take a call. Before that, left to "the default", its capture side
    # found its own source and recorded silence, 2026-12-13.)
    # A link group per side (the module's own one has all four nodes): WirePlumber finds a smart
    # filter's stream by the group, and with one it paired the microphone's filter with the
    # speaker's stream, and a call recorded the raw microphone past it (fp6-call-audio, 2026-12-14).
    # The microphone side in mono (one microphone; half the work), the speaker side stereo.
    "capture.props" = { "node.passive" = true; "audio.position" = [ "MONO" ]; "node.link-group" = "sos-echo-cancel-mic"; };
    "playback.props" = { "node.passive" = true; "node.link-group" = "sos-echo-cancel-speaker"; };
    "source.props" = {
      "node.name" = "sos-echo-cancel-source";
      "node.description" = "Microphone (echo and noise cancelled)";
      "audio.position" = [ "MONO" ];
      "node.link-group" = "sos-echo-cancel-mic";
      "filter.smart" = true;
      "filter.smart.name" = "sos-echo-cancel-source";
      "filter.smart.target" = { "node.name" = "sos-fp6-mic"; };
    };
    "sink.props" = {
      "node.name" = "sos-echo-cancel-sink";
      "node.description" = "Speakers (echo cancelled)";
      "node.link-group" = "sos-echo-cancel-speaker";
      "filter.smart" = true;
      "filter.smart.name" = "sos-echo-cancel-sink";
      "filter.smart.target" = { "node.name" = "sos-fp6-speaker"; };
    };
  };

  # Speakerphone's microphone gain over the earpiece's, in dB (a multiple of 1.5: the analog
  # stage's step; ../../pkgs/fairphone-fp6/audio.nix puts it in UCM's Voice Call verb). The phone on
  # the table is ~12 dB quieter than at the ear; this and the level control (AGC2) make it up.
  speakerphoneMicBoostDb = 6;

  # imsd's environment for a call's audio (imsd passes it on to imsd-media).
  imsdEnv = {
    # The microphone as it comes: imsd multiplies it by 10 (+20 dB, hard-clipped) by default,
    # for a quiet microphone; this one, levelled by WebRTC's gain control (./audio.nix), was
    # then clipped through every word: the calls' "horrible" microphone (2026-12-14), the same
    # microphone recorded clean.
    GAIN = "1.0";
    # The far end's voice 5 dB louder: at 100% (the amplifier at 0 dB, ../../pkgs/fairphone-fp6
    # audio.nix) the earpiece was too quiet (2026-12-14). Its peaks reached -4.3 dBFS in a
    # call: 1.8 clips only the rarest. (Was imsd's own 1.0.)
    PLAY_GAIN = "1.8";
    # A call by the default devices (no PW_PLAY_TARGET/PW_RECORD_TARGET): the phone's, with the
    # echo canceller in front (a smart filter, above), or a headset's when one is the default.
    # (Was the canceller's nodes by name, PW_PLAY_TARGET = "sos-echo-cancel-sink" and
    # PW_RECORD_TARGET = "sos-echo-cancel-source": past callaudiod's raw defaults, but never to a
    # headset.)
  };
}
