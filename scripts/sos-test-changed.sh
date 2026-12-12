#!/usr/bin/env bash
# Run only the checks the current code hasn't passed (scripts/sos-tests-needed.sh: exactly the ones
# a change affects), fastest first, and none started after the first failure (the running ones
# finish, so their logs are whole). Two at a time on a machine with 12 GB or more, one on less.
# Round 13: two on the Pi (8 GB) ran it out of memory: pi4-host's VM alone takes 4 GB, fp6-host's
# 3 GB, and the system and Nix need the rest; the session's own watchdog stopped the run. A
# second one also starts only with memory to spare (MIN_FREE_MB).
#
#   scripts/sos-test-changed.sh [system]      (make pi4-test-changed; holds the test lock itself)
#   SKIP="fp6-host-phone-kernel" by default: the phone's kernel for a VM, hours the first time.
#   PARALLEL=1 / 2: force one or two at a time. MIN_FREE_MB (default 6000): a second one's room.
#   ONLY="a b": just these (still only the ones the code hasn't passed).
set -uo pipefail
system=${1:-$(nix eval --raw --impure --expr builtins.currentSystem)}
skip=" ${SKIP-fp6-host-phone-kernel} "
total_mb=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
parallel=${PARALLEL:-$([ "$total_mb" -ge 12000 ] && echo 2 || echo 1)}
min_free=${MIN_FREE_MB:-6000}
logs=${LOGS:-$HOME/.cache/sos-tests}; mkdir -p "$logs"
jobs=(); [ "$(uname -m)" = aarch64 ] && jobs=(--max-jobs 1 --cores "$((4 / parallel > 0 ? 4 / parallel : 1))")
need=$(scripts/sos-tests-needed.sh "$system") || exit 2
todo=(); for c in $need; do
  [[ $skip == *" $c "* ]] && continue
  [ -z "${ONLY:-}" ] || [[ " $ONLY " == *" $c "* ]] || continue
  todo+=("$c")
done
[ ${#todo[@]} -gt 0 ] || { echo "Every check passes for this code (skipped:$skip)."; exit 0; }
echo "To run (${#todo[@]}, fastest first, $parallel at a time): ${todo[*]}"

free_mb() { awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo; }
declare -A pid_of=() start_of=()
failed=0 passed=0

run() { # check
  nix build -L --no-link "${jobs[@]}" "git+file://$PWD#checks.$system.$1" > "$logs/$1.log" 2>&1
}
reap() { # wait for one to end and report it
  local done_pid c rc
  wait -n -p done_pid "${pid_of[@]}"; rc=$?
  for c in "${!pid_of[@]}"; do [ "${pid_of[$c]}" = "$done_pid" ] && break; done
  unset "pid_of[$c]"
  if [ "$rc" = 0 ]; then
    printf '%-24s pass  %d s\n' "$c" "$((SECONDS - start_of[$c]))"; passed=$((passed + 1))
  else
    printf '%-24s FAIL  %d s   (log: %s)\n' "$c" "$((SECONDS - start_of[$c]))" "$logs/$c.log"
    grep -aE '!!! Test|Shell did not start|^error: (Cannot build|builder)|^[a-z0-9-]+> .*(SC[0-9]{4}|error:)' "$logs/$c.log" | grep -v tailscaled | head -8
    failed=$((failed + 1))
  fi
}

for c in "${todo[@]}"; do
  [ "$failed" = 0 ] || break
  # A free slot, and (for a second one) the memory for it.
  while [ "${#pid_of[@]}" -ge "$parallel" ] || { [ "${#pid_of[@]}" -gt 0 ] && [ "$(free_mb)" -lt "$min_free" ]; }; do
    if [ "${#pid_of[@]}" -ge "$parallel" ]; then reap; else sleep 20; fi
    [ "$failed" = 0 ] || break 2
  done
  start_of[$c]=$SECONDS
  run "$c" & pid_of[$c]=$!
  echo "started  $c"
done
while [ "${#pid_of[@]}" -gt 0 ]; do reap; done

if [ "$failed" -gt 0 ]; then
  echo "$failed failed, $passed passed (none started after the first failure)."; exit 1
fi
echo "All ${#todo[@]} passed."
