# One full-screen terminal program on the screen in use, before any desktop: the DisplayLink
# screen when one is connected (it comes up a few seconds into the boot), else HDMI. No screen:
# exits at once. The boot menu (boot-menu.nix) and the disk unlock prompt (encryption.nix) run in it.
#
#   kiosk = import ./kiosk.nix { inherit pkgs; };
#   session = kiosk { name = "my-kiosk"; };   →   my-kiosk PROGRAM [ARGS...]
#
# Run it as a tty1 session (PAMName + TTYPath, like nixpkgs' services.cage) so logind hands it the
# screens and input devices. Software rendering (a text screen; evdi has no GPU of its own).
{ pkgs }:
# acceptUnknown: a screen whose connector says "unknown" counts too, when none says "connected"
# (a phone's built-in panel may; the Pi's composite output would, so it's off by default).
# phonePad: on a phone-shaped screen (portrait, at least 1.8 times as tall as wide), a margin at
# the top and bottom only, 1/36 of its height (the Fairphone's 2484 px: 69), so its rounded
# corners and camera don't cut the text; any other screen (a monitor, the Pi's): none. Measured
# from the screen at start. (Was pad = "28x150", fixed, centred: margins at the sides too.)
# fitColumns: the font size from the screen's width, so the keypad's grid (20h - 1 columns, h
# whole: 39, 59, 79, ...; sos-keypad.bash) fills it edge to edge: a phone-shaped screen exactly
# fitColumns wide (any phone looks the same: the Fairphone's 1116 px get 35, a 640-px iPhone SE
# 20, a 750-px one 24); any other (a tablet, a monitor on the dock) the grid width nearest to what
# fontSize gives it (a 2560-px one at 30: 106 columns, so 99). Measured with foot and DejaVu Sans
# Mono: a cell is round(0.8 x size) px wide (30: 24, 35: 28, 22: 18). Null: fontSize as it is.
{ name, displayLinkWait ? 30, fontSize ? 16, acceptUnknown ? false, phonePad ? false, fitColumns ? null }:
let
  footIni = pkgs.writeText "${name}-foot.ini" ''
    font=monospace:size=${toString fontSize}
    [colors-dark]
    # The views' own ground (Parrots of Paradise base00, as sos-menu and sos-keypad paint it), so a
    # margin or the cells' leftover pixels don't show as another colour (round 13b: the Fairphone's
    # padding was this blue-grey around the menu). Was: background=1a1b26
    background=000e14
    foreground=c0caf5
    # A kiosk: nothing but the program (no new terminals, no opening links).
    [key-bindings]
    spawn-terminal=none
    show-urls-launch=none
    show-urls-copy=none
    unicode-input=none
  '';
in
pkgs.writeShellApplication {
  inherit name;
  runtimeInputs = with pkgs; [ coreutils systemd cage foot ];
  text = ''
    screen() { # the first card with a connected screen, DisplayLink (evdi) first
      for want in evdi other; do
        for c in /sys/class/drm/card[0-9]; do
          drv=$(basename "$(readlink -f "$c/device/driver")")
          if [ "$want" = evdi ] && [ "$drv" != evdi ]; then continue; fi
          if [ "$want" = other ] && [ "$drv" = evdi ]; then continue; fi
          grep -qx connected "$c"/card*-*/status 2>/dev/null && { echo "/dev/dri/''${c##*/}"; return 0; }
        done
      done
      ${if acceptUnknown then ''
      for c in /sys/class/drm/card[0-9]; do
        grep -qx unknown "$c"/card*-*/status 2>/dev/null && { echo "/dev/dri/''${c##*/}"; return 0; }
      done
      '' else ""}return 1
    }
    displaylink() { grep -qx 17e9 /sys/bus/usb/devices/*/idVendor 2>/dev/null; }
    # A DisplayLink adapter is plugged in: give its screen up to ${toString displayLinkWait} s to come up.
    for _ in $(seq 1 ${toString displayLinkWait}); do
      displaylink || break
      card=$(screen) && [[ $(basename "$(readlink -f "/sys/class/drm/''${card##*/}/device/driver")") == evdi ]] && break
      sleep 1
    done
    card=$(screen) || { echo "no screen connected"; exit 0; }
    echo "on $card: $*"
    # Input devices come from logind once this session is the active one on tty1: wait for that.
    for _ in $(seq 1 20); do
      [ "$(loginctl show-session "''${XDG_SESSION_ID:-}" -p Active --value 2>/dev/null)" = yes ] && break
      sleep 0.5
    done
    # No keyboard yet is fine: a Bluetooth one connects seconds later and is picked up then.
    export WLR_DRM_DEVICES=$card WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
    # CapsLock is Ctrl here, as on the desktop (xremap there): Ctrl+U / Ctrl+D (half a page),
    # Ctrl+J / Ctrl+K from the home row in the menus (round 13). (cage takes its keymap from these.)
    export XKB_DEFAULT_OPTIONS=ctrl:nocaps
    pad=()
    ${if phonePad || fitColumns != null then ''
    # The screen's first mode ("1116x2484"): its shape (a phone's: a margin at the top and bottom)
    # and the font size that fits it (fitColumns).
    mode=""
    for m in /sys/class/drm/"''${card##*/}"-*/modes; do [ -s "$m" ] && { mode=$(head -1 "$m"); break; }; done
    w=''${mode%%x*} h=''${mode##*x}
    if [[ $w =~ ^[0-9]+$ && $h =~ ^[0-9]+$ ]]; then
      phone=0; [ $((h * 10)) -lt $((w * 18)) ] || phone=1
      padx=0 pady=0
      ${if phonePad then ''[ "$phone" = 0 ] || pady=$((h / 36))'' else ""}
      ${if fitColumns == null then "" else ''
      want=${toString fitColumns}
      if [ "$phone" = 0 ]; then # the grid width nearest to what fontSize gives
        cells=$(( w / ((${toString fontSize} * 4 + 2) / 5) ))
        want=$(( (cells + 10) / 20 * 20 - 1 )); [ "$want" -ge ${toString fitColumns} ] || want=${toString fitColumns}
      fi
      cell=$((w / want)) # (the widest cell that still fits them; its size: cell / 0.8, rounded)
      # Whole cells over (2560 px in cells of 25: 102 columns for 99) the keypad gives to each row's
      # edge keys; an even number of them, the same either side, so one more goes to the margin if
      # odd (640 / 16: 40, so 39). The margin: only that and the part of a cell left over, split
      # either side: the keys end the same few pixels from both edges (8, 12, 17 px).
      if [ "$cell" -ge 8 ]; then
        n=$((w / cell)); [ $(( (n - want) % 2 )) = 0 ] || n=$((n - 1))
        pad+=(-o "font=monospace:size=$(( (cell * 5 + 2) / 4 ))"); padx=$(( (w - n * cell) / 2 ))
      fi
      ''}
      [ "$padx$pady" = 00 ] || pad+=(-o "pad=''${padx}x$pady")
    fi
    # (Was, phonePad only: … [ $((h * 10)) -ge $((w * 18)) ]; then pad=(-o "pad=0x$((h / 36))"); fi)
    echo "screen $mode: ''${pad[*]:-as it is}"
    '' else ""}
    exec cage -s -m last -- foot --config=${footIni} "''${pad[@]}" -- "$@"
  '';
}
