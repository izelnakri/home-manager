# Sleeping like a phone (2026-12-15). Measured: 93 mA asleep, 641 awake with the screen on
# (hosts/fairphone-6-plus/configuration.nix), yet the phone slept 14 min of 11.5 h:
#   - gnome-settings-daemon's power plugin turned the panel on at every resume (a desktop's
#     habit): each wake (imsd's keepalive every 30 min, anything) lit the screen for ~15 s;
#   - a text doesn't wake the phone (calls do: IPA reports a wakeup; the modem's QMI
#     indications come over glink, which doesn't): it waited in the modem until the next wake.
# Here:
#   1. sos-fp6-wake-reason (a sleep hook): which wakeup sources fired, from the kernel's
#      per-source counters (this kernel has no pm_wakeup_irq), logged at every wake. Only the RTC
#      (a timer: imsd's keepalive, the texts check) = a quiet wake: /run/sos-fp6-quiet-wake.
#   2. gnome-settings-daemon patched to leave the panel as it was after a quiet wake
#      (gsd-power-quiet-resume.patch); Phosh still wakes it for what needs the user.
#   3. sos-fp6-quiet-wake: after a quiet wake, ModemManager takes the texts the modem kept,
#      Chats stores and notifies; then, screen off, nothing playing, on battery: back to sleep
#      (a call's inhibitor refuses it). Mobile data and Bluetooth stay paused through it
#      (modem.nix, configuration.nix: their return skips a quiet wake). Otherwise all back.
#   4. sos-fp6-sms-poll: a 3-min wake timer, so a text waits at most 3 min (not imsd's 30).
#      Until the kernel wakes on texts by itself (ROADMAP).
# `sudo sos-fp6-check --sms-sleep` tests it end to end (one SMS).
{ config, lib, pkgs, ... }:
let
  quiet = "/run/sos-fp6-quiet-wake";
  gsdQuiet = pkgs.gnome-settings-daemon.overrideAttrs (o: {
    patches = (o.patches or [ ]) ++ [ ./gsd-power-quiet-resume.patch ];
  });
in
{
  # (Was: the script inline here; now a file, so tests/fp6-quiet-wake.nix runs the same one.)
  environment.etc."systemd/system-sleep/sos-fp6-wake-reason".source = pkgs.writeShellScript "sos-fp6-wake-reason" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep gawk util-linux systemd ])}
    exec ${pkgs.bash}/bin/bash ${./fp6-wake-reason.sh} "$@"
  '';

  systemd.services.sos-fp6-quiet-wake = {
    description = "After a quiet wake (a timer): texts in, then back to sleep";
    serviceConfig.Type = "oneshot";
    path = with pkgs; [ coreutils gnugrep gawk jq systemd util-linux config.networking.modemmanager.package ];
    # (Was: the script inline; now ./fp6-quiet-wake.sh, tested by tests/fp6-quiet-wake.nix.)
    script = "exec ${pkgs.bash}/bin/bash ${./fp6-quiet-wake.sh}";
  };

  systemd.timers.sos-fp6-sms-poll = {
    description = "Wake every 3 min: texts the modem kept (they don't wake the phone)";
    wantedBy = [ "timers.target" ];
    timerConfig = { OnCalendar = "*:0/3"; WakeSystem = true; AccuracySec = "1s"; };
  };
  systemd.services.sos-fp6-sms-poll = {
    description = "Texts check (the wake is the point: sos-fp6-quiet-wake does the rest)";
    serviceConfig = { Type = "oneshot"; ExecStart = "${pkgs.coreutils}/bin/true"; };
  };

  # Calls without VoLTE (2026-12-15): a VoLTE call comes over IMS on the data path (IPA: a wake
  # interrupt), but a call over 2G/3G (the modem's own voice: SOS_VOICE=modem, or 2G/3G allowed)
  # is announced by the modem's QMI voice service over glink, which doesn't wake the phone. While
  # imsd isn't registered, the modem is on a network and allows 2G/3G, for over 90 s
  # (re-registrations and handovers drop it briefly), the phone stays awake (screen off: a sleep
  # inhibitor), so such a call rings. With imsd (4G/5G only, the default) it never holds: no call
  # comes without VoLTE. Until the kernel wakes on the voice and text services (ROADMAP).
  systemd.services.sos-fp6-call-guard = {
    description = "Awake while calls can't wake the phone (no VoLTE registration)";
    wantedBy = [ "multi-user.target" ];
    after = [ "ModemManager.service" ];
    path = with pkgs; [ coreutils gnugrep gawk procps systemd util-linux config.networking.modemmanager.package ];
    serviceConfig = { Restart = "always"; RestartSec = 10; };
    # (Was: the script inline; now ./fp6-call-guard.sh, tested by tests/fp6-quiet-wake.nix.)
    script = "exec ${pkgs.bash}/bin/bash ${./fp6-call-guard.sh}";
  };

  # Phosh signals WakeUpScreen at every resume, and gsd-power keeps the panel on for 15 s on it
  # (traced 2026-12-15: dbus-monitor, gsd debug): on a quiet resume, Phosh doesn't
  # (pkgs/fairphone-fp6/patches/phosh/0002-quiet-resume.patch, hosts/fairphone-6-plus).
  systemd.user.services."mobi.phosh.Shell".environment.PHOSH_QUIET_RESUME_FILE = "/run/sos-fp6-quiet-wake";

  systemd.user.services."org.gnome.SettingsDaemon.Power" = {
    serviceConfig.ExecStart = [ "" "${gsdQuiet}/libexec/gsd-power" ];
    environment.GSD_POWER_QUIET_RESUME_FILE = quiet;
  };
}
