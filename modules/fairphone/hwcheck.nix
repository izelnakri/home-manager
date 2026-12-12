# sos-fp6-check: the Fairphone 6's hardware, checked on the phone itself with its real drivers and
# tools. A regression check for every upgrade (kernel, firmware, Mesa, ModemManager, ...):
#
#   sos-fp6-check            a table: each part pass / FAIL / known (+ what it saw)
#   sos-fp6-check --json     the same, as JSON lines (for a log or a diff between upgrades)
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
      json=""; [ "''${1:-}" = --json ] && json=1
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

      # Display: the panel's connector, and its brightness control.
      st=$(sysfs /sys/class/drm/card*-DSI-*/status)
      bl=$(ls /sys/class/backlight 2>/dev/null | head -1)
      expect display "DSI $st, backlight ''${bl:-none}" '[ "$st" = connected ] && [ -n "$bl" ]'

      # GPU: its firmware loaded, and EGL renders on it (freedreno), not in software.
      fw=$(journalctl -k -b -o cat 2>/dev/null | grep -c 'loaded qcom/gen80300_sqe.fw' || true)
      rend=$(eglinfo -B -p gbm 2>/dev/null | grep -m1 -i 'OpenGL ES profile renderer' | cut -d: -f2- | xargs || true)
      # (The renderer decides: freedreno renders nothing without the firmware. The log line is
      # only a hint, gone after hours of uptime: Waydroid's Android logging overruns the kernel's
      # buffer, so it read "loaded 0×" with the GPU working (round 14).
      # Was: '[ "$fw" -gt 0 ] && [[ "$rend" == *FD* || "$rend" == *Adreno* ]]')
      expect gpu "renderer: ''${rend:-?} (firmware load in this boot's log: $fw×)" '[[ "$rend" == *FD* || "$rend" == *Adreno* ]]'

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
        expect wifi "wlan0, $n24 networks on 2.4 GHz" '[ "$n24" -gt 0 ]'
        known wifi-5ghz "$n5 networks on 5 GHz" '[ "$n5" -gt 0 ]'
      else
        result wifi FAIL "no wlan0"
      fi

      # Bluetooth: a powered controller.
      bt=$(bluetoothctl show 2>/dev/null | awk '/Powered:/ { print $2 }' | head -1)
      expect bluetooth "controller powered: ''${bt:-none}" '[ "$bt" = yes ]'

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
        if [ -n "$lock" ] && [ "$lock" != "--" ] && [ "$lock" != none ]; then
          # Yours to do, not a fault: the SIM wants its PIN (Phosh asks; or mmcli -i any --pin=...).
          # (Network and data need the unlocked SIM: not checked until then.)
          result sim-lock action "$lock: enter it (Phosh's prompt, or mmcli -i any --pin=<PIN>)"
        else
          expect network "''${reg:-?} ''${op:-} ''${tech:-} signal ''${sig:-?}%" '[ "$reg" = home ] || [ "$reg" = roaming ]'
          data=$(nmcli -t -f TYPE,STATE dev 2>/dev/null | grep -c '^gsm:connected' || true)
          expect mobile-data "gsm devices connected: $data" '[ "$data" -gt 0 ]'
        fi
        fi
      fi

      # Audio: sound cards; the speaker and microphones: known (not in mainline yet).
      cards=$(aplay -l 2>/dev/null | grep -c '^card' || true)
      known audio "$cards playback cards" '[ "$cards" -gt 0 ]'

      # Cameras: what libcamera finds: the front and wide ones (since round 13 on this phone: 2;
      # was "known"). The main one (Sony IMX896) needs a newer kernel: a third would be news.
      cams=$(cam -l 2>/dev/null | grep -cE '^[0-9]+:' || true)
      expect cameras "$cams cameras (libcamera)" '[ "$cams" -ge 2 ]'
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

      # USB: the device controller (the cable to a computer: SSH, the USB network).
      udc=$(ls /sys/class/udc 2>/dev/null | head -1); udcs=$(sysfs "/sys/class/udc/$udc/state")
      expect usb "''${udc:-no UDC} $udcs" '[ -n "$udc" ]'

      # Sensors (accelerometer, light, proximity...): known; the hall sensor works upstream.
      iio=$(ls /sys/bus/iio/devices 2>/dev/null | grep -c device || true)
      known sensors "$iio IIO sensors" '[ "$iio" -gt 0 ]'

      # GPS, NFC, fingerprint: known (no mainline drivers yet).
      known gps "$(ls /dev/gnss* 2>/dev/null | head -1)" '[ -e /dev/gnss0 ]'
      known nfc "$(ls /dev/nfc* 2>/dev/null | head -1)" 'ls /dev/nfc* >/dev/null 2>&1'

      # Thermal: the SoC's temperature readable (and not burning).
      t=$(sort -n /sys/class/thermal/thermal_zone*/temp 2>/dev/null | tail -1)
      expect thermal "hottest zone $((''${t:-0} / 1000)) °C" '[ -n "$t" ] && [ "$t" -lt 85000 ]'

      # The desktop and Android: Phosh up, the on-screen keyboard staying up, Waydroid's container.
      expect phosh "$(systemctl is-active phosh.service)" 'systemctl is-active -q phosh.service || systemctl is-active -q sos-hyprland.service'
      expect waydroid "$(systemctl is-active waydroid-container.service)" 'systemctl is-active -q waydroid-container.service'

      [ -n "$json" ] || printf '\n%d FAIL\n' "$fails"
      exit "$fails"
    '';
  };
in
{
  config = lib.mkIf config.sos.fp6.enable {
    environment.systemPackages = [ check pkgs.libcamera ];
  };
}
