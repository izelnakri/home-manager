# sos-fp6-check: the Fairphone 6's hardware, checked on the phone itself with its real drivers and
# tools. A regression check for every upgrade (kernel, firmware, Mesa, ModemManager, ...):
#
#   sos-fp6-check            a table: each part pass / FAIL / known (+ what it saw); ~40 s: it
#                            measures (camera frames, storage and network speed, a Bluetooth scan)
#   sos-fp6-check --quick    presence and settings only, no measurements: ~5 s (the fast loop)
#   sos-fp6-check --json     the same, as JSON lines (for a log or a diff between upgrades)
#   sudo sos-fp6-check --suspend   calls and mobile data survive a real 30 s suspend
#   sudo sos-fp6-check --sms       a text to the phone's own number comes back (costs one SMS)
#   sudo sos-fp6-check --sms-sleep a text reaches the phone asleep, texts checks sleep again (one SMS, ~9 min)
#
# What's missing and how each gets built: hosts/fairphone-6-plus/ROADMAP.md.
#   make fp6-hwtest          from the Pi, over the USB cable (Makefile)
#
# "action": yours to do (the SIM's PIN), not a fault. "known": doesn't work in mainline Linux yet (postmarketOS's status for this phone, the wiki's
# table: speaker/mics, GPS, NFC, fingerprint, most sensors, 5 GHz Wi-Fi, the main camera). Those
# never fail the run; one that starts working is reported as "now works" (good news: move it).
# Exit status: the number of FAILs (0: everything that should work, works).
{ config, lib, pkgs, ... }:
let
  tools = with pkgs; [
    coreutils gnugrep gawk findutils util-linux iproute2 iw bluez libinput mesa-demos
    alsa-utils libcamera usbutils procps systemd networkmanager modemmanager kmod jq
    libqmi # qmicli: the modem's SMS routes and LTE domain
    iio-sensor-proxy # monitor-sensor: the compass heading
    vulkan-tools curl
  ];
  check = pkgs.writeShellApplication {
    name = "sos-fp6-check";
    runtimeInputs = tools;
    # Deliberate: conditions are passed in single quotes and eval'd (SC2016); ls on sysfs/dev
    # names, which are plain (SC2012, SC2010).
    excludeShellChecks = [ "SC2016" "SC2012" "SC2010" ];
    text = ''
      # Every part is checked and reported, whatever fails: no stop on the first error (the
      # application wrapper sets -e and pipefail; round 13: one failing probe ended the run).
      set +e +o pipefail
      [ "$(id -u)" = 0 ] || echo "(not root: some probes, the Wi-Fi scan among them, need it: sudo sos-fp6-check)" >&2
      json=""; quick=""
      suspend=""; sms=""
      for a in "$@"; do case "$a" in --json) json=1;; --quick) quick=1;; --suspend) suspend=1;; --sms) sms=1;; --sms-sleep) smssleep=1;; esac; done
      started=$(date +%s)
      # The Bluetooth scan runs alongside everything else (5 s), read at its row.
      if [ -z "$quick" ]; then
        (timeout 8 bluetoothctl --timeout 5 scan on >/dev/null 2>&1) & btscan=$!
      fi
      fails=0
      # result <part> <pass|FAIL|known|now-works> <what it saw>
      result() {
        if [ -n "$json" ]; then
          jq -cn --arg part "$1" --arg status "$2" --arg seen "$3" '{part: $part, status: $status, seen: $seen}'
        else
          printf '%-14s %-10s %s\n' "$1" "$2" "$3"
        fi
        [ "$2" != FAIL ] || fails=$((fails + 1))
      }
      # expect <part> <seen> <condition>: pass if the condition holds, else FAIL
      expect() { if eval "$3"; then result "$1" pass "$2"; else result "$1" FAIL "$2"; fi; }
      # known <part> <seen> <condition>: not expected to work; says so if it does now
      known() { if eval "$3"; then result "$1" now-works "$2"; else result "$1" known "$2"; fi; }
      sysfs() { cat "$@" 2>/dev/null | head -1 || true; }

      [ -n "$json" ] || printf '%-14s %-10s %s\n' PART STATUS SEEN

      # --sms: a text to the phone's own number comes back (one SMS; the phone's plan pays). 2026-12-14
      # texts from a Dutch number never arrived: this tells the phone (modem, ModemManager, the
      # Added signal Chats reads) apart from the network. ModemManager's own Added signal for the
      # text it creates is the check of the check: the monitor works. No message text is printed.
      if [ -n "$sms" ]; then
        [ "$(id -u)" = 0 ] || { echo "--sms: run it with sudo"; exit 2; }
        own=$(mmcli -m any -K 2>/dev/null | sed -n 's/^modem.generic.own-numbers.value\[1\] *: *//p')
        [ -n "$own" ] || own=$(journalctl -u imsd -b -o cat --no-pager 2>/dev/null | grep -oE 'tel:\+[0-9]{10,}' | tail -1 | sed 's/^tel://')
        expect own-number "own number known: $([ -n "$own" ] && echo yes || echo no)" '[ -n "$own" ]'
        mon=$(mktemp)
        timeout 130 busctl --system monitor --match "type='signal',interface='org.freedesktop.ModemManager1.Modem.Messaging',member='Added'" > "$mon" 2>/dev/null & monpid=$!
        sleep 2
        t0=$(date +%s)
        sp=$(mmcli -m any --messaging-create-sms="number='$own',text='sos-fp6-check sms loop'" 2>/dev/null | grep -oE '/org/freedesktop/ModemManager1/SMS/[0-9]+' | head -1) # (the full path: mmcli segfaulted deleting by "/SMS/N")
        sent=$(timeout 100 mmcli -s "''${sp##*/}" --send 2>&1 | grep -c "successfully sent" || true)
        expect sms-sent "sent to the own number through the modem: $([ "$sent" = 1 ] && echo yes || echo no)" '[ "$sent" = 1 ]'
        for _ in $(seq 120); do grep -q "BOOLEAN true" "$mon" && break; sleep 1; done
        back=$(grep -c "BOOLEAN true" "$mon" || true); seen=$(grep -c "BOOLEAN false" "$mon" || true)
        expect sms-monitor "ModemManager's Added signal seen for the created text: $seen" '[ "$seen" -ge 1 ]'
        expect sms-received "received back: $back after $(( $(date +%s) - t0 )) s (Chats saves and deletes it)" '[ "$back" -ge 1 ]'
        kill "$monpid" 2>/dev/null; rm -f "$mon"
        [ -z "$sp" ] || mmcli -m any --messaging-delete-sms="$sp" >/dev/null 2>&1 || true # the sent copy
        [ -n "$json" ] || printf '\n%d FAIL (%d s, --sms)\n' "$fails" "$(( $(date +%s) - started ))"
        exit $(( fails > 0 ))
      fi

      # --sms-sleep: a text reaches a sleeping phone, through the texts check (sos-fp6-sms-poll, every
      # 3 min: a text doesn't wake the phone by itself, 2026-12-15). Two sleeps of 4 min, the screen
      # off first through Phosh (as its idle timer does), the charger counted as battery for the
      # run: 1. no text: a texts-check wake goes back to sleep, mobile data and Bluetooth left
      # paused; the alarm's wake brings them back. 2. a text to the own number, sent as the
      # suspend starts (from a runtime drop-in of systemd-suspend): in hand before the alarm. One SMS.
      if [ -n "$smssleep" ]; then
        [ "$(id -u)" = 0 ] || { echo "--sms-sleep: run it with sudo"; exit 2; }
        own=$(mmcli -m any -K 2>/dev/null | sed -n 's/^modem.generic.own-numbers.value\[1\] *: *//p')
        [ -n "$own" ] || own=$(journalctl -u imsd -b -o cat --no-pager 2>/dev/null | grep -oE 'tel:\+[0-9]{10,}' | tail -1 | sed 's/^tel://')
        expect own-number "own number known: $([ -n "$own" ] && echo yes || echo no)" '[ -n "$own" ]'
        expect sms-poll-timer "texts check: $(systemctl is-active sos-fp6-sms-poll.timer), wakes the phone: $(systemctl show -p WakeSystem --value sos-fp6-sms-poll.timer)" '[ "$(systemctl is-active sos-fp6-sms-poll.timer)" = active ]'
        sess=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$4 == "seat0" { print $2 " " $3; exit }')
        uid=''${sess%% *}; user=''${sess#* }
        screen() { v=$1; shift; runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/"$uid"/bus busctl --user "$v" \
          org.gnome.Mutter.DisplayConfig /org/gnome/Mutter/DisplayConfig org.gnome.Mutter.DisplayConfig PowerSaveMode "$@"; }
        dropin=/run/systemd/system/systemd-suspend.service.d/sos-fp6-check-sms.conf
        # shellcheck disable=SC2329 # (run by the trap)
        cleanup() { rm -f /run/sos-fp6-quiet-wake.as-on-battery "$dropin"; systemctl daemon-reload; screen set-property i 0 2>/dev/null || true; }
        trap cleanup EXIT
        touch /run/sos-fp6-quiet-wake.as-on-battery
        sleep4() { # screen off, then a 4-min sleep; back when the alarm has woken it
          screen set-property i 3 2>/dev/null || true; sleep 2
          t0=$(date +%s); rtcwake -m no -s 240 >/dev/null; systemctl suspend
          while [ $(( $(date +%s) - t0 )) -lt 250 ]; do sleep 2; done
          sleep 8
        }
        # 1. no text
        sleep4
        ok=$(journalctl --since "@$t0" -o cat --no-pager | grep -c "quiet wake: back to sleep" || true)
        kept=$(journalctl --since "@$t0" -o cat --no-pager | grep -c "a quiet wake: mobile data stays paused" || true)
        wakes=$(journalctl -k --since "@$t0" -o cat --no-pager | grep -c "PM: suspend exit" || true)
        expect sms-poll-sleep "texts checks back to sleep: $ok (mobile data left paused: $kept), wakes: $wakes" '[ "$ok" -ge 1 ] && [ "$kept" -ge 1 ]'
        # The user's return. The alarm that ends the sleep is a timer too, so its wake is quiet
        # (data stays paused, and the phone sleeps again); a power-key wake isn't. What the sleep
        # hook does at such a wake, done here (held awake meanwhile): data and Bluetooth back.
        # Was: (checked right after the alarm's wake, as if it were the user's)
        systemd-inhibit --what=sleep --who=sos-fp6-check --why="checking the return" --mode=block sleep 90 2>/dev/null &
        hold=$!
        rm -f /run/sos-fp6-quiet-wake; echo user > /run/sos-fp6-wake.decided; screen set-property i 0 2>/dev/null || true
        systemctl start --no-block sos-fp6-data-back.service sos-fp6-bt-back.service
        for _ in $(seq 45); do nmcli -t -f TYPE,STATE device | grep -q "^gsm:connected" && bluetoothctl show 2>/dev/null | grep -q "Powered: yes" && break; sleep 1; done
        d=$(nmcli -t -f TYPE,STATE device | grep -c "^gsm:connected" || true); b=$(bluetoothctl show 2>/dev/null | grep -c "Powered: yes" || true)
        pkill -P "$hold" 2>/dev/null || true; wait "$hold" 2>/dev/null || true
        expect sms-poll-back "after the user's return: mobile data $d, Bluetooth $b" '[ "$d" = 1 ] && [ "$b" = 1 ]'
        # 2. a text, sent as the suspend starts
        mon=$(mktemp); log=/run/sos-fp6-check-sms-sent
        timeout 300 busctl --system monitor --match "type='signal',interface='org.freedesktop.ModemManager1.Modem.Messaging',member='Added'" > "$mon" 2>/dev/null & monpid=$!
        sp=$(mmcli -m any --messaging-create-sms="number='$own',text='sos-fp6-check sms while asleep'" 2>/dev/null | grep -oE '/org/freedesktop/ModemManager1/SMS/[0-9]+' | head -1)
        mkdir -p "''${dropin%/*}"; rm -f $log
        printf '[Service]\nExecStartPre=-/run/current-system/sw/bin/sh -c "/run/current-system/sw/bin/mmcli -s %s --send > %s 2>&1; /run/current-system/sw/bin/rm -f %s"\n' "$sp" $log "$dropin" > "$dropin"
        systemctl daemon-reload; sleep 1
        t0=$(( $(date +%s) + 2 )); sleep4 & s4=$! # (its own t0 is the subshell's)
        while kill -0 $s4 2>/dev/null; do grep -q "BOOLEAN true" "$mon" && { got=$(date +%s); break; }; sleep 1; done
        wait $s4
        sent=$(grep -c "successfully sent" $log 2>/dev/null || true)
        expect sms-sent "sent as the suspend started: $([ "$sent" = 1 ] && echo yes || echo no)" '[ "$sent" = 1 ]'
        expect sms-asleep "received while asleep, by a texts check: $([ -n "''${got:-}" ] && echo "after $(( got - t0 )) s (alarm at 240)" || echo no)" '[ -n "''${got:-}" ] && [ $(( got - t0 )) -lt 235 ]'
        kill "$monpid" 2>/dev/null; rm -f "$mon" $log
        [ -z "$sp" ] || mmcli -m any --messaging-delete-sms="$sp" >/dev/null 2>&1 || true
        [ -n "$json" ] || printf '\n%d FAIL (%d s, --sms-sleep)\n' "$fails" "$(( $(date +%s) - started ))"
        exit $(( fails > 0 ))
      fi

      # --suspend: calls survive a real suspend (30 s, the RTC wakes it). 2026-12-14 a sleeping
      # phone answered "busy": ModemManager removed the modem at suspend (and aborted), and
      # NetworkManager's disconnect of mobile data took the IMS PDN with it. Fails if any of
      # that comes back. (Plugged in, the phone may not stay asleep long: it still suspends.)
      if [ -n "$suspend" ]; then
        [ "$(id -u)" = 0 ] || { echo "--suspend: run it with sudo"; exit 2; }
        mm0=$(systemctl show ModemManager -p ActiveEnterTimestamp --value)
        ims0=$(systemctl show imsd -p ActiveEnterTimestamp --value)
        reg0=$(journalctl -u imsd -o cat -n 300 --no-pager 2>/dev/null | grep -E "REGISTERED|SIGTERM|engine stopped" | tail -1 | grep -c REGISTERED || true)
        bt0=$(bluetoothctl show 2>/dev/null | grep -c "Powered: yes" || true)
        t0=$(date +%s)
        # (The texts check's 3-min wake off while this measures: on again below.)
        poll_was=$(systemctl is-active sos-fp6-sms-poll.timer 2>/dev/null || true)
        systemctl stop sos-fp6-sms-poll.timer 2>/dev/null || true
        touch /run/sos-fp6-quiet-wake.off # (its alarm's wake is a timer's: not put back to sleep)
        rtcwake -m no -s 30 >/dev/null && systemctl suspend
        for _ in $(seq 90); do journalctl -b --since "@$t0" -o cat --no-pager | grep -q "PM: suspend exit" && break; sleep 1; done
        sleep 15 # (the watchdogs' time to act, if they would)
        since() { journalctl -b --since "@$t0" -o cat --no-pager "$@" 2>/dev/null; }
        slept=$(since -k | grep -c "PM: suspend exit" || true)
        expect suspended "suspend exits since the start: $slept" '[ "$slept" -ge 1 ]'
        # It stays asleep until the alarm: only calls, SMS and timers may wake it. (2026-12-14:
        # with mobile data up through the suspend, its traffic woke the phone within 1-6 s, every
        # time: awake all day on battery. The sleep hook now pauses mobile data, keeps the IMS PDN.)
        e0=$(since -k -o short-unix | grep -m1 "PM: suspend entry" | cut -d. -f1)
        e1=$(since -k -o short-unix | grep -m1 "PM: suspend exit" | cut -d. -f1)
        dur=$(( ''${e1:-0} - ''${e0:-0} ))
        expect asleep "asleep for $dur s of the alarm's 30" '[ "$dur" -ge 25 ]'
        rm -f /run/sos-fp6-quiet-wake.off
        [ "$poll_was" != active ] || systemctl start sos-fp6-sms-poll.timer
        # Bluetooth through the sleep: on before, on after (2026-12-14: one suspend crashed the chip
        # for good; the sos-fp6-bt sleep hook now powers it off for a sleep with nothing connected).
        for _ in $(seq 15); do bluetoothctl show 2>/dev/null | grep -q "Powered: yes" && break; sleep 1; done
        bt1=$(bluetoothctl show 2>/dev/null | grep -c "Powered: yes" || true)
        expect bt-kept "Bluetooth on before: $bt0, after: $bt1" '[ "$bt0" = 0 ] || [ "$bt1" = 1 ]'
        # Mobile data back: a connected bearer besides the IMS one, by ModemManager (NetworkManager
        # said "connected" with no bearer: 2026-12-14, data down after every sleep). Was:
        # data=$(nmcli -t -f TYPE,STATE device 2>/dev/null | grep -c "^gsm:connected$" || true)
        imsdev=$(sed -n 's/^DEV=//p' /run/imsd.env 2>/dev/null)
        data_up() { mmcli -m any -K 2>/dev/null | awk -F': ' '/modem.generic.bearers.value/ { print $2 }' | while read -r b; do
          k=$(mmcli -b "''${b##*/}" -K 2>/dev/null)
          grep -q "status.connected *: yes" <<<"$k" && ! grep -q "status.interface *: $imsdev\$" <<<"$k" && echo up
        done | grep -c up || true; }
        for _ in $(seq 30); do [ "$(data_up)" -ge 1 ] && break; sleep 1; done
        data=$(data_up)
        paused=$(since -t sos-fp6-sleep | grep -c "mobile data paused" || true)
        expect data-back "mobile data bearers up: $data after the resume (paused for the sleep: $paused)" '[ "$data" -ge 1 ] || [ "$paused" = 0 ]'
        mm1=$(systemctl show ModemManager -p ActiveEnterTimestamp --value)
        aborts=$(since -u ModemManager | grep -c "Bail out" || true)
        expect mm-kept "ModemManager $([ "$mm0" = "$mm1" ] && echo kept || echo restarted), aborts: $aborts" '[ "$mm0" = "$mm1" ] && [ "$aborts" = 0 ]'
        gone=$(since -u ModemManager | grep -c "bearer[0-9]*\] connection #[0-9]* finished" || true)
        # The IMS bearer: the one on imsd's interface (it has no APN of its own: profile 2).
        # (Was: mmcli --list-bearers, not an mmcli action, and a match on "apn: ims".)
        imsdev=$(sed -n 's/^DEV=//p' /run/imsd.env 2>/dev/null)
        ims=$(mmcli -m any -K 2>/dev/null | awk -F': ' '/modem.generic.bearers.value/ { print $2 }' | while read -r b; do
          k=$(mmcli -b "''${b##*/}" -K 2>/dev/null)
          grep -q "status.interface *: $imsdev\$" <<<"$k" && grep -q "status.connected *: yes" <<<"$k" && echo up
        done | head -1)
        expect ims-bearer "IMS bearer ''${ims:-down}; bearers ended during the suspend: $gone (mobile data's may)" '[ "$ims" = up ]'
        ims1=$(systemctl show imsd -p ActiveEnterTimestamp --value)
        rere=$(since -u sos-fp6-ims-watch | grep -c "re-registering" || true)
        expect imsd-kept "imsd $([ "$ims0" = "$ims1" ] && echo kept || echo restarted), watchdog re-registrations: $rere, registered before: $reg0" '[ "$ims0" = "$ims1" ] && [ "$rere" = 0 ] && [ "$reg0" = 1 ]'
        [ -n "$json" ] || printf '\n%d FAIL (%d s, --suspend)\n' "$fails" "$(( $(date +%s) - started ))"
        exit $(( fails > 0 ))
      fi

      # Display: the panel's connector, and its brightness control.
      st=$(sysfs /sys/class/drm/card*-DSI-*/status)
      bl=$(ls /sys/class/backlight 2>/dev/null | head -1)
      mode=$(sysfs /sys/class/drm/card*-DSI-*/modes)
      expect display "DSI $st ''${mode:-}, backlight ''${bl:-none}" '[ "$st" = connected ] && [ -n "$bl" ]'

      # CPU: all eight cores online, each cluster allowed its top clock (nothing capped it).
      online=$(sysfs /sys/devices/system/cpu/online)
      capped=$(for p in /sys/devices/system/cpu/cpufreq/policy*; do [ "$(sysfs "$p/scaling_max_freq")" = "$(sysfs "$p/cpuinfo_max_freq")" ] || basename "$p"; done | xargs)
      tops=$(for p in /sys/devices/system/cpu/cpufreq/policy*; do echo "$(( $(sysfs "$p/cpuinfo_max_freq") / 1000 ))"; done | xargs | tr ' ' /)
      expect cpu "online $online, top MHz $tops, $(sysfs /sys/devices/system/cpu/cpufreq/policy0/scaling_governor)''${capped:+, capped: $capped}" '[ "$online" = 0-7 ] && [ -z "$capped" ]'

      # GPU: its firmware loaded, and EGL renders on it (freedreno), not in software.
      fw=$(journalctl -k -b -o cat 2>/dev/null | grep -c 'loaded qcom/gen80300_sqe.fw' || true)
      rend=$(eglinfo -B -p gbm 2>/dev/null | grep -m1 -i 'OpenGL ES profile renderer' | cut -d: -f2- | xargs || true)
      # (The renderer decides: freedreno renders nothing without the firmware. The log line is
      # only a hint, gone after hours of uptime: Waydroid's Android logging overruns the kernel's
      # buffer, so it read "loaded 0×" with the GPU working (round 14).
      # Was: '[ "$fw" -gt 0 ] && [[ "$rend" == *FD* || "$rend" == *Adreno* ]]')
      expect gpu "renderer: ''${rend:-?} (firmware load in this boot's log: $fw×)" '[[ "$rend" == *FD* || "$rend" == *Adreno* ]]'
      # Vulkan (Turnip): what Monado (XR glasses) and Stardust render with.
      vk=$(timeout 10 vulkaninfo --summary 2>/dev/null | awk -F'= ' '/deviceName/ { print $2; exit }')
      vkv=$(timeout 10 vulkaninfo --summary 2>/dev/null | awk -F'= ' '/apiVersion/ { print $2; exit }')
      expect vulkan "''${vk:-none} ''${vkv:-}" '[[ "$vk" == *Turnip* || "$vk" == *Adreno* ]]'

      # Touch: a touchscreen input device.
      tp=$(libinput list-devices 2>/dev/null | awk '/^Device:/ { d = $0 } /Capabilities:.*touch/ { print d }' | head -1 | sed 's/^Device: *//')
      expect touch "''${tp:-no touchscreen}" '[ -n "$tp" ]'

      # Wi-Fi: the interface and networks around (2.4 GHz works; 5 GHz: known).
      if iw dev wlan0 info >/dev/null 2>&1; then
        # (a scan fails while another one runs, e.g. NetworkManager's right after a deploy: retry)
        scan=""
        for _ in 1 2 3 4 5; do
          scan=$(iw dev wlan0 scan 2>/dev/null || true)
          grep -q 'freq:' <<<"$scan" && break; sleep 3
        done
        n24=$(awk '/freq:/ { if ($2 < 3000) n++ } END { print n + 0 }' <<<"$scan")
        n5=$(awk '/freq:/ { if ($2 >= 5000) n++ } END { print n + 0 }' <<<"$scan")
        # (One scan misses networks: NetworkManager's list of recent scans counts too.)
        # (Also without root, where `iw scan` fails: the 2.4 GHz count too, 2026-12-12.)
        nm5=$(nmcli -t -f FREQ dev wifi list 2>/dev/null | awk '$1 + 0 >= 5000 { n++ } END { print n + 0 }')
        nm24=$(nmcli -t -f FREQ dev wifi list 2>/dev/null | awk '$1 + 0 > 0 && $1 + 0 < 3000 { n++ } END { print n + 0 }')
        [ "$nm5" -gt "$n5" ] && n5=$nm5
        [ "$nm24" -gt "$n24" ] && n24=$nm24
        expect wifi "wlan0, $n24 networks on 2.4 GHz" '[ "$n24" -gt 0 ]'
        # (5 GHz: "known" until round 15, when the Wi-Fi country made it work; none in range isn't a fault.)
        # known wifi-5ghz "$n5 networks on 5 GHz" '[ "$n5" -gt 0 ]'
        if [ "$n5" -gt 0 ]; then result wifi-5ghz pass "$n5 networks on 5 GHz"; else result wifi-5ghz known "no 5 GHz network in range"; fi
      else
        result wifi FAIL "no wlan0"
      fi

      # Its own Wi-Fi calibration (wifi-board.nix): without it, generic RF data, deaf on 5 GHz.
      wb=/lib/firmware/updates/ath11k/WCN6750/hw1.0/board-2.bin
      wbe=$(ath11k-board-add list "$wb" 2>/dev/null | awk -F'\t' '/Fairphone_Gen_6/ { print $3 " bytes, sha256 " $4 }')
      expect wifi-board "''${wbe:-no Fairphone_Gen_6 entry ($(systemctl is-active sos-fp6-wifi-board.service))}" '[ -n "$wbe" ]'

      # Bluetooth: a powered controller.
      bt=$(bluetoothctl show 2>/dev/null | awk '/Powered:/ { print $2 }' | head -1)
      expect bluetooth "controller powered: ''${bt:-none}" '[ "$bt" = yes ]'
      if [ -z "$quick" ]; then
        wait "$btscan" 2>/dev/null
        btn=$(bluetoothctl devices 2>/dev/null | wc -l)
        # (Seen around, cached ones included: the radio receives. 0 in an empty room isn't a fault.)
        if [ "$btn" -gt 0 ]; then result bt-scan pass "$btn devices seen"; else result bt-scan known "no devices in range"; fi
      fi

      # Modem: the DSP running, ModemManager sees it, the SIM, the network, data.
      mstate=$(for r in /sys/class/remoteproc/*; do [ "$(sysfs "$r/name")" = modem ] && sysfs "$r/state"; done | head -1)
      expect modem-dsp "remoteproc modem: ''${mstate:-absent}" '[ "$mstate" = running ]'
      # (ModemManager takes ~30 s to probe the QRTR modem after it starts: wait up to a minute.)
      mm=""
      if systemctl is-active -q ModemManager; then
        for _ in $(seq 30); do
          mm=$(mmcli -L 2>/dev/null | grep -o '/Modem/[0-9]*' | head -1 || true)
          [ -n "$mm" ] && break; sleep 2
        done
        why="no modem after 60 s"
      else why="ModemManager isn't running"; fi
      # No SIM card: ModemManager gives the modem up ("failed state: sim-missing") and later
      # lists none. Not broken: says so (round 14, the 6+ has no SIM; was a FAIL).
      if [ -z "$mm" ] && journalctl -b -u ModemManager -o cat 2>/dev/null | grep -q 'sim-missing'; then
        result modem known "no SIM card (ModemManager: sim-missing); put one in to test calls/data"
      else
        expect modem "ModemManager: ''${mm:-$why}" '[ -n "$mm" ]'
      fi
      if [ -n "$mm" ]; then
        m=$(mmcli -m "''${mm##*/}" -K 2>/dev/null || true)
        sim=$(awk -F': ' '/modem.generic.sim / { print $2 }' <<<"$m" | head -1)
        reg=$(awk -F': ' '/modem.3gpp.registration-state/ { print $2 }' <<<"$m" | head -1)
        op=$(awk -F': ' '/modem.3gpp.operator-name/ { print $2 }' <<<"$m" | head -1)
        sig=$(awk -F': ' '/modem.generic.signal-quality.value/ { print $2 }' <<<"$m" | head -1)
        tech=$(awk -F': ' '/modem.generic.access-technologies.value\[1\]/ { print $2 }' <<<"$m" | head -1)
        if [ -z "$sim" ] || [ "$sim" = "--" ]; then
          # No SIM card: nothing to register or connect with. Says so, network and data unchecked
          # (round 14; were three FAILs on a phone without one).
          result sim known "no SIM card: put one in to test the network, calls and mobile data"
        else
        lock=$(awk -F': ' '/modem.generic.unlock-required/ { print $2 }' <<<"$m" | head -1)
        # (sim-pin2: the PIN that guards fixed dialing, asked for nothing else; the SIM works.
        # It hid every network row, 2026-12-14. Was: … && [ "$lock" != none ]; then)
        [ "$lock" != sim-pin2 ] || lock=none
        if [ -n "$lock" ] && [ "$lock" != "--" ] && [ "$lock" != none ]; then
          # Yours to do, not a fault: the SIM wants its PIN (Phosh asks; or mmcli -i any --pin=...).
          # (Network and data need the unlocked SIM: not checked until then.)
          result sim-lock action "$lock: enter it (Phosh's prompt, or mmcli -i any --pin=<PIN>)"
        else
          expect network "''${reg:-?} ''${op:-} ''${tech:-} signal ''${sig:-?}%" '[ "$reg" = home ] || [ "$reg" = roaming ]'
          data=$(nmcli -t -f TYPE,STATE dev 2>/dev/null | grep -c '^gsm:connected' || true)
          expect mobile-data "gsm devices connected: $data" '[ "$data" -gt 0 ]'
          # The modem at its best: every band it supports enabled (a carrier profile or an old
          # setting can narrow them: abroad, a missing band is a missing network), 4G and 5G both
          # allowed (4G preferred: 5G here rides on a 4G anchor, and VoLTE stays on 4G).
          sb=$(grep -E '^modem.generic.supported-bands.value' <<<"$m" | awk -F': ' '{ print $2 }' | sort | paste -sd' ')
          cb=$(grep -E '^modem.generic.current-bands.value' <<<"$m" | awk -F': ' '{ print $2 }' | sort | paste -sd' ')
          nsb=$(wc -w <<<"$sb"); ncb=$(wc -w <<<"$cb")
          expect modem-bands "$ncb of $nsb bands enabled" '[ "$nsb" -gt 0 ] && [ "$sb" = "$cb" ]'
          modes=$(sed -n 's/^modem.generic.current-modes *: //p' <<<"$m" | head -1)
          expect modem-modes "''${modes:-?}" '[[ "$modes" == *"allowed: 4g, 5g"* ]]'
          # Calls: imsd's last word is a registration (not a stop or a failure). Only the verdict is
          # printed: imsd's lines can carry identifiers.
          ims=$(journalctl -u imsd -o cat -n 300 --no-pager 2>/dev/null | grep -E "REGISTERED|SIGTERM|engine stopped|register failed|Failed" | tail -1 | grep -c REGISTERED || true)
          expect volte "imsd $(systemctl is-active imsd 2>/dev/null), $([ "$ims" = 1 ] && echo registered || echo "not registered")" '[ "$ims" = 1 ] && systemctl -q is-active imsd'
          expect modem-guard "sos-fp6-modem-guard $(systemctl is-active sos-fp6-modem-guard 2>/dev/null)" 'systemctl -q is-active sos-fp6-modem-guard'
          # Texts, free (no SMS sent; --sms sends one): every link of the path a text takes that the
          # phone owns. 2026-12-14: texts from abroad never arrived; these rows say whether the
          # phone could have taken one (then it's the network's: the sender's report says).
          #   sms-network  the LTE registration carries SMS: CS+PS (SMS over SGs), or imsd takes
          #                them over IMS
          #   sms-routes   the modem stores and announces every class of text (none discarded)
          #   sms-store    ModemManager has room: texts nobody took pile up there (full: refused)
          #   sms-app      Chats listens (it takes each text from ModemManager, saves it, notifies)
          #   sms-mode     texts come where Chats looks: imsd's SMS over IMS off (Chats can't see those)
          #   sms-ims-lost no text the network sent over IMS was turned away
          smsip=$(journalctl -u imsd -b -o cat --no-pager 2>/dev/null | grep -oE "SMS over IP: (on|off)" | tail -1)
          if [ "$(id -u)" = 0 ]; then
            dom=$(timeout 10 qmicli -d qrtr://0 --nas-get-system-info 2>/dev/null | awk '/LTE service:/ { l=1 } l && /Domain:/ { gsub(/[ \t\x27]/, ""); sub(/Domain:/, ""); print; exit }')
            expect sms-network "LTE domain ''${dom:-?}, imsd ''${smsip:-?}" '[[ "$dom" == *cs* ]] || [ "$smsip" = "SMS over IP: on" ]'
            routes=$(timeout 10 qmicli -d qrtr://0 --wms-get-routes 2>/dev/null)
            nr=$(grep -c "Receipt Action" <<<"$routes" || true); ok=$(grep -c "Receipt Action: store-and-notify" <<<"$routes" || true)
            expect sms-routes "$ok of $nr routes store and notify" '[ "$nr" -gt 0 ] && [ "$ok" = "$nr" ]'
          fi
          nsms=$(mmcli -m any --messaging-list-sms 2>/dev/null | grep -c "/SMS/" || true)
          expect sms-store "$nsms texts waiting in ModemManager" '[ "$nsms" -lt 20 ]'
          chats=$(pgrep -fc "/bin/\.?chatty(-wrapped)? " || true) # (Was: "chatty.*--daemon|\.chatty-wrapped": it runs as chatty --gapplication-service)
          expect sms-app "Chats $([ "$chats" -gt 0 ] && echo listening || echo "not running (texts wait unseen)")" '[ "$chats" -gt 0 ]'
          expect sms-mode "imsd ''${smsip:-?} (Chats reads ModemManager only)" '[ "$smsip" != "SMS over IP: on" ]'
          guard=$(systemd-inhibit --list --no-legend 2>/dev/null | grep -c sos-fp6-call-guard || true)
          volte=$(timeout 5 busctl --system --json=short call net.catcrafts.IMS1 /net/catcrafts/IMS1 net.catcrafts.IMS1 GetStatus 2>/dev/null | grep -c '"registered":{"type":"b","data":true}' || true)
          cs=$(mmcli -m any -K 2>/dev/null | grep -E '^modem.generic.current-modes' | head -1 | grep -cE 'allowed:.*[23]g' || true)
          # (Held only where a call can come without VoLTE: 2G/3G allowed. 4G/5G only and no
          # VoLTE: nothing to hold for; the "Calls unavailable" notice says so.)
          expect call-guard "VoLTE registered: $volte, 2G/3G allowed: $cs, awake for calls without VoLTE: $guard ($(systemctl is-active sos-fp6-call-guard))" '[ "$(systemctl is-active sos-fp6-call-guard)" = active ] && { [ "$volte" = 1 ] || [ "$cs" = 0 ] || [ "$guard" -ge 1 ]; }'
          # Texts the network sent over IMS that imsd turned away (480, while SMS over IMS is off): each
          # one a text lost unless the network retried it over LTE. None in any boot to 2026-12-14;
          # any at all means this network delivers over IMS, and SMS over IMS (with a way into Chats)
          # is needed. (Counts only: imsd's lines carry the sender.)
          refused=$(journalctl -u imsd -o cat --no-pager 2>/dev/null | grep -c "SMS_OVER_IMS is off: 480" || true)
          expect sms-ims-lost "texts the network sent over IMS, refused: $refused (all boots)" '[ "$refused" = 0 ]'
        fi
        fi
      fi

      # Audio: the speakers' card (MILOS-Fairphone-Gen6, audio.nix: the AudioReach topology) and
      # the UCM profile ALSA finds for it (its "Speaker"). Expected since 2026-12-13; the microphone
      # stays a roadmap item (the WCD9378's driver). ROADMAP.md #2.
      # Was: known audio "$cards playback cards" '[ "$cards" -gt 0 ]'
      cards=$(aplay -l 2>/dev/null | grep -c '^card' || true)
      # (sudo drops ALSA_CONFIG_UCM2: from where NixOS writes it.)
      [ -n "''${ALSA_CONFIG_UCM2:-}" ] || eval "$(grep -s '^export ALSA_CONFIG_UCM2=' /etc/set-environment || true)"
      ucm=$(alsaucm -c hw:0 list _devices/HiFi 2>/dev/null | grep -oE 'Speaker|Mic' | sort | paste -sd, || true)
      expect audio "$cards playback cards, UCM: ''${ucm:-none}" '[ "$cards" -gt 0 ] && [ "$ucm" = Mic,Speaker ]'
      # (Was: … grep -o Speaker …, '[ "$ucm" = Speaker ]': before the microphone's driver.)

      # Cameras: what libcamera finds: the front and wide ones (since round 13 on this phone: 2;
      # was "known"). The main one (Sony IMX896) needs a newer kernel: a third would be news. ROADMAP.md #3.
      cams=$(cam -l 2>/dev/null | grep -cE '^[0-9]+:' || true)
      expect cameras "$cams cameras (libcamera)" '[ "$cams" -ge 2 ]'
      # Each one streaming: 15 frames, the rate they came at (the sensors give ~30 fps).
      if [ -z "$quick" ]; then
        for c in $(seq "$cams"); do
          out=$(timeout 15 cam -c "$c" --capture=15 2>/dev/null)
          n=$(grep -c 'seq:' <<<"$out" || true)
          fps=$(grep -o '([0-9.]* fps)' <<<"$out" | tail -5 | tr -d '(fps)' | awk '{ s += $1; n++ } END { if (n) printf "%.0f", s / n; else print 0 }')
          expect "camera-$c" "$n frames, ''${fps} fps" '[ "$n" -ge 10 ] && [ "$fps" -ge 20 ]'
        done
      fi
      known camera-main "$cams found (the main one would be a third)" '[ "$cams" -ge 3 ]'
      fl=$(ls -d /sys/class/leds/*flash* /sys/class/leds/*torch* 2>/dev/null | head -1)
      expect flashlight "''${fl:-no flash LED}" '[ -n "$fl" ]'

      # Battery and charging.
      bat=$(ls -d /sys/class/power_supply/*bat* 2>/dev/null | head -1)
      cap=$(sysfs "$bat/capacity"); bst=$(sysfs "$bat/status")
      expect battery "''${cap:-?}% ''${bst:-?}" '[ -n "$cap" ] && [ "$cap" -ge 0 ]'
      usb=$(for p in /sys/class/power_supply/*usb*; do sysfs "$p/online"; done | grep -c 1 || true)
      expect charger "usb supply online: $usb (plugged in for this test)" '[ "$usb" -gt 0 ]'

      # Vibration: an input device with force feedback.
      ff=$(grep -l '[1-9a-f]' /sys/class/input/input*/capabilities/ff 2>/dev/null | head -1)
      expect vibration "''${ff:+force-feedback device}" '[ -n "$ff" ]'

      # Storage: UFS (Android's partitions) and the microSD card.
      ufs=$(lsblk -dno NAME,TRAN 2>/dev/null | awk '$1 ~ /^sd/' | wc -l)
      sd=$(lsblk -dno NAME 2>/dev/null | grep -c '^mmcblk' || true)
      expect storage "$ufs UFS units, $sd SD card(s)" '[ "$ufs" -gt 0 ] && [ "$sd" -gt 0 ]'
      # UFS at its full link (HS-Gear 4, 2 lanes: ~1.3 GB/s read), the card near UHS-I's 104 MB/s.
      ufsd=$(ls -d /sys/devices/platform/soc@0/*ufs*/power_info 2>/dev/null | head -1)
      gear="$(sysfs "$ufsd/gear") x$(sysfs "$ufsd/lane")"
      if [ -z "$quick" ]; then
        rd() { timeout 10 dd if="$1" of=/dev/null bs=4M count="$2" iflag=direct 2>&1 | awk '/copied/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9.]+$/ && $(i+1) ~ /^s,?$/) t = $i } END { if (t) printf "%.0f", '"$2"' * 4 * 1.048576 / t; else print 0 }'; }
        # (Idle, the link scales down to Gear 1; the gear that counts is the one under the read.)
        # The best of two reads, after a short one that wakes the link up: right after a switch
        # (2026-12-13) one read caught Gear 1 at 119 MB/s and the card at 36, the system still
        # busy; a minute later 1209 and 90. Was: one read each, no warm-up.
        best() { local a b; a=$(rd "$1" "$2"); b=$(rd "$1" "$2"); [ "''${a:-0}" -ge "''${b:-0}" ] && echo "''${a:-0}" || echo "''${b:-0}"; }
        rd /dev/sda 8 >/dev/null
        (sleep 0.15; sysfs "$ufsd/gear" > /tmp/.sos-ufs-gear) &
        ufsr=$(best /dev/sda 100); wait; gear="$(cat /tmp/.sos-ufs-gear 2>/dev/null) x$(sysfs "$ufsd/lane")"; rm -f /tmp/.sos-ufs-gear
        sdr=0; [ -e /dev/mmcblk0 ] && sdr=$(best /dev/mmcblk0 25)
        expect ufs-speed "$gear, read $ufsr MB/s" '[[ "$gear" == "HS_GEAR4 x2" ]] && [ "$ufsr" -ge 800 ]'
        [ -e /dev/mmcblk0 ] && expect sd-speed "read $sdr MB/s" '[ "$sdr" -ge 40 ]'
      else
        # (Idle it scales down: the lanes only; the gear is measured in the full run.)
        expect ufs-speed "$gear now (idle scales down), $(sysfs "$ufsd/mode")" '[[ "$gear" == *x2 ]]'
      fi

      # USB: the device controller (the cable to a computer: SSH, the USB network).
      udc=$(ls /sys/class/udc 2>/dev/null | head -1); udcs=$(sysfs "/sys/class/udc/$udc/state")
      expect usb "''${udc:-no UDC} $udcs" '[ -n "$udc" ]'
      # USB-C as a host too (a dock, a keyboard): the port switches roles; DisplayLink's pieces.
      drole=$(sysfs /sys/class/typec/port0/data_role)
      expect usb-host "data roles: ''${drole:-none}" '[[ "$drole" == *host* ]]'
      evdi=$(lsmod | grep -c '^evdi' || true)
      dlm=$(systemctl show -p LoadState --value dlm.service)
      # (A deploy that brings evdi first: modules come from the booted system, so one restart.)
      if [ "$evdi" = 0 ] && ! find -L /run/booted-system/kernel-modules/lib/modules -name 'evdi.ko*' 2>/dev/null | grep -q . \
         && find -L /run/current-system/kernel-modules/lib/modules -name 'evdi.ko*' 2>/dev/null | grep -q .; then
        result dock action "evdi is new in this system: restart the phone once (DisplayLinkManager: $dlm)"
      else
        expect dock "evdi loaded: $evdi, DisplayLinkManager: $dlm" '[ "$evdi" -gt 0 ] && [ "$dlm" = loaded ]'
      fi

      # Sensors (accelerometer, light, proximity): through the ADSP's sensor hub (sensors.nix), as
      # iio-sensor-proxy reports them on D-Bus. All three since 2026-12-13 (PR #21's hexagonrpcd, the
      # udev tag): expected now. ROADMAP.md #4.
      # Was: iio=$(ls /sys/bus/iio/devices 2>/dev/null | grep -c device || true)
      #      known sensors "$iio IIO sensors" '[ "$iio" -gt 0 ]'
      has=$(for p in Accelerometer AmbientLight Proximity; do
        busctl get-property net.hadess.SensorProxy /net/hadess/SensorProxy net.hadess.SensorProxy "Has$p" 2>/dev/null | grep -q true && echo "$p"
      done | paste -sd, || true)
      expect sensors "''${has:-none} (hexagonrpcd: $(systemctl is-active hexagonrpcd-sensors || true))" '[ "$has" = Accelerometer,AmbientLight,Proximity ]'
      # The compass, on its own D-Bus path; a reading needs a claim, which only geoclue (and
      # root) may make: a heading from monitor-sensor, as root here (2026-12-13: ~19.6°, live).
      cmp=$(busctl get-property net.hadess.SensorProxy /net/hadess/SensorProxy/Compass net.hadess.SensorProxy.Compass HasCompass 2>/dev/null | grep -q true && echo yes || echo no)
      hdg=$(timeout 6 monitor-sensor --compass 2>/dev/null | awk '/heading changed/ { printf "%.0f", $4; exit }' || true)
      expect compass "present: $cmp, heading: ''${hdg:-none}°" '[ "$cmp" = yes ] && [ -n "$hdg" ]'
      # (Was: known sensors … '[ -n "$has" ]')

      # GPS, NFC, fingerprint: known (no mainline drivers yet). ROADMAP.md #6, #8, #9.
      known gps "$(ls /dev/gnss* 2>/dev/null | head -1)" '[ -e /dev/gnss0 ]'
      known nfc "$(ls /dev/nfc* 2>/dev/null | head -1)" 'ls /dev/nfc* >/dev/null 2>&1'

      # Thermal: the SoC's temperature readable (and not burning).
      t=$(sort -n /sys/class/thermal/thermal_zone*/temp 2>/dev/null | tail -1)
      expect thermal "hottest zone $((''${t:-0} / 1000)) °C" '[ -n "$t" ] && [ "$t" -lt 85000 ]'

      # The desktop and Android: Phosh up, the on-screen keyboard staying up, Waydroid's container.
      expect phosh "$(systemctl is-active phosh.service)" 'systemctl is-active -q phosh.service || systemctl is-active -q sos-hyprland.service'
      expect waydroid "$(systemctl is-active waydroid-container.service)" 'systemctl is-active -q waydroid-container.service'

      # Speed (round 15): the Wi-Fi rules of the country (not the world's "00": less power, 5 GHz
      # only passively), the link (band, rate; on 2.4 GHz while its 5 GHz twin is in range: yours
      # to join, the password isn't ours), flash without an I/O scheduler, compressed swap.
      cc=$(iw reg get 2>/dev/null | awk '/^global/ { g = 1; next } g && /^country/ { print substr($2, 1, 2); exit }')
      expect wifi-country "''${cc:-none} ($(readlink /etc/localtime 2>/dev/null | sed 's|.*zoneinfo/||'))" '[ -n "$cc" ] && [ "$cc" != 00 ]'
      # (Up to 20 s for a link: a new country or a deploy makes the Wi-Fi rescan and rejoin.)
      link=""
      for _ in $(seq 10); do
        link=$(iw dev wlan0 link 2>/dev/null || true)
        grep -q 'SSID:' <<<"$link" && break; sleep 2
      done
      ssid=$(awk -F': ' '/SSID:/ { print $2; exit }' <<<"$link")
      freq=$(awk '/freq:/ { print int($2); exit }' <<<"$link")
      rate=$(awk -F': ' '/tx bitrate:/ { split($2, r, " "); print r[1] " " r[2]; exit }' <<<"$link")
      if [ -z "$ssid" ]; then
        result wifi-link known "not connected to Wi-Fi"
      elif [ "''${freq:-0}" -ge 5000 ]; then
        result wifi-link pass "$ssid, $freq MHz, $rate"
      else
        base=''${ssid%%[._ -]2.4*}; base=''${base%%[._ -]2G*}
        twin=$(nmcli -t -f SSID,FREQ dev wifi list 2>/dev/null | awk -F: -v b="$base" '$1 != "" && index($1, b) == 1 && $2 + 0 >= 5000 { print $1; exit }')
        if [ -n "$twin" ]; then result wifi-link action "$ssid on 2.4 GHz ($rate); join \"$twin\" (5 GHz, in range) once"
        else result wifi-link pass "$ssid, $freq MHz, $rate (no 5 GHz twin in range)"; fi
      fi
      # The internet's real speed: 25 MB from Cloudflare's speed test (anonymous, nothing sent), at
      # most 10 s. Mobile data the same, on its own interface, when it's connected.
      speed() { curl -s -o /dev/null --max-time 10 ''${1:+--interface "$1"} -w '%{speed_download}' 'https://speed.cloudflare.com/__down?bytes=25000000' 2>/dev/null | awk '{ printf "%.0f", $1 * 8 / 1000000 }'; }
      if [ -z "$quick" ] && [ -n "$ssid" ]; then
        mbit=$(speed wlan0)
        expect net-speed "Wi-Fi download ''${mbit:-0} Mbit/s" '[ "''${mbit:-0}" -ge 5 ]'
      fi
      gsm=$(nmcli -t -f DEVICE,TYPE,STATE dev 2>/dev/null | awk -F: '$2 == "gsm" && $3 == "connected" { print $1; exit }')
      if [ -z "$quick" ] && [ -n "$gsm" ]; then
        mmbit=$(speed "$(nmcli -g GENERAL.IP-IFACE dev show "$gsm" 2>/dev/null)")
        # What the link should give: 5G (NR) with a fair signal ≥ 20 Mbit/s, 4G ≥ 5, else ≥ 1.
        # (Was: '[ "''${mmbit:-0}" -ge 1 ]' whatever the network.)
        want=1
        if [ "''${sig:-0}" -ge 50 ]; then
          case "$(grep -c '5gnr' <<<"$(grep '^modem.generic.access-technologies.value' <<<"''${m:-}")")" in
            0) [[ "''${tech:-}" == lte ]] && want=5 ;;
            *) want=20 ;;
          esac
        fi
        expect mobile-speed "mobile download ''${mmbit:-0} Mbit/s (''${tech:-?}, signal ''${sig:-?}%: wants ≥ $want)" '[ "''${mmbit:-0}" -ge "$want" ]'
      fi
      # TCP tuned for mobile links: BBR and fq, its pacing qdisc. This kernel has neither built in
      # (ROADMAP.md: the next kernel build); says "now-works" once it does.
      cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null); qd=$(sysctl -n net.core.default_qdisc 2>/dev/null)
      known tcp "congestion $cc, qdisc $qd (BBR + fq: the next kernel)" '[ "$cc" = bbr ] && [ "$qd" = fq ]'
      # Calls wake the phone from suspend: the sleep hook that keeps the CPU cluster wakeable by
      # the modem (modem.nix, sos-fp6-call-wake).
      hook=/etc/systemd/system-sleep/sos-fp6-call-wake
      expect call-wake "$([ -x "$hook" ] && echo "suspend hook installed" || echo "no suspend hook"), $(ls /sys/devices/system/cpu/cpu*/cpuidle/state2/disable 2>/dev/null | wc -l) CPUs with a deepest state" '[ -x "$hook" ]'
      sched=$(for q in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler; do [ -e "$q" ] && grep -o '\[[a-z-]*\]' "$q"; done | sort | uniq -c | xargs)
      expect io-scheduler "''${sched:-no disks}" '[ -n "$sched" ] && ! grep -qv "\[none\]" <<<"$(for q in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler; do [ -e "$q" ] && grep -o "\[[a-z-]*\]" "$q"; done)"'
      zram=$(swapon --noheadings --show=NAME,SIZE 2>/dev/null | awk '/zram/ { print $1 " " $2 }' | head -1)
      expect zram "''${zram:-no zram swap}" '[ -n "$zram" ]'
      # Bluetooth audio (the phone's audio until its speaker has a driver): the codecs, from
      # LDAC to LE Audio, and a wideband one for calls.
      bz=$(dirname "$(readlink -f "$(command -v pipewire)")")/../lib/spa-0.2/bluez5
      codecs=$(for c in ldac aptx aac lc3 hfp-msbc hfp-lc3-swb opus; do [ -e "$bz/libspa-codec-bluez5-$c.so" ] && printf '%s ' "$c"; done)
      expect bt-codecs "''${codecs:-none}" '[[ "$codecs" == *ldac* && "$codecs" == *aptx* && "$codecs" == *aac* && "$codecs" == *lc3* && "$codecs" == *msbc* ]]'
      # Android's sound: through the session's PipeWire (its Pulse socket in the container).
      wsnd=$(grep -c 'pulse/native' /var/lib/waydroid/lxc/waydroid/config_session 2>/dev/null || true)
      ppl=$(pgrep -c -x pipewire-pulse || true)
      expect waydroid-audio "pulse socket in the container: ''${wsnd:-0}, pipewire-pulse: ''${ppl:-0}" '[ "''${wsnd:-0}" -gt 0 ] && [ "''${ppl:-0}" -gt 0 ]'
      # Waydroid's graphics: software while its image's Mesa (26.0.8) doesn't know the Adreno 810
      # (waydroid-gapps.nix); the GPU would be news. ROADMAP.md #5.
      egl=$(awk -F' = ' '$1 == "ro.hardware.egl" { print $2 }' /var/lib/waydroid/waydroid.cfg 2>/dev/null)
      known waydroid-gpu "EGL: ''${egl:-?}" '[ -n "$egl" ] && [ "$egl" != swiftshader ]'

      [ -n "$json" ] || printf '\n%d FAIL (%d s%s)\n' "$fails" "$(( $(date +%s) - started ))" "''${quick:+, --quick}"
      exit "$fails"
    '';
  };
in
{
  config = lib.mkIf config.sos.fp6.enable {
    environment.systemPackages = [ check pkgs.libcamera ];
  };
}
