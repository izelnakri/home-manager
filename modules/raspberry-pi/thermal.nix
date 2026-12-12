# CPU throttling before the Pi overheats. The mainline device tree knows one temperature only:
# 90 °C "critical", where the kernel powers the Pi off at once (a long build at 4 cores sat at
# 82-84 °C). Raspberry Pi's own kernel leaves throttling to the firmware; here nothing did, the
# clock stayed at 1.8 GHz all the way up.
#
# This adds what Raspberry Pi OS does: from 80 °C the kernel lowers the CPU clock step by step
# (step_wise governor, checked every second) until it holds 80, and gives it back below 77. In
# the kernel, so it works even when userspace is stuck (memory pressure). No cost below 80 °C.
#
# History: removed on 2026-12-04 ("the firmware already throttles, holding ~85 °C"). On
# 2026-12-12, 14 h into a day of builds (the Fairphone's system), the firmware's throttling
# didn't hold: "cpu-thermal: critical temperature reached", HARDWARE PROTECTION shutdown. So back,
# at 80 °C: this Pi has no heatsink or fan (a bare board), where even 1 GHz on four cores climbed
# past 85 °C. (Was 78, the first day; 80 keeps full speed longer under everyday loads.) The trip
# is what costs speed, not the floor: the clock may go all the way to 600 MHz, and only does when
# nothing faster stays cool; a higher floor (1 GHz) would have let it reach the 90 °C power-off.
# 10 °C of margin with a 1 s poll, and sos-thermal-builds below at 86. With a heatsink + fan: 82.
#
# Check: `cat /sys/class/thermal/cooling_device0/type` (cpufreq-cpu0), under load
# `cat /sys/class/thermal/thermal_zone0/temp` stays near 80000 and scaling_cur_freq drops.
{ config, pkgs, ... }:
{
  hardware.deviceTree.overlays = [
    {
      name = "cpu-throttle";
      filter = "bcm2711-rpi-4-b.dtb";
      dtsText = ''
        /dts-v1/;
        /plugin/;

        / {
          compatible = "brcm,bcm2711";
        };

        /* The CPUs as a cooling device (cpufreq: the clock steps 600..1800 MHz). */
        &cpu0 { #cooling-cells = <2>; };
        &cpu1 { #cooling-cells = <2>; };
        &cpu2 { #cooling-cells = <2>; };
        &cpu3 { #cooling-cells = <2>; };

        &cpu_thermal {
          polling-delay-passive = <1000>; /* ms; 0 (the default) never re-checks while hot */
          trips {
            cpu_passive: cpu-passive {
              temperature = <80000>; /* m°C */
              hysteresis = <3000>;
              type = "passive";
            };
          };
          cooling-maps {
            map-passive {
              trip = <&cpu_passive>;
              /* any clock step: 0xffffffff = THERMAL_NO_LIMIT */
              cooling-device = <&cpu0 0xffffffff 0xffffffff>;
            };
          };
        };
      '';
    }
  ];

  # Below 600 MHz there is no clock left to take, and on this bare board four busy cores at
  # 600 MHz still sat at 83-85 °C (2026-12-12). The last step before 90: less work. This kernel
  # can't take cores offline (no CPU hotplug), so the builds' cgroup gets fewer: from 86 °C
  # nix-daemon (every build and test VM) is held to 2 cores' worth, then 1; back by a step at
  # 80 °C or less. The desktop and SSH are never limited. `journalctl -u sos-thermal-builds`.
  systemd.services.sos-thermal-builds = {
    description = "Fewer cores for builds when 600 MHz isn't cool enough (no heatsink)";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils config.systemd.package ];
    script = ''
      temp() { echo $(( $(cat /sys/class/thermal/thermal_zone0/temp) / 1000 )); }
      set_quota() { systemctl set-property --runtime nix-daemon.service CPUQuota="$1"; }
      trap 'set_quota ""; exit 0' TERM INT
      q=0 # 0: no limit, 1: 200 %, 2: 100 %
      set_quota ""
      while :; do
        t=$(temp)
        if [ "$t" -ge 86 ] && [ $q -lt 2 ]; then
          q=$((q + 1)); [ $q = 1 ] && set_quota 200% || set_quota 100%
          echo "''${t} °C: builds held to $((3 - q)) core(s)' worth"; sleep 20
        elif [ "$t" -le 80 ] && [ $q -gt 0 ]; then
          q=$((q - 1)); [ $q = 1 ] && set_quota 200% || set_quota ""
          echo "''${t} °C: builds back to $([ $q = 0 ] && echo all || echo 2) cores"; sleep 30
        fi
        sleep 3
      done
    '';
    serviceConfig.Restart = "always";
  };
}
