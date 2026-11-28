# Audio on the Pi: PipeWire + WirePlumber, with Bluetooth headsets (A2DP playback + HFP mic).
#
# Pair a headset once, with it in pairing mode:   bt-pair <MAC>
# (scan, pair without passkey, trust, connect). BlueZ then trusts it and it reconnects when *you*
# connect it. Headsets are not in pi4.bluetooth.autoPair on purpose: that service reconnects
# whenever a device is disconnected and would steal the headphones from your phone/laptop.
#
# Switch to the mic profile:  wpctl status  →  wpctl set-profile <device-id> <headset-head-unit…>
# (or pick "Headset Head Unit (HFP)" in any PulseAudio mixer). HDMI audio works too (vc4-hdmi).
{ lib, pkgs, ... }:
let
  bt-pair = pkgs.writeShellScriptBin "bt-pair" ''
    # bt-pair <MAC>: one-time pairing of a Bluetooth device (headphones, keyboard, ...).
    set -u
    mac="''${1:-}"
    if ! [[ "$mac" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]; then
      echo "usage: bt-pair <MAC>   (put the device in pairing mode first; find MACs with: bluetoothctl --timeout 20 scan on)" >&2
      exit 2
    fi
    mac="''${mac^^}"
    btctl=${pkgs.bluez}/bin/bluetoothctl
    $btctl power on >/dev/null
    echo "scanning for $mac (20s)..."
    $btctl --timeout 20 scan on >/dev/null 2>&1
    # bluetoothctl exits 0 even when pairing fails, so judge by its output.
    out=$($btctl --agent NoInputNoOutput --timeout 30 pair "$mac" 2>&1); echo "$out"
    if ! grep -qE "Pairing successful|AlreadyExists" <<<"$out"; then
      echo "pairing failed: is $mac in pairing mode and close to the Pi?" >&2
      exit 1
    fi
    $btctl trust "$mac"
    $btctl --timeout 15 connect "$mac"
    $btctl info "$mac" | grep -E "Name|Paired|Trusted|Connected"
    echo "done: it reconnects when you connect it; for the mic see: wpctl status"
  '';
in
{
  environment.systemPackages = [ bt-pair ];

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
