# The Fairphone 6's modem on NixOS: mobile data (LTE/5G), SMS, calls (no voice yet: the phone's
# own speaker and microphones don't work in mainline Linux, postmarketOS's status page).
#
# The modem is the SoC's own (milos), not a USB one: the kernel starts it (q6v5_pas, modem.mbn from
# firmware.nix), it talks QMI over QRTR (in-kernel), and its data goes through the IPA accelerator
# (ipa_fws.mbn). Userspace, as postmarketOS runs it:
#
#   rmtfs         the modem's own storage (modemst1/2, fsg, fsc on the phone's UFS), served to
#                 it; `-s` starts the modem once that's ready (first boot: modem "offline"
#                 without it). `-r`: READ-ONLY. The partitions are only read; what the modem
#                 writes stays in RAM (rmtfs's storage.c: a shadow buffer). The rule since the
#                 first install: nothing ever writes the phone's modem partitions.
#   ModemManager  the modem over QRTR (nixpkgs builds it and libqmi with qrtr); NetworkManager
#                 uses it for mobile data: Phosh's Settings > Mobile Network (APN from
#                 mobile-broadband-provider-info), or `nmcli connection add type gsm ...`.
#   Calls, Chatty Phosh's phone and messages apps (Chatty: SMS/MMS through ModemManager, and
#                 Matrix, through the insecure olm, below). Fractal: Matrix on maintained crypto.
#
# Check on the phone: `mmcli -L` (the modem), `mmcli -m any` (SIM, signal, operator),
# `nmcli device` (the wwan device), `cat /sys/class/remoteproc/*/state` (modem: running).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
in
{
  options.sos.fp6.modem = lib.mkEnableOption "the Fairphone 6's modem: mobile data, SMS, calls" // { default = true; };

  config = lib.mkIf (cfg.enable && cfg.modem) (lib.mkMerge [
    {
      networking.modemmanager.enable = true;
      programs.calls.enable = true; # (GNOME Calls: its ModemManager plugin; call audio waits on the kernel)
      # Chatty: Phosh's messages app (SMS, MMS; also Matrix, which we don't use). It always builds
      # its Matrix part (libcmatrix), which needs libolm: deprecated by its authors, marked
      # insecure in nixpkgs (CVE-2024-45191/2/3: side channels in its end-to-end encryption, for
      # Matrix chats only: theoretical, its authors doubt they work over a network). SMS never runs
      # that code. Matrix in Chatty is fine for everyday chats; for chats that must stay private:
      # Fractal (below: Matrix in Rust on matrix-rust-sdk, its crypto vodozemac, maintained).
      # Allowed by exact version: a different olm stops the evaluation, for a fresh look.
      # (Round 13: was left out, SMS through mmcli only: [ pkgs.mobile-broadband-provider-info ].)
      # Also from a terminal: `mmcli -m any --messaging-list-sms`.
      environment.systemPackages = [ pkgs.chatty pkgs.fractal pkgs.mobile-broadband-provider-info ];
      nixpkgs.config.permittedInsecurePackages = [ "olm-3.2.16" ];
    }
    # The phone's own modem (not in the VM test, which has none).
    (lib.mkIf cfg.hardware {
      systemd.packages = [ pkgs.rmtfs ];
      systemd.services.rmtfs = {
        wantedBy = [ "multi-user.target" ];
        # Pinned here, not left to the package's unit: -r (read-only) above all.
        serviceConfig.ExecStart = [ "" "${pkgs.rmtfs}/bin/rmtfs -r -P -s" ];
      };
      # ModemManager after the modem's storage is served (it probes the QRTR modem at start),
      # and after the SIM's session is set up (below).
      systemd.services.ModemManager = {
        after = [ "rmtfs.service" "sos-fp6-uim.service" ];
        wants = [ "rmtfs.service" "sos-fp6-uim.service" ];
        # Started at boot, not only on demand (D-Bus/udev): a deploy stopped it as a changed
        # unit and nothing started it again, so the phone had no modem until a reboot (round 13).
        wantedBy = [ "multi-user.target" ];
      };
      # The SIM's session. Android's radio layer opens it at boot; nothing on Linux does, so the
      # modem said "SIM missing" with a SIM in it (round 13: "GW primary session index unknown";
      # qmicli: the card present, its USIM detected, "Primary GW: session doesn't exist").
      # postmarketOS's msm-modem-uim-selection does the same: the first USIM application on a
      # present card becomes the primary session. Runtime only (the modem's storage is rmtfs's,
      # read-only): nothing on the phone changes.
      systemd.services.sos-fp6-uim = {
        description = "The SIM's session on the modem (before ModemManager)";
        after = [ "rmtfs.service" ];
        wants = [ "rmtfs.service" ];
        path = [ pkgs.libqmi pkgs.gawk pkgs.coreutils pkgs.gnugrep ];
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        script = ''
          # slot,aid of the first USIM application on a present card.
          pick() { awk '
            /^Slot \[[0-9]+\]:/ { gsub(/[^0-9]/, "", $2); slot = $2; present = 0 }
            /Card state: .present./ { present = 1 }
            /Application type: .*usim/ { usim = present }
            /Application ID:/ { getline; if (usim) { gsub(/[ \t]/, ""); print slot "," $0; exit } }' <<<"$status"; }
          # Until the card lists its USIM, up to a minute: the modem answers QMI once it's up (rmtfs
          # -s starts it), but the card a moment later still has no applications (2026-12-13: run
          # 2.5 s after the modem came up, "no USIM on a present card" with the SIM in, and no
          # modem in ModemManager). Was: the first answer decided.
          status=""; p=""
          for _ in $(seq 30); do
            status=$(qmicli -d qrtr://0 --uim-get-card-status 2>/dev/null) || status=""
            if grep -q "Primary GW:   slot" <<<"$status"; then echo "the SIM's session is already open"; exit 0; fi
            p=$(pick); [ -z "$p" ] || break
            sleep 2
          done
          [ -n "$status" ] || { echo "the modem doesn't answer (no QMI): nothing to do"; exit 0; }
          [ -n "$p" ] || { echo "no USIM on a present card after a minute (no SIM?)"; exit 0; }
          pick=$p
          qmicli -d qrtr://0 --uim-change-provisioning-session="slot=''${pick%%,*},activate=yes,session-type=primary-gw-provisioning,aid=''${pick#*,}"
          echo "the SIM's session: slot ''${pick%%,*}"
        '';
      };
    })
  ]);
}
