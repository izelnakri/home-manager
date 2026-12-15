# Shared by the diag scripts (sourced; hidden so `sd` doesn't list it).
have() { command -v "$1" >/dev/null 2>&1; }
# Colour only on a terminal, so saved reports (`sd diag all --save`) stay plain text.
section() { if [ -t 1 ]; then printf '\n\033[1;34m== %s\033[0m\n' "$*"; else printf '\n== %s\n' "$*"; fi; }
kv() { printf '  %-22s %s\n' "$1" "${2:-?}"; }
# Run a command if present, indented; otherwise say what's missing.
try() { if have "$1"; then "$@" 2>&1 | sed 's/^/  /'; else echo "  ($1 not installed)"; fi; }
# 93784 -> "1d 2h 3m"
human_secs() { awk -v s="${1%.*}" 'BEGIN { d = int(s / 86400); h = int(s % 86400 / 3600); m = int(s % 3600 / 60);
  printf "%s%s%dm", (d ? d "d " : ""), (d || h ? h "h " : ""), m }'; }
read1() { [ -r "$1" ] && tr -d '\0' < "$1" 2>/dev/null; }
