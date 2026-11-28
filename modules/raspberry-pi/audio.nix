# Audio on the Pi: PipeWire + WirePlumber, with Bluetooth headsets (A2DP playback + HFP mic).
#
# Pair a headset once (BlueZ then trusts it and it reconnects when *you* connect it):
#   bluetoothctl   →  power on · scan on · pair <MAC> · trust <MAC> · connect <MAC>
# WH-CH720N (bonded to the Quest 3): 00:A4:1C:B3:66:22. Not in pi4.bluetooth.autoPair on purpose:
# that service reconnects whenever a device is disconnected and would steal the headphones from
# your phone/laptop.
#
# Switch to the mic profile:  wpctl status  →  wpctl set-profile <device-id> <headset-head-unit…>
# (or pick "Headset Head Unit (HFP)" in any PulseAudio mixer). HDMI audio works too (vc4-hdmi).
{ lib, pkgs, ... }:
{
  security.rtkit.enable = true; # realtime scheduling for PipeWire (fewer xruns on 4 A72 cores)

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true; # PulseAudio clients (pactl, most apps)
    wireplumber.enable = true;
    # Lean build: drop network/X11/FireWire/Vulkan extras a headless-ish Pi never uses (each one
    # pulls more cross-built dependencies). Bluetooth audio support stays on.
    package = pkgs.pipewire.override {
      vulkanSupport = false;
      zeroconfSupport = false;
      raopSupport = false;
      rocSupport = false;
      x11Support = false;
      ffadoSupport = false;
    };
    wireplumber.extraConfig."10-bluez" = {
      "monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true; # better A2DP quality on SBC-only links
        "bluez5.enable-msbc" = true; # wideband speech (16 kHz) for the HFP microphone
        "bluez5.enable-hw-volume" = true; # headset buttons/volume stay in sync
        # A2DP for music; HFP/HSP for the microphone.
        "bluez5.roles" = [ "a2dp_sink" "a2dp_source" "bap_sink" "bap_source" "hfp_hf" "hfp_ag" "hsp_hs" "hsp_ag" ];
      };
    };
  };

  # Headset (HFP) audio over BlueZ's native backend; let BlueZ expose the audio profiles.
  hardware.bluetooth.settings.General = {
    Enable = "Source,Sink,Media,Socket";
    Experimental = true; # battery level reporting for headsets
  };

  # NixOS's graphical-desktop module turns on speech-dispatcher (screen reader TTS) for any
  # desktop; with PipeWire it gets rebuilt with espeak-ng/flite/fftw (+ a cross gfortran). Not
  # needed here.
  services.speechd.enable = lib.mkForce false;
}
