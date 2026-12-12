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
      # The microphone's gain, measured with speech at arm's length (2026-12-13): with the
      # profile's (ADC1 12 = +18 dB analog, TX_DEC0 84 = 0 dB) speech peaked at -24 dBFS, ~15 dB
      # under what calls want; the floor between words -74 dBFS, room to spare. Analog first (the
      # cleaner stage): ADC1 18 (+27 dB), TX_DEC0 94 (+10 dB). PipeWire's WebRTC gain control
      # (modules/fairphone/audio.nix) evens out the rest.
      h=$out/share/alsa/ucm2/Qualcomm/milos/Fairphone-Gen6/HiFi.conf
      sed -i "s/name='ADC1 Volume' 12/name='ADC1 Volume' 18/; s/name='TX_DEC0 Volume' 84/name='TX_DEC0 Volume' 94/" "$h"
      grep -q "ADC1 Volume' 18" "$h" && grep -q "TX_DEC0 Volume' 94" "$h"
    '';
  };
}
