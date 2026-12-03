#!/bin/bash

source ~/.config/ironbar/scripts/variables.sh

# Function to get CPU percentage
get_cpu_percent() {
    cpu_percent=$(top -bn1 | grep "Cpu(s)" | sed "s/.*, *\([0-9.]*\)%* id.*/\1/" | awk '{print 100 - $1}')
    cpu_percent_int=$(printf "%.0f" "$cpu_percent")
    echo "$cpu_percent_int"
}

# The clock speed the cores run at now, averaged ("1.80 GHz"; root-free: scaling_cur_freq, as
# the kernel set it). Low when idle is normal (the governor saves power); low under load means
# it's being held back, see get_cpu_warning. No cpufreq (a VM): the 1-minute load average.
get_cpu_detail() {
    local d sum=0 n=0
    for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
        [ -r "$d/scaling_cur_freq" ] || continue
        sum=$((sum + $(cat "$d/scaling_cur_freq"))) # kHz
        n=$((n + 1))
    done
    if [ "$n" -gt 0 ]; then
        awk -v s="$sum" -v n="$n" 'BEGIN { printf "%.2f GHz", s / n / 1000000 }'
    else
        # (was shown as "GHz"; it's the number of processes running or waiting, not a speed)
        uptime | awk -F'load average: ' '{ split($2, l, ","); printf "load %.2f", l[1] }'
    fi
}

# Why the CPU is slower than it can be, shown outside the [details] so narrow screens keep it:
# - capped: the kernel lowered the top speed (scaling_max_freq < cpuinfo_max_freq), e.g. too hot.
# - low voltage (Raspberry Pi: rpi_volt's alarm): a weak power supply or cable; the firmware
#   then slows the CPU without telling the kernel, so the speed above can't show it.
get_cpu_warning() {
    local d max=0 top=0 h
    for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
        [ -r "$d/scaling_max_freq" ] && [ -r "$d/cpuinfo_max_freq" ] || continue
        if [ "$(cat "$d/scaling_max_freq")" -lt "$(cat "$d/cpuinfo_max_freq")" ]; then
            max=$(cat "$d/scaling_max_freq")
            top=$(cat "$d/cpuinfo_max_freq")
        fi
    done
    if [ "$max" -gt 0 ]; then
        awk -v m="$max" -v t="$top" -v c="$orange_color" \
            'BEGIN { printf " <span color=\"%s\">(capped: %.1f of %.1f GHz)</span>", c, m / 1e6, t / 1e6 }'
    fi
    for h in /sys/class/hwmon/hwmon*; do
        [ "$(cat "$h/name" 2>/dev/null)" = rpi_volt ] || continue
        [ "$(cat "$h/in0_lcrit_alarm" 2>/dev/null)" = 1 ] &&
            printf " <span color=\"%s\">(low voltage)</span>" "$red_color"
    done
}

get_load_color() {
  if [ $1 -gt 90 ]; then
      echo $red_color
  elif [ $1 -gt 75 ]; then
      echo $orange_color
  else
      echo $green_color
  fi
}

main() {
    cpu_percent=$(get_cpu_percent)
    cpu_detail=$(get_cpu_detail)
    load_color=$(get_load_color $cpu_percent)

    echo "<span color='$load_color'>💻 $cpu_percent% [$cpu_detail]</span>$(get_cpu_warning)"
}

main | compact_if_narrow
