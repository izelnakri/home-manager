# CPU throttling before the Fairphone gets too hot. milos-mainline's device tree has only the
# critical trips (110/115 °C: power off) for the CPU zones, no passive ones, so the kernel never
# lowers the clock: a kernel build on all 8 cores, charging, sat at 94-95 °C on every CPU zone at
# full speed (1.8/2.4/2.7 GHz), the battery at 45 °C (2026-12-13). Capping the fast cores at
# 1.8 GHz brought it to 63 °C within a minute.
#
# So, what the missing passive trips would do, from userspace: every 3 s the hottest CPU zone;
# from 85 °C the fast clusters (policy4: 2.4 GHz, policy7: 2.7 GHz) lose a step (to 2.2, 1.8,
# then 1.4 GHz: the smallest cut that holds), back a step below 75 °C. Any load, not only builds.
# Nothing changes below 85 °C, where everyday use stays (it comes in bursts): full speed.
# (Like the Pi's thermal.nix, where the kernel does it from a device-tree overlay; the phone's
# zones are many, so here a small loop.)
#
# Check: under a long build `journalctl -u sos-fp6-thermal` shows the steps, and
# `cat /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq` drops, the CPU zones under ~90.
_:
{
  systemd.services.sos-fp6-thermal = {
    description = "CPU throttling from 85 °C (the device tree has no passive trips)";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = { Restart = "always"; RestartSec = 5; Nice = -5; };
    script = ''
      hot() { # the hottest CPU zone, °C
        m=0
        for z in /sys/class/thermal/thermal_zone*; do
          case $(cat "$z/type" 2>/dev/null) in cpu*) ;; *) continue ;; esac
          t=$(( $(cat "$z/temp" 2>/dev/null || echo 0) / 1000 )); [ "$t" -le "$m" ] || m=$t
        done
        echo "$m"
      }
      cap() { # step: 0 full speed, 1 at most 2.2 GHz, 2 1.8 GHz, 3 1.4 GHz (the kernel takes the nearest below)
        for p in /sys/devices/system/cpu/cpufreq/policy4 /sys/devices/system/cpu/cpufreq/policy7; do
          [ -d "$p" ] || continue
          case $1 in 0) f=$(cat "$p/cpuinfo_max_freq") ;; 1) f=2208000 ;; 2) f=1804800 ;; *) f=1401600 ;; esac
          # (Was: 1) 1804800, else 1401600: the first step cut more than it needed to.)
          echo "$f" > "$p/scaling_max_freq"
        done
      }
      step=0; cap 0
      while :; do
        t=$(hot)
        if [ "$t" -ge 85 ] && [ "$step" -lt 3 ]; then
          step=$((step + 1)); cap "$step"; echo "$t °C: fast cores capped (step $step)"; sleep 15
        elif [ "$t" -lt 75 ] && [ "$step" -gt 0 ]; then
          step=$((step - 1)); cap "$step"; echo "$t °C: a step back (step $step)"; sleep 30
        fi
        sleep 3
      done
    '';
  };
}
