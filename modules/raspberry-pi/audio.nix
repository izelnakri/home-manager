# Audio on the Pi: PipeWire + WirePlumber, with Bluetooth headsets (A2DP playback + HFP mic).
#
# Pair a headset once, with it in pairing mode:   bt-pair "JBL Tune Beam 2"   (or bt-pair <MAC>)
# (scan, pair without passkey, trust, connect). BlueZ then trusts it and it reconnects when *you*
# connect it. Headsets are not in sos.bluetooth.autoPair on purpose: that service reconnects
# whenever a device is disconnected and would steal the headphones from your phone/laptop.
#
# Switch to the mic profile:  wpctl status  →  wpctl set-profile <device-id> <headset-head-unit…>
# (or pick "Headset Head Unit (HFP)" in any PulseAudio mixer). HDMI audio works too (vc4-hdmi).
{ lib, pkgs, ... }:
let
  bt-pair = pkgs.writeShellScriptBin "bt-pair" ''
    # bt-pair <MAC | name>     one-time pairing (headphones, keyboard, ...): scan, pair without a
    #                          passkey, trust, connect. A name matches case-insensitively, e.g.
    #                          bt-pair "JBL Tune Beam 2"   (the device must be in pairing mode)
    # bt-pair --find <name>    only print the MAC of the first nearby device matching <name>
    set -u
    btctl=${pkgs.bluez}/bin/bluetoothctl
    usage() { echo "usage: bt-pair <MAC|name> | bt-pair --find <name>   (device in pairing mode)" >&2; exit 2; }
    find_only=0
    case "''${1:-}" in -h|--help) usage ;; --find) find_only=1; shift ;; -*) echo "bt-pair: unknown option $1" >&2; usage ;; esac
    target="''${1:-}"; [ -n "$target" ] || usage
    $btctl power on >/dev/null
    if [[ "$target" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]; then
      mac="''${target^^}"
      [ $find_only = 1 ] && { echo "$mac"; exit 0; }
      echo "scanning for $mac (20s)..."
      $btctl --timeout 20 scan on >/dev/null 2>&1
    else
      echo "scanning for a device named like \"$target\" (20s)..."
      $btctl --timeout 20 scan on >/dev/null 2>&1
      # "Device AA:BB:CC:DD:EE:FF Some Name" -> first case-insensitive name match
      mac=$($btctl devices | grep -iF -- "$target" | head -1 | cut -d' ' -f2)
      if [ -z "$mac" ]; then
        echo "no device named like \"$target\" found. Nearby devices:" >&2
        $btctl devices >&2
        exit 1
      fi
      echo "found: $($btctl devices | grep -F "$mac" | cut -d' ' -f2-)"
      [ $find_only = 1 ] && { echo "$mac"; exit 0; }
    fi
    # Pairable while pairing, so the key is saved (bonded: reconnects later without pairing
    # mode); back to how it was afterwards (bt-access closes it outside its window).
    was=$($btctl show | grep -q "Pairable: yes" && echo on || echo off)
    $btctl pairable on >/dev/null
    # bluetoothctl exits 0 even when pairing fails, so judge by its output.
    out=$($btctl --agent NoInputNoOutput --timeout 30 pair "$mac" 2>&1); echo "$out"
    $btctl pairable "$was" >/dev/null
    if ! grep -qE "Pairing successful|AlreadyExists" <<<"$out"; then
      echo "pairing failed: is $mac in pairing mode and close to the Pi?" >&2
      exit 1
    fi
    $btctl trust "$mac"
    $btctl --timeout 15 connect "$mac"
    $btctl info "$mac" | grep -E "Name|Paired|Bonded|Trusted|Connected"
    echo "done: it reconnects when you connect it; for the mic see: wpctl status"
  '';
  # `sos-headset status|music|mic|test` (+ `sos-audio-test`): Bluetooth headphones' music and
  # microphone modes, and a guided check. Tested without headphones: tests/sos-headset.nix.
  sos-headset = pkgs.callPackage ./sos-headset.nix { };
in
{
  environment.systemPackages = [ bt-pair sos-headset ];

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
      # Bluetooth headphones are the default output while connected, and their mic the default
      # input in headset mode: above HDMI (1000), and above a DisplayLink adapter's USB audio
      # (1109 out, 2108 in: it has no microphone), which otherwise won and sent Brave's sound to
      # the DisplayLink screen. WirePlumber picks the highest priority.session (no saved choice).
      # Headset mode (the microphone) only when asked: `sos-headset mic` / `music`. WirePlumber's
      # automatic switching never switched *to* headset mode here when an app recorded, it only
      # switched a chosen headset mode back to music within seconds (the mic then vanished
      # mid-recording: sos-audio-test recorded silence).
      "wireplumber.settings"."bluetooth.autoswitch-to-headset-profile" = false;
      "monitor.bluez.rules" = [
        { matches = [ { "node.name" = "~bluez_output.*"; } ]; actions.update-props."priority.session" = 2500; }
        { matches = [ { "node.name" = "~bluez_input.*"; } ]; actions.update-props."priority.session" = 2600; }
      ];
    };
  };

  # Start the audio stack with the login session, not on the first audio client (the sockets still
  # activate it as a fallback). WirePlumber is what registers the A2DP/HFP endpoints with BlueZ: if
  # it isn't running yet, a headset that connects (bt-pair, or reconnecting by itself) finds no
  # audio profile on the Pi and connects without sound. pipewire.service pulls in wireplumber.
  systemd.user.services.pipewire.wantedBy = [ "default.target" ];
  systemd.user.services.pipewire-pulse.wantedBy = [ "default.target" ];

  # The Pi's Bluetooth chip (BCM4345) sends headset-call audio (SCO: the microphone) to its PCM
  # pins by default, not over the HCI link to Linux: the headset mic records silence. Route SCO
  # over HCI once the adapter is up (what Raspberry Pi OS's bthelper does). Measured on the Pi:
  # default routing peak 3 (silence), HCI routing + wideband (mSBC) real signal.
  systemd.services.bt-sco-route = {
    description = "Route Bluetooth headset audio (SCO) over HCI (Pi BCM4345: headset microphones)";
    after = [ "bluetooth.service" ];
    bindsTo = [ "bluetooth.service" ];
    wantedBy = [ "bluetooth.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      # Wait until the adapter is *up*, not just present: at boot hci0 exists seconds before
      # it's powered, and the command then fails ("Network is down"; seen on the Pi). bt-keepalive
      # re-runs this after restarting a hung chip (the routing is lost with it).
      for _ in $(seq 60); do ${pkgs.bluez}/bin/bluetoothctl show 2>/dev/null | grep -q "Powered: yes" && break; sleep 1; done
      [ -e /sys/class/bluetooth/hci0 ] || { echo "no hci0: nothing to route"; exit 0; }
      # Broadcom vendor command Write_SCO_PCM_Int_Param: routing 1 = HCI, 512 kHz, short frame
      ${pkgs.bluez}/bin/hcitool -i hci0 cmd 0x3f 0x1c 0x01 0x02 0x00 0x01 0x01 >/dev/null ||
        echo "routing command refused (not a Broadcom chip?)"
    '';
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
