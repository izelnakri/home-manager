# CPU throttling before the Pi overheats. The mainline device tree knows one temperature only:
# 90 °C "critical", where the kernel powers the Pi off at once (a long build at 4 cores sat at
# 82-84 °C). Raspberry Pi's own kernel leaves throttling to the firmware; here nothing did, the
# clock stayed at 1.8 GHz all the way up.
#
# This adds what Raspberry Pi OS does: from 78 °C the kernel lowers the CPU clock step by step
# (step_wise governor, checked every second) until it holds 78, and gives it back below 74. In
# the kernel, so it works even when userspace is stuck (memory pressure). No cost below 78 °C.
#
# History: removed on 2026-12-04 ("the firmware already throttles, holding ~85 °C"). On
# 2026-12-12, 14 h into a day of builds (the Fairphone's system), the firmware's throttling
# didn't hold: "cpu-thermal: critical temperature reached", HARDWARE PROTECTION shutdown. So back,
# at 78 °C: this Pi has no heatsink or fan (a bare board), where even 1 GHz on four cores climbed
# past 85 °C. 78 leaves 12 °C to the power-off, and the clock can go all the way to 600 MHz.
# Full speed whenever it's cooler (short interactive bursts). With a heatsink + fan: 82.
#
# Check: `cat /sys/class/thermal/cooling_device0/type` (cpufreq-cpu0), under load
# `cat /sys/class/thermal/thermal_zone0/temp` stays near 78000 and scaling_cur_freq drops.
_:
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
              temperature = <78000>; /* m°C */
              hysteresis = <4000>;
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
}
