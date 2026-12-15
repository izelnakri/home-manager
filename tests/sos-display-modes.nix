# sos-display-modes' choice (modules/sos-display.nix) with each host's real script and budget, on
# monitor lists as `hyprctl monitors all -j` gives them. Seconds, no VM: the choice is the logic;
# applying it is one hyprctl call.
{ pkgs, pi, phone }:
let
  monitors = builtins.toFile "monitors.json" (builtins.toJSON [
    { name = "DVI-I-1"; description = "Dell U2723QE (4K, 27\")";
      availableModes = [ "3840x2160@60.00Hz" "3840x2160@30.00Hz" "2560x1440@59.95Hz" "1920x1080@120.00Hz" "1920x1080@60.00Hz" "1280x720@60.00Hz" ]; }
    { name = "HDMI-A-1"; description = "Samsung C24F390 (1080p)";
      availableModes = [ "1920x1080@71.91Hz" "1920x1080@60.00Hz" "1920x1080@59.94Hz" "1280x720@60.00Hz" ]; }
    { name = "DVI-I-2"; description = "a 4K TV (30 Hz at 4K only)";
      availableModes = [ "3840x2160@30.00Hz" "1280x720@60.00Hz" ]; }
    { name = "DVI-I-4"; description = "a 1080p gaming screen";
      availableModes = [ "1920x1080@144.00Hz" "1920x1080@119.98Hz" "1920x1080@60.00Hz" "1280x720@120.00Hz" ]; }
    { name = "DVI-I-3"; description = "a 5K screen, nothing below it";
      availableModes = [ "5120x2880@60.00Hz" ]; }
  ]);
in
pkgs.runCommand "sos-display-modes-check" { } ''
  check() { # SCRIPT OUTPUT LINK EXPECTED
    got=$($1/bin/sos-display-modes --pick "$2" "$3" < ${monitors})
    if [ "$got" = "$4" ]; then echo "ok   $(basename $1 | cut -c34-) $2 $3: ''${got:-(left alone)}"
    else echo "FAIL $2 $3: got '$got', want '$4'"; exit 1; fi
  }
  # The Pi: 1440p at 60 on a 4K screen over USB 3 (not 4K@60: its CPU and GPU), 1080p on USB 2.
  check ${pi} DVI-I-1 usb3 2560x1440@59.95
  check ${pi} DVI-I-1 usb2 1920x1080@60.00
  # The phone: the screen's own 4K at 60 over USB 3; USB 2.0 still 1080p.
  check ${phone} DVI-I-1 usb3 3840x2160@60.00
  check ${phone} DVI-I-1 usb2 1920x1080@60.00
  # Faster at the same resolution, when it fits: the Pi's 1080p screen at its 72 Hz (149 Mpx/s).
  check ${pi} HDMI-A-1 other 1920x1080@71.91
  # A 1080p gaming screen: the phone 120 Hz (not 144: 120 at most), the Pi 60 (1080p@120 is
  # past its budget); never 720p@120 over 1080p@60.
  check ${phone} DVI-I-4 usb3 1920x1080@119.98
  check ${pi} DVI-I-4 usb3 1920x1080@60.00
  check ${phone} DVI-I-4 usb2 1920x1080@60.00
  # 4K only at 30 Hz: the 60 Hz mode under budget wins (typing at 30 Hz lags).
  check ${pi} DVI-I-2 usb3 1280x720@60.00
  # Nothing fits: left to Hyprland's preferred.
  check ${pi} DVI-I-3 usb3 ""
  touch $out
''
