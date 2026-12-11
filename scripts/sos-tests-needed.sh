#!/usr/bin/env bash
# The checks the current code hasn't passed yet: exactly the ones a change affects (round 13).
#
# A check's result is in the Nix store only once it passed, and its path changes with anything it
# depends on (a script, a module, nixpkgs). So "no result for this path yet" = "affected by a
# change since it last passed": no hand-kept map from files to tests to go stale. Fastest first
# (seconds, then the VMs by their usual length), so a failure shows up early.
#
#   scripts/sos-tests-needed.sh [system]        names, one per line, in the order to run them
#
# One evaluation of every check (a few GB on the Pi): run it under the test lock (make does).
set -euo pipefail
system=${1:-$(nix eval --raw --impure --expr builtins.currentSystem)}
flake=${FLAKE:-git+file://$PWD}
# The usual order: no-VM checks, then VMs from shortest to longest (minutes on the Pi).
order=(sos-menu fp6-boot fp6-firmware fp6-storage sos-bt-keepalive sos-headset sos-rust sos-route bt-access sos-dashboard
  sos-usb-access sos-usb-tether sos-printing sos-share tailnet-sites pi4-services sos-hotspot
  sos-netd sos-sync sos-uboot-once pi4-boot-menu fp6-host sos-unlock pi4-host fp6-host-phone-kernel)
# "name outPath" per line, straight from Nix (no jq on the Pi).
# Captured first: an evaluation error must stop here (round 13: in a `< <(...)` it was lost, the
# list came out empty and the runner said "every check passes" without running one).
# shellcheck disable=SC2016 # (the Nix expression: its ${n} is Nix's)
list=$(nix eval --raw "$flake#checks.$system" \
  --apply 'cs: builtins.concatStringsSep "\n" (map (n: n + " " + cs.${n}.outPath) (builtins.attrNames cs)) + "\n"') ||
  { echo "sos-tests-needed: the checks don't evaluate (above): nothing can count as passed" >&2; exit 2; }
declare -A out=()
while read -r n p; do [ -n "$n" ] && out[$n]=$p; done <<<"$list"
[ "${#out[@]}" -gt 0 ] || { echo "sos-tests-needed: no checks found for $system" >&2; exit 2; }
listed=" ${order[*]} "
extra=$(for m in "${!out[@]}"; do [[ $listed == *" $m "* ]] || echo "$m"; done | sort)
# shellcheck disable=SC2086 # (extra: names, one per word)
for n in "${order[@]}" $extra; do
  p=${out[$n]:-}
  [ -n "$p" ] || continue # (not a check on this system)
  [ -e "$p" ] || nix path-info "$p" >/dev/null 2>&1 || echo "$n"
done
