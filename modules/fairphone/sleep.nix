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
  environment.etc."systemd/system-sleep/sos-fp6-wake-reason".source = pkgs.writeShellScript "sos-fp6-wake-reason" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep gawk util-linux systemd ])}
    counts() { for w in /sys/class/wakeup/wakeup*; do printf '%s\t%s\n' "$(cat "$w/name" 2>/dev/null)" "$(cat "$w/event_count" 2>/dev/null)"; done; }
    case "$1" in
      pre)
        rm -f ${quiet}
        counts > /run/sos-fp6-wake.counts
        ;;
      post)
        fired=$(counts | awk -F'\t' 'NR == FNR { c[$1] = $2; next } ($1 in c) && $2 > c[$1] { print $1 }' /run/sos-fp6-wake.counts - | sort -u | paste -sd, -)
        # A timer's wake: the RTC fired, and nothing but timer machinery with it. The power key
        # (pon@1300:pwrkey), a call (3f40000.ipa), a charger (qcom-battmgr-usb/wls), a nameless
        # source: a wake for the user.
        timer=0; other=0
        while IFS= read -r n; do
          case "$n" in
            *rtc*) timer=1 ;;
            # (timer machinery; and what any resume counts: the microSD the root is on, the
            # battery's status. 2026-12-15: rtc, eventpoll, mmc0, [timerfd], qcom-battmgr-bat)
            alarmtimer*|"[timerfd]"|eventpoll|mmc[0-9]*|qcom-battmgr-bat) ;;
            *) other=1 ;;
          esac
        done < <(echo "$fired" | tr ',' '\n' | grep -v '^$')
        # (Off for sos-fp6-check --suspend's own measurement.)
        if [ "$timer" = 1 ] && [ "$other" = 0 ] && [ ! -e /run/sos-fp6-quiet-wake.off ]; then
          touch ${quiet}
          systemctl start --no-block sos-fp6-quiet-wake.service
          logger -t sos-fp6-sleep "woke by: $fired (a timer: quiet wake, the screen stays as it was)"
        else
          logger -t sos-fp6-sleep "woke by: ''${fired:-nothing counted}"
        fi
        ;;
    esac
    exit 0
  '';

  systemd.services.sos-fp6-quiet-wake = {
    description = "After a quiet wake (a timer): texts in, then back to sleep";
    serviceConfig.Type = "oneshot";
    path = with pkgs; [ coreutils gnugrep gawk jq systemd util-linux config.networking.modemmanager.package ];
    script = ''
      log() { logger -t sos-fp6-sleep "$*"; }
      sleep 6 # (after mobile data's and Bluetooth's return, at 4 s, has seen the mark and passed)
      # What the modem kept: ModemManager reads each text, Chats stores it and deletes it there.
      for _ in $(seq 20); do
        timeout 5 mmcli -m any --messaging-list-sms 2>/dev/null | grep -q "(received)" || break
        sleep 1
      done
      sleep 2 # (a new text's sound)
      sess=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$4 == "seat0" { print $2 " " $3; exit }')
      screen=""
      if [ -n "$sess" ]; then
        uid=''${sess%% *}; user=''${sess#* }
        screen=$(runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/"$uid"/bus \
          busctl --user get-property org.gnome.Mutter.DisplayConfig /org/gnome/Mutter/DisplayConfig \
          org.gnome.Mutter.DisplayConfig PowerSaveMode 2>/dev/null | awk '{ print $2 }')
      fi
      ac=$(cat /sys/class/power_supply/*/online 2>/dev/null | grep -c '^1' || true)
      [ ! -e /run/sos-fp6-quiet-wake.as-on-battery ] || ac=0 # (sos-fp6-check --sms-sleep, on the charger)
      playing=$(cat /proc/asound/card*/pcm*p/sub*/status 2>/dev/null | grep -c "state: RUNNING" || true)
      rm -f ${quiet}
      refused=""
      if [ -n "$screen" ] && [ "$screen" != 0 ] && [ "$ac" = 0 ] && [ "$playing" = 0 ]; then
        # Whoever blocks sleep keeps the phone awake (sos-fp6-call-guard, a download, a call).
        # Checked here: systemctl's own check (--check-inhibitors=yes) also refused whenever
        # anyone was logged in over SSH, and root's suspend without it passes over blockers.
        # Was: systemctl suspend --check-inhibitors=yes 2>/dev/null
        blockers=$(busctl --json=short call org.freedesktop.login1 /org/freedesktop/login1 \
            org.freedesktop.login1.Manager ListInhibitors 2>/dev/null |
          jq -r '.data[0][] | select(.[3] == "block" and (.[0] | split(":") | index("sleep"))) | .[1]' |
          paste -sd, -)
        if [ -n "$blockers" ]; then
          refused=", sleep blocked by: $blockers"
        elif refused=$(systemctl suspend --check-inhibitors=no 2>&1); then
          log "quiet wake: back to sleep"
          exit 0
        else
          refused=", suspend refused: $(echo "$refused" | head -1)"
        fi
      fi
      log "quiet wake: staying awake (screen power: ''${screen:-unknown}, charger: $ac, playing: $playing$refused)"
      systemctl start --no-block sos-fp6-data-back.service sos-fp6-bt-back.service
    '';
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
    script = ''
      log() { logger -t sos-fp6-call-guard "$*"; }
      hold=""; since=""
      while true; do
        volte=$(timeout 5 busctl --system --json=short call net.catcrafts.IMS1 /net/catcrafts/IMS1 net.catcrafts.IMS1 GetStatus 2>/dev/null | grep -c '"registered":{"type":"b","data":true}' || true)
        m=$(timeout 5 mmcli -m any -K 2>/dev/null || true)
        st=$(awk -F': ' '/^modem.generic.state  / { print $2; exit }' <<<"$m")
        case "$st" in registered|connected|connecting|disconnecting|searching) net=1 ;; *) net=0 ;; esac
        # Only where a call can come without VoLTE: 2G/3G allowed (fp6-carrier.py: with imsd the
        # modem is 4G/5G only, as a 2G/3G call has no sound on this phone; then without VoLTE no
        # call reaches the phone at all, and staying awake would only drain the battery: abroad
        # without VoLTE roaming, for the whole trip).
        cs=$(grep -E '^modem.generic.current-modes' <<<"$m" | head -1 | grep -cE 'allowed:.*[23]g' || true)
        # Was: if [ "$volte" = 0 ] && [ "$net" = 1 ]; then
        if [ "$volte" = 0 ] && [ "$net" = 1 ] && [ "$cs" = 1 ]; then
          since=''${since:-$(date +%s)}
          if [ -z "$hold" ] && [ $(( $(date +%s) - since )) -ge 90 ]; then
            systemd-inhibit --what=sleep --who=sos-fp6-call-guard --why="No VoLTE: a call would come over the modem's control channel, which doesn't wake the phone" --mode=block sleep infinity &
            hold=$!
            log "no VoLTE registration for 90 s (modem: $st): staying awake so calls ring"
          fi
        else
          since=""
          if [ -n "$hold" ]; then
            # (Its child first: systemd-inhibit then ends by itself, nothing left behind. The script
            # runs under set -e: wait's status for an ended process must not end it.)
            pkill -P "$hold" 2>/dev/null || true; wait "$hold" 2>/dev/null || true; hold=""
            log "VoLTE registered again (or no network, or 4G/5G only): sleep allowed"
          fi
        fi
        sleep 30
      done
    '';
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
