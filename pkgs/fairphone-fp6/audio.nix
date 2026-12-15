# The Fairphone 6's audio, userspace half (the kernel half: ./kernel.nix's audio patches):
#
#   topology: the AudioReach graph the ADSP runs (which streams go to the speaker amplifiers and
#     come from the microphone), built from Jorijn van der Graaf's fp6 branch of
#     linux-msm/audioreach-topology (on Luca Weiss's WIP), as the kernel asks for it by the card's
#     name. Work in progress upstream: speaker playback and the handset microphone; no earpiece,
#     headphones or call audio yet.
#   ucm: ALSA's use-case profile for the card (the speaker, the microphone: which mixer controls to
#     set), from Jorijn's fp6 branch of alsa-ucm-conf, built by nixpkgs' own alsa-ucm-conf recipe
#     (its paths fixed up the same way). A separate package, not an override of nixpkgs': alsa-lib
#     links nixpkgs' in, and replacing it would rebuild nearly everything. modules/fairphone/audio.nix
#     points ALSA at it (ALSA_CONFIG_UCM2).
#
# The amplifiers' own settings file (aw88261_acf.bin) comes with the firmware (./firmware.nix).
{ stdenvNoCC, fetchgit, m4, alsa-utils, alsa-ucm-conf }:
let settings = import ../../modules/fairphone/call-audio-settings.nix; in
{
  topology = stdenvNoCC.mkDerivation {
    pname = "fp6-audioreach-topology";
    version = "0-unstable-2026-07-16";
    src = fetchgit {
      url = "https://forgejo.catcrafts.net/Catcrafts/audioreach-topology";
      rev = "76e10781fcc16a3fd8dfd0278ad9dc307ed29871"; # fp6: "working speaker playback + WCD9378 capture"
      hash = "sha256-Z8RI1qMs3kyBZdxTCJ5YLBzJe8+QH56XSplBA0OzKMo=";
    };
    nativeBuildInputs = [ m4 alsa-utils ];
    # Only this one (the repository's CMake builds all 30 the same way: m4, then alsatplg).
    buildPhase = ''
      runHook preBuild
      m4 -I . MILOS-Fairphone-Gen6.m4 > fp6.conf
      alsatplg -c fp6.conf -o fp6-tplg.bin
      runHook postBuild
    '';
    # Under the name its CMake gives it and the one the kernel asks for (q6apm: the card's name).
    installPhase = ''
      runHook preInstall
      d=$out/lib/firmware/qcom/milos
      install -Dm644 fp6-tplg.bin "$d/MILOS-Fairphone-Gen6-tplg.bin"
      ln -s MILOS-Fairphone-Gen6-tplg.bin "$d/Fairphone (Gen. 6)-tplg.bin"
      runHook postInstall
    '';
  };

  ucm = alsa-ucm-conf.overrideAttrs {
    pname = "fp6-alsa-ucm-conf";
    version = "1.2.16.1-unstable-2026-07-16";
    src = fetchgit {
      url = "https://forgejo.catcrafts.net/Catcrafts/alsa-ucm-conf";
      rev = "b57f2a06ac700bf574fc92909abe04fcf18bb537"; # fp6: "ucm2: Qualcomm: add Fairphone (Gen. 6) (milos) profile"
      hash = "sha256-S04ExvnxMSOYDcXYIuOe1y8L/U9jzMEQp1jPrJIIago=";
    };
    # A Voice Call verb: calls on the top speaker (earpiece: the amplifier's receiver profile;
    # speakerphone: its voice profile), the bottom one beside the microphone off: 17-27 dB less of
    # the far end's voice at the microphone, which the echo canceller then no longer answers by
    # muting the near end (2026-12-14). For upstream: hosts/fairphone-6-plus/UPSTREAM.md.
    patches = [ ./patches/ucm/0001-fp6-voice-call-verb.patch ];
    # The profile is filed under the card's name in Jorijn's kernel, "Fairphone (Gen. 6)"; in
    # milos-mainline's (ours) the card is "MILOS-Fairphone-Gen6": the same profile under that too.
    postInstall = ''
      d=$out/share/alsa/ucm2/conf.d/milos
      ln -s "Fairphone (Gen. 6).conf" "$d/MILOS-Fairphone-Gen6.conf"
      [ -e "$d/MILOS-Fairphone-Gen6.conf" ]
      # The whole profile, the handset microphone too, since the kernel has the WCD9378's driver
      # (./patches/audio; recorded and played back, 2026-12-13). Before it, the Mic device was cut:
      # its capture device couldn't open, and PipeWire then dropped the whole HiFi profile, the
      # speaker too (a "Dummy Output" only). Was:
      #   h=$out/share/alsa/ucm2/Qualcomm/milos/Fairphone-Gen6/HiFi.conf
      #   sed -i '/MultiMedia2 Mixer TX_CODEC_DMA_TX_3/d; /^SectionDevice."Mic"/,$d' "$h"
      #   ! grep -q 'Mic\|TX_CODEC' "$h"
      # The microphone's gain, measured with a voice (2026-12-13; the left channel, the only one
      # the microphone is on). At ADC1 18 + TX_DEC0 94 (+27 dB analog, +10 digital): held like a
      # call, peaks clipped flat at 0 dBFS (47 in 11 s), average -20.6 dBFS; on a table at arm's
      # length -14.7 peak, -32.6 average. Calls want ~-26 average, peaks under -6: 8 dB less, the
      # analog stage keeping headroom for a loud voice: ADC1 16 (+24 dB), TX_DEC0 89 (+5 dB). The
      # 12 dB between near and far no fixed gain can fix: PipeWire's WebRTC gain control
      # (modules/fairphone/audio.nix) does. (Was: 18 and 94, from a test that read 6 dB low:
      # PipeWire averaged the microphone with the silent right channel; before that the profile's
      # 12 and 84, ~15 dB too quiet at arm's length.)
      for h in $out/share/alsa/ucm2/Qualcomm/milos/Fairphone-Gen6/{HiFi,VoiceCall}.conf; do  # (both verbs' microphone)
        sed -i "s/name='ADC1 Volume' 12/name='ADC1 Volume' 16/; s/name='TX_DEC0 Volume' 84/name='TX_DEC0 Volume' 89/" "$h"
        grep -q "ADC1 Volume' 16" "$h" && grep -q "TX_DEC0 Volume' 89" "$h"
      done
      # Speakerphone's microphone 6 dB up, in the analog stage (ADC1 16 -> 20, 1.5 dB a step: the
      # noise floor doesn't rise with it as with digital gain): the phone on the table is ~12 dB
      # quieter than at the ear (above); the level control (AGC2, call-audio-settings.nix) makes up
      # the rest without lifting the room's noise past its limit (fp6-call-audio's earpiece-to-
      # speakerphone scene: alone it got back to -6 dB). In the Voice Call verb the gain is the
      # earpiece's or the speaker's, not the microphone's: PipeWire enables a profile's devices in
      # no set order, and the microphone's own setting would win half the time.
      v=$out/share/alsa/ucm2/Qualcomm/milos/Fairphone-Gen6/VoiceCall.conf
      sed -i '/^SectionDevice."Mic"/,$ { /ADC1 Volume/d }' "$v"
      sed -i "s/^\(\t*\)cset \"name='Amplifier L Profile Set' receiver\"/&\n\1cset \"name='ADC1 Volume' 16\"/" "$v"
      sed -i "s/^\(\t*\)cset \"name='Amplifier L Profile Set' voice\"/&\n\1cset \"name='ADC1 Volume' ${toString (16 + settings.speakerphoneMicBoostDb * 2 / 3)}\"/" "$v"
      [ "$(grep -c "ADC1 Volume" "$v")" = 2 ] && grep -q "ADC1 Volume' ${toString (16 + settings.speakerphoneMicBoostDb * 2 / 3)}" "$v"
      # The speakers at the amplifiers' full level, 360 (0 dB; the control attenuates, 0.25 dB a
      # step): at the profile's 352 (-2 dB) 100% wasn't loud enough (2026-12-14). The volume is
      # PipeWire's (software) either way.
      for h in $out/share/alsa/ucm2/Qualcomm/milos/Fairphone-Gen6/{HiFi,Fairphone-Gen6}.conf; do
        sed -i "s/PCM Playback Volume' 352/PCM Playback Volume' 360/" "$h"
        ! grep -q "Volume' 352" "$h"
      done
    '';
  };
}
