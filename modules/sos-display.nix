# Each screen's mode, chosen for a person working on it (round 15): the sharpest mode at ~60 Hz
# whose pixels per second fit what this machine can draw and send, instead of Hyprland's
# "preferred" (a 4K screen's 3840x2160@60: ~500 Mpx/s). On DisplayLink the host's CPU compresses
# every changed pixel and the USB link carries it, so the budget also follows the link: USB 2.0
# gets 1080p. Typing and scrolling stay smooth (60 Hz over more pixels at 30 Hz), text as sharp
# as that allows; Hyprland's "auto" scale keeps its size. Then, only if the same resolution also
# runs faster (up to 120 Hz) inside the budget, that: smoother films and games where the machine
# has room (the phone at 1080p or 1440p), never at the cost of sharpness (the Pi mostly stays 60).
#
#   sos.display.budget = { usb3 = 2560 * 1440 * 60; usb2 = 1920 * 1080 * 60; other = ...; };
#   sos-display-modes             apply now, then follow plugging: under Hyprland through hyprctl
#                                 (its start runs it), under Phosh (phoc) through wlr-randr, the
#                                 Wayland output protocol (a user service starts it: fairphone/dock.nix)
#   sos-display-modes --pick N S  the mode for output N (S: its link: usb2, usb3, other), from
#                                 `hyprctl monitors all -j` on stdin (the tests use this)
# Left alone: the phone's own panel (DSI), XR glasses (sos-display-watch sets theirs), outputs
# with no mode inside the budget (Hyprland's preferred stays).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.display;
  sos-display-modes = pkgs.writeShellApplication {
    name = "sos-display-modes";
    runtimeInputs = with pkgs; [ jq socat coreutils gnugrep wlr-randr ];
    text = ''
      budget() { case $1 in usb2) echo ${toString cfg.budget.usb2};; usb3) echo ${toString cfg.budget.usb3};; *) echo ${toString cfg.budget.other};; esac; }
      # The mode for output $1 on link $2, from the monitors' JSON on stdin; nothing: leave it.
      # First the sharpest ~60 Hz mode within the budget; then the fastest mode (to 120 Hz) at
      # that same resolution still within it, if there is one.
      pick() {
        jq -r --arg n "$1" --argjson b "$(budget "$2")" '
          [ .[] | select(.name == $n) | .availableModes[]
            | . as $m | capture("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9.]+)Hz$")
            | { w: (.w | tonumber), h: (.h | tonumber), r: (.r | tonumber), mode: ($m | rtrimstr("Hz")) }
            | select(.w * .h * .r <= $b) ] as $fit
          | ([ $fit[] | select(.r >= 49 and .r <= 61) ] | sort_by(.w * .h, .r) | last) as $base
          | if $base == null then empty else
              ([ $fit[] | select(.w == $base.w and .h == $base.h and .r > 61 and .r <= 121) ]
               | sort_by(.r) | last) // $base | .mode end'
      }
      # DisplayLink outputs (evdi: DVI-I-*) by their adapter's USB speed; the rest: "other".
      link() {
        case $1 in
          DVI-I-*)
            s=$(for d in /sys/bus/usb/devices/*; do [ "$(cat "$d/idVendor" 2>/dev/null)" = 17e9 ] && cat "$d/speed"; done | sort -n | tail -1)
            if [ "''${s:-0}" -ge 5000 ]; then echo usb3; else echo usb2; fi ;;
          *) echo other ;;
        esac
      }
      if [ "''${1:-}" = --pick ]; then pick "$2" "$3"; exit; fi

      # Hyprland: hyprctl and its events. Any other wlroots compositor (Phosh's phoc): wlr-randr,
      # its monitors put in hyprctl's shape so pick() serves both.
      if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then backend=hyprland; else backend=wlr; fi
      monitors() {
        if [ $backend = hyprland ]; then hyprctl monitors all -j
        else wlr-randr --json | jq '[ .[] | { name, description: (.description // ""),
                                     availableModes: [ .modes[] | "\(.width)x\(.height)@\(.refresh)Hz" ] } ]'; fi
      }
      setmode() { # OUTPUT MODE
        if [ $backend = hyprland ]; then
          hyprctl eval "hl.monitor({ output = '$1', mode = '$2', position = 'auto', scale = 'auto' })" >/dev/null
        else wlr-randr --output "$1" --mode "$2Hz"; fi
      }
      apply() { # every output but the phone's panel and glasses
        local json n d mode
        json=$(monitors)
        jq -r '.[] | "\(.name)\t\(.description)"' <<<"$json" | while IFS=$'\t' read -r n d; do
          case $n in DSI-*) continue ;; esac
          if printf '%s' "$d" | grep -qiE 'viture|xreal|rokid|rayneo'; then continue; fi
          mode=$(pick "$n" "$(link "$n")" <<<"$json")
          [ -n "$mode" ] || continue
          setmode "$n" "$mode"
          echo "$n: $mode ($(link "$n"), $backend)"
        done
      }
      echo "sos-display-modes: $backend"
      apply
      if [ $backend = hyprland ]; then
        sock="''${XDG_RUNTIME_DIR:?}/hypr/''${HYPRLAND_INSTANCE_SIGNATURE:?}/.socket2.sock"
        socat -U - "UNIX-CONNECT:$sock" | while IFS= read -r line; do
          case "$line" in monitoraddedv2'>>'*) sleep 1; apply ;; esac
        done
      else # (no plug events in the protocol: the list of outputs, every 3 s)
        seen=$(monitors | jq -c '[.[].name]')
        while sleep 3; do
          now=$(monitors | jq -c '[.[].name]') || continue
          [ "$now" = "$seen" ] || { seen=$now; sleep 1; apply; }
        done
      fi
    '';
  };
in
{
  options.sos.display.budget = {
    usb3 = lib.mkOption { type = lib.types.int; default = 2560 * 1440 * 60; description = "Pixels per second for a DisplayLink screen on USB 3."; };
    usb2 = lib.mkOption { type = lib.types.int; default = 1920 * 1080 * 60; description = "Pixels per second for a DisplayLink screen on USB 2.0."; };
    other = lib.mkOption { type = lib.types.int; default = 2560 * 1440 * 60; description = "Pixels per second for any other screen (HDMI)."; };
  };
  config.environment.systemPackages = [ sos-display-modes ];
  # Phosh's sessions (the phone): a user service, as Phosh has no start file of its own. Not under
  # Hyprland (hyprland.lua starts it there).
  config.systemd.user.services.sos-display-modes = lib.mkIf config.services.desktopManager.phosh.enable {
    description = "Each screen's mode within this machine's budget (Phosh)";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    serviceConfig = {
      ExecCondition = "${pkgs.bash}/bin/sh -c 'case \"$XDG_CURRENT_DESKTOP\" in *[Pp]hosh*) exit 0;; esac; exit 1'";
      ExecStart = "${sos-display-modes}/bin/sos-display-modes";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
  config.system.build.sos-display-modes = sos-display-modes; # (checks.sos-display-modes)
}
