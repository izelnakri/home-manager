# sos-notify [--option=value ...] SUMMARY [BODY]
#   A desktop notification in every Hyprland session on the Pi: from a system service (as root:
#   each session's user) or from a user's own session. Options go to notify-send (--urgency=,
#   --expire-time=, --app-name=, --action=default=Accept ...; use the --opt=value form), and like
#   notify-send it prints the action clicked (--action: waits for the click or the timeout).
#
#   mako (home/notifications.nix) shows it. Hyprland's own overlay shows it too while the session
#   is locked (a lock screen hides other windows and notifications, Hyprland draws its overlay
#   above it) or when mako isn't running.
# Used by bt-access.nix (pairing request, with an Accept button) and xr-glasses.nix.
{ lib, writeShellScriptBin, coreutils, util-linux, procps, libnotify }:
writeShellScriptBin "sos-notify" ''
  # hyprctl: the system's own (/run/current-system/sw/bin; no desktop: no sessions, nothing to do).
  export PATH=${lib.makeBinPath [ coreutils util-linux procps libnotify ]}:/run/current-system/sw/bin:$PATH
  opts=() words=()
  for a in "$@"; do case "$a" in -*) opts+=("$a") ;; *) words+=("$a") ;; esac; done
  [ "''${#words[@]}" -ge 1 ] || { echo "usage: sos-notify [--opt=value ...] SUMMARY [BODY]" >&2; exit 2; }
  overlay_ms=10000
  for o in "''${opts[@]}"; do case "$o" in --expire-time=*|-t=*) overlay_ms=''${o#*=} ;; esac; done
  text="''${words[0]}''${words[1]:+: ''${words[1]}}"

  me=$(id -u)
  as() { # as UID CMD...: run in that user's session environment
    local uid=$1; shift
    local env=(XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus")
    if [ "$me" = 0 ] && [ "$uid" != 0 ]; then runuser -u "$(id -nu "$uid")" -- env "''${env[@]}" "$@"
    else env "''${env[@]}" "$@"; fi
  }
  seen=" "
  for d in /run/user/*/hypr/*/; do
    [ -S "$d.socket.sock" ] || continue # a live Hyprland instance (stale directories have none)
    uid=$(stat -c %u "$d"); sig=$(basename "$d")
    [ "$me" = 0 ] || [ "$uid" = "$me" ] || continue
    overlay() { as "$uid" env HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl notify 1 "$overlay_ms" 0 "$text" >/dev/null 2>&1 || true; }
    locked=false; pgrep -u "$uid" -x hyprlock >/dev/null && locked=true
    $locked && overlay
    case "$seen" in *" $uid "*) continue ;; esac # one notification per user (one D-Bus session)
    seen="$seen$uid "
    ( as "$uid" notify-send "''${opts[@]}" "''${words[@]}" 2>/dev/null || $locked || overlay ) &
  done
  wait
''
