# The Fairphone 6's firmware for the mainline kernel: GPU (Adreno), audio/sensor DSP (ADSP),
# compute DSP, modem, IPA, video (VPU), Wi-Fi (WPSS) and Bluetooth. From Fairphone's own blobs
# (FairBlobs/FP6-firmware), joined into .mbn files and laid out where the kernel looks for them, as
# postmarketOS's firmware-fairphone-fp6 does (pmaports device/testing, pkgver 20250606, the same
# commit). Proprietary: redistributable as firmware, unfree to Nix.
{ stdenvNoCC, fetchFromGitHub, lib, callPackage }:
let pil-squasher = callPackage ./pil-squasher.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "firmware-fairphone-fp6";
  version = "20250606";
  src = fetchFromGitHub {
    owner = "FairBlobs";
    repo = "FP6-firmware";
    rev = "e58a5be8fa0fb6bc5a5f2e29cc01c036ccf75710";
    hash = "sha256-CkPtCerCH/7+atDjsLmHRoDDyjCVP6U7u8cCw75iv/E=";
  };
  nativeBuildInputs = [ pil-squasher ];
  dontFixup = true; # (firmware: nothing to patch or strip)
  buildPhase = ''
    runHook preBuild
    for i in *.mdt; do pil-squasher "$(basename "$i" .mdt).mbn" "$i"; done
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    fw=$out/lib/firmware/qcom/milos/fairphone/fp6
    mkdir -p "$fw" $out/lib/firmware/qca
    # GPU: the zap shader per device; GMU + SQE in qcom/, where the kernel's Adreno driver asks for
    # them (until they're in linux-firmware). Round 13, the first boot: postmarketOS puts them in
    # postmarketos/, which only its kernel searches (a patch ours doesn't carry): "failed to load
    # gen80300_sqe.fw", no GPU, no Phosh. Was:
    #   install -m644 gen80300_gmu.bin gen80300_sqe.fw $out/lib/firmware/postmarketos/
    install -m644 gen80300_zap.mbn "$fw"/
    install -m644 gen80300_gmu.bin gen80300_sqe.fw $out/lib/firmware/qcom/
    install -m644 adsp*.mbn adsp*.jsn battmgr.jsn "$fw"/        # audio DSP, battery manager
    install -m644 aw882xx_acf.bin "$fw"/aw88261_acf.bin           # speaker amplifier
    install -m644 msbtfw12.mbn msnv12.bin $out/lib/firmware/qca/  # Bluetooth
    install -m644 cdsp*.mbn cdsp*.jsn "$fw"/                     # compute DSP
    install -m644 ipa_fws.mbn "$fw"/                              # IP accelerator (mobile data)
    install -m644 modem.mbn modem*.jsn "$fw"/                     # modem
    cp -r modem_pr "$fw"/
    install -m644 vpu20_2v.mbn "$fw"/                             # video codecs
    install -m644 wpss.mbn "$fw"/                                 # Wi-Fi
    find "$out" -type f -exec chmod 0644 {} +
    runHook postInstall
  '';
  meta = {
    description = "Firmware for the Fairphone (Gen. 6) with the mainline kernel";
    homepage = "https://github.com/FairBlobs/FP6-firmware";
    license = lib.licenses.unfreeRedistributableFirmware;
    platforms = [ "aarch64-linux" ];
  };
}
