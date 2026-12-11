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
{ name, displayLinkWait ? 30, fontSize ? 16, acceptUnknown ? false, phonePad ? false }:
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
    ${if phonePad then ''
    # The screen's first mode ("1116x2484"): a phone's shape, a margin at the top and bottom.
    mode=""
    for m in /sys/class/drm/"''${card##*/}"-*/modes; do [ -s "$m" ] && { mode=$(head -1 "$m"); break; }; done
    w=''${mode%%x*} h=''${mode##*x}
    if [[ $w =~ ^[0-9]+$ && $h =~ ^[0-9]+$ ]] && [ $((h * 10)) -ge $((w * 18)) ]; then pad=(-o "pad=0x$((h / 36))"); fi
    echo "screen $mode: ''${pad[*]:-no margin}"
    '' else ""}
    exec cage -s -m last -- foot --config=${footIni} "''${pad[@]}" -- "$@"
  '';
}
