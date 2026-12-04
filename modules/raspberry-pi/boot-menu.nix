# The boot menu on every screen, DisplayLink too: which generation, Hyprland or GNOME.
#
#   pi4.bootMenu.enable = true;   (on in the default image)
#
# U-Boot's own menu (HDMI + serial only: DisplayLink is a USB screen that works once Linux's
# driver runs) stays. This one comes up right after, before the desktop, on the DisplayLink screen
# when one is connected, else on HDMI:
#
#   > 7  Hyprland   2026-12-04 10:12   running
#     7  GNOME      2026-12-04 10:12
#     6  Hyprland   2026-12-02 18:40
#     ...
#
# Up/Down + Enter, or after 5 s (any key stops the count) the running one starts as usual.
# Picking another reboots into it:
#   - an older generation stays the default until the next nixos-rebuild (a bad one is left
#     behind for good: what `nixos-rebuild --rollback` does);
#   - GNOME (with Breezy, the XR desktop) is for that boot only; the next one is Hyprland again.
# No screen: no menu, no delay. Same from SSH (hotspot, Bluetooth, anywhere): `pi4-boot`.
#
# Writes the DEFAULT line of /boot/extlinux/extlinux.conf (which its own header suggests for
# this), the one U-Boot boots. The menu itself runs unprivileged (its own user, a kiosk: cage +
# foot); only `pi4-boot` (root) touches /boot.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.bootMenu;

  pi4-boot = pkgs.writeShellApplication {
    name = "pi4-boot";
    runtimeInputs = with pkgs; [ coreutils gawk gnused gnugrep systemd ];
    text = ''
      # pi4-boot                       the boot entries and what boots next
      # pi4-boot use N [gnome]         generation N from now on (and reboot)
      # pi4-boot gnome | hyprland      the running generation as GNOME / Hyprland (reboot)
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      conf=${cfg.extlinuxConf}
      if [ ! -e "$conf" ]; then echo "no $conf (not booted by U-Boot's extlinux menu)" >&2; exit 0; fi

      # One line per entry, newest first: label, generation, desktop, date, marks (running/next).
      entries() {
        awk -v booted="$(readlink -f /run/booted-system)" '
          /^DEFAULT / { def = $2 }
          /^LABEL / { label = $2 }
          /^  MENU LABEL / && match($0, /\(([0-9-]+ [0-9:]+)/) { date[label] = substr($0, RSTART + 1, 16) }
          /^  APPEND / {
            for (i = 2; i <= NF; i++) if ($i ~ /^init=/) { p = substr($i, 6); sub(/\/init$/, "", p); path[label] = p }
            if (label != "nixos-default") order[n++] = label
          }
          END {
            if (def == "nixos-default") for (i = 0; i < n; i++) if (path[order[i]] == path[def]) { def = order[i]; break }
            for (i = 0; i < n; i++) if (path[order[i]] == booted) { run = order[i]; break }
            for (i = 0; i < n; i++) {
              l = order[i]; split(l, part, "-")  # nixos-7-default, nixos-7-gnome
              desktop = part[3] == "default" ? "Hyprland" : part[3] == "gnome" ? "GNOME" : part[3]
              marks = (l == run ? "running" : "") (l == def ? (l == run ? ",next" : "next") : "")
              printf "%s\t%s\t%s\t%s\t%s\n", l, part[2], desktop, date[l], marks
            }
          }' "$conf"
      }

      set_default() {
        grep -qx "LABEL $1" "$conf" || { echo "no boot entry $1" >&2; exit 1; }
        sed "s/^DEFAULT .*/DEFAULT $1/" "$conf" > "$conf.tmp" && mv "$conf.tmp" "$conf" && sync
      }

      # The label whose kernel + system are the same as $1's, as nixos-default if it's that one.
      plain() {
        awk -v want="$1" '
          /^LABEL / { label = $2 }
          /^  APPEND / { path[label] = $0 }
          END { print (path[want] == path["nixos-default"] ? "nixos-default" : want) }' "$conf"
      }

      reboot_into() {
        set_default "$1"
        echo "Rebooting into $1."
        systemctl reboot
      }

      case "''${1:-list}" in
        list)
          printf '%-4s %-9s %-17s %s\n' "" "" "built" ""
          entries | while IFS=$'\t' read -r _ gen desktop date marks; do
            printf '%-4s %-9s %-17s %s\n' "$gen" "$desktop" "$date" "''${marks//,/, }"
          done
          echo "pi4-boot use N [gnome]: generation N from now on; pi4-boot gnome: GNOME this once."
          ;;
        use)
          gen=''${2:?usage: pi4-boot use N [gnome]}
          reboot_into "$(plain "nixos-$gen-''${3:-default}")" ;;
        gnome | hyprland)
          run=$(entries | awk -F'\t' '$5 ~ /running/ { split($1, p, "-"); print p[2] }')
          [ "$1" = gnome ] && kind=gnome || kind=default
          reboot_into "$(plain "nixos-$run-$kind")" ;;
        # The boot menu's own steps (run by its service).
        entries) entries ;;
        apply)
          # $2: the entry the menu returned (none: start the running one).
          [ -s "$2" ] || exit 0
          reboot_into "$(plain "$(cat "$2")")" ;;
        once)
          # GNOME is for one boot: point DEFAULT back at the same generation's Hyprland.
          def=$(sed -n 's/^DEFAULT //p' "$conf")
          case "$def" in
            nixos-default | nixos-*-default) ;;
            nixos-*-*) set_default "$(plain "''${def%-*}-default")"; echo "next boot: ''${def%-*}-default (GNOME was for this boot)" ;;
          esac ;;
        *) echo "usage: pi4-boot [list] | use N [gnome] | gnome | hyprland" >&2; exit 2 ;;
      esac
    '';
  };

  # The menu: what the user sees and types into (unprivileged; prints its choice to a file).
  menu-ui = pkgs.writeShellApplication {
    name = "pi4-boot-menu-ui";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      dir=$1 timeout=${toString cfg.timeout}
      mapfile -t lines < "$dir/entries"
      sel=0
      for i in "''${!lines[@]}"; do [[ ''${lines[$i]} == *running* ]] && sel=$i && running=$i; done
      running=''${running:-0}
      draw() {
        printf '\e[H\e[2J\e[?25l\n  \e[1mizels-pi4: what to boot\e[0m\n\n'
        for i in "''${!lines[@]}"; do
          IFS=$'\t' read -r _ gen desktop date marks <<< "''${lines[$i]}"
          note=""; [[ $marks == *running* ]] && note="running"
          [ "$desktop" = GNOME ] && desktop="GNOME (XR: Breezy)"
          line=$(printf '%3s  %-19s %-17s %s' "$gen" "$desktop" "$date" "$note")
          if [ "$i" = "$sel" ]; then printf '  \e[7m> %s \e[0m\n' "$line"; else printf '    %s\n' "$line"; fi
        done
        printf '\n  Up/Down, Enter. An older generation stays until the next rebuild; GNOME is for one boot.\n'
        if [ "$timeout" -gt 0 ]; then printf "  Starting the running one in %s s (any key waits)." "$timeout"; fi
      }
      while true; do
        draw
        if [ "$timeout" -gt 0 ]; then
          if ! IFS= read -rsn1 -t 1 key; then timeout=$((timeout - 1)); [ "$timeout" -gt 0 ] && continue; exit 0; fi
          timeout=0
        else
          IFS= read -rsn1 -t 60 key || exit 0 # walked away: start the running one after all
        fi
        case "$key" in
          $'\e') read -rsn2 -t 0.05 rest || true
                 case "$rest" in
                   '[A') [ "$sel" -gt 0 ] && sel=$((sel - 1)) ;;
                   '[B') [ "$sel" -lt $((''${#lines[@]} - 1)) ] && sel=$((sel + 1)) ;;
                 esac ;;
          k) [ "$sel" -gt 0 ] && sel=$((sel - 1)) ;;
          j) [ "$sel" -lt $((''${#lines[@]} - 1)) ] && sel=$((sel + 1)) ;;
          "")
            [ "$sel" = "$running" ] && exit 0
            printf '%s\n' "''${lines[$sel]%%$'\t'*}" > "$dir/choice"
            printf '\e[H\e[2J\n  Rebooting into it...\n'; exit 0 ;;
        esac
      done
    '';
  };

  footIni = pkgs.writeText "pi4-boot-menu-foot.ini" ''
    font=monospace:size=${toString cfg.fontSize}
    [colors-dark]
    background=1a1b26
    foreground=c0caf5
    # A kiosk: nothing but the menu (no new terminals, no opening links).
    [key-bindings]
    spawn-terminal=none
    show-urls-launch=none
    show-urls-copy=none
    unicode-input=none
  '';

  # Waits for the screens (DisplayLink attaches a few seconds into the boot), then the menu on
  # the DisplayLink screen if there is one, else HDMI. No screen: nothing.
  session = pkgs.writeShellApplication {
    name = "pi4-boot-menu-session";
    runtimeInputs = with pkgs; [ coreutils systemd cage foot ];
    text = ''
      dir=$1
      [ -s "$dir/entries" ] || { echo "no boot entries: no boot menu"; exit 0; }
      screen() { # the first card with a connected screen, DisplayLink (evdi) first
        for want in evdi other; do
          for c in /sys/class/drm/card[0-9]; do
            drv=$(basename "$(readlink -f "$c/device/driver")")
            if [ "$want" = evdi ] && [ "$drv" != evdi ]; then continue; fi
            if [ "$want" = other ] && [ "$drv" = evdi ]; then continue; fi
            grep -qx connected "$c"/card*-*/status 2>/dev/null && { echo "/dev/dri/''${c##*/}"; return 0; }
          done
        done
        return 1
      }
      displaylink() { grep -qx 17e9 /sys/bus/usb/devices/*/idVendor 2>/dev/null; }
      # A DisplayLink adapter is plugged in: give its screen up to ${toString cfg.displayLinkWait} s to come up.
      for _ in $(seq 1 ${toString cfg.displayLinkWait}); do
        displaylink || break
        card=$(screen) && [[ $(basename "$(readlink -f "/sys/class/drm/''${card##*/}/device/driver")") == evdi ]] && break
        sleep 1
      done
      card=$(screen) || { echo "no screen connected: no boot menu"; exit 0; }
      echo "boot menu on $card"
      # Input devices come from logind once this session is the active one on tty1: wait for that.
      for _ in $(seq 1 20); do
        [ "$(loginctl show-session "''${XDG_SESSION_ID:-}" -p Active --value 2>/dev/null)" = yes ] && break
        sleep 0.5
      done
      # Software rendering: a text menu, and evdi has no GPU of its own. No keyboard yet is fine:
      # a Bluetooth one connects seconds later and is picked up then.
      export WLR_DRM_DEVICES=$card WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
      exec cage -s -m last -- foot --config=${footIni} -- ${menu-ui}/bin/pi4-boot-menu-ui "$dir"
    '';
  };
in
{
  options.pi4.bootMenu = {
    enable = lib.mkEnableOption "a boot menu on every screen (DisplayLink too): generation, Hyprland or GNOME";
    timeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
      description = "Seconds before the running entry starts (any key stops the count; then a minute without a key).";
    };
    displayLinkWait = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds to wait at boot for a plugged-in DisplayLink adapter's screen.";
    };
    fontSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16;
      description = "The menu's font size.";
    };
    extlinuxConf = lib.mkOption {
      type = lib.types.str;
      default = "/boot/extlinux/extlinux.conf";
      description = "U-Boot's boot menu file (tests point it elsewhere).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pi4-boot ];

    users.users.pi4-boot-menu = { isSystemUser = true; group = "pi4-boot-menu"; extraGroups = [ "video" "input" ]; };
    users.groups.pi4-boot-menu = { };

    # GNOME's one boot is over: the next one is Hyprland again (also without a screen).
    systemd.services.pi4-boot-once = {
      description = "Next boot: back to Hyprland after a GNOME boot";
      wantedBy = [ "multi-user.target" ];
      unitConfig.RequiresMountsFor = [ (dirOf cfg.extlinuxConf) ];
      serviceConfig = { Type = "oneshot"; ExecStart = "${pi4-boot}/bin/pi4-boot once"; };
    };

    # A kiosk session on tty1, like nixpkgs' services.cage, but once at boot and before the desktop.
    systemd.services.pi4-boot-menu = {
      description = "Boot menu on the screens (generation, Hyprland or GNOME)";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-user-sessions.service" "systemd-logind.service" "dlm.service" "pi4-boot-once.service" ];
      wants = [ "systemd-logind.service" ];
      # The desktop (tty1's autologin: Hyprland; GNOME's login screen) waits for the menu.
      before = [ "getty@tty1.service" "display-manager.service" ];
      restartIfChanged = false;
      unitConfig.ConditionPathExists = "/dev/tty1";
      environment.XDG_SESSION_CLASS = "greeter";
      environment.XDG_SESSION_TYPE = "wayland";
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "10min";
        User = "pi4-boot-menu";
        RuntimeDirectory = "pi4-boot-menu";
        ExecStartPre = "+${pkgs.bash}/bin/sh -c '${pi4-boot}/bin/pi4-boot entries > /run/pi4-boot-menu/entries; chmod 644 /run/pi4-boot-menu/entries'";
        ExecStart = "${session}/bin/pi4-boot-menu-session /run/pi4-boot-menu";
        ExecStopPost = "+${pi4-boot}/bin/pi4-boot apply /run/pi4-boot-menu/choice";
        PAMName = "pi4-boot-menu";
        TTYPath = "/dev/tty1";
        TTYReset = "yes";
        TTYVHangup = "yes";
        TTYVTDisallocate = "yes";
        StandardInput = "tty-fail";
        StandardOutput = "journal";
        StandardError = "journal";
        UtmpIdentifier = "tty1";
        UtmpMode = "user";
      };
    };
    security.pam.services.pi4-boot-menu = {
      # Started by systemd as a fixed user: a session (seat access via logind), no password.
      startSession = true;
      setLoginUid = true;
      unixAuth = false;
    };
  };
}
