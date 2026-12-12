# xremap on the Pi, as on the omnibook: CapsLock = Esc tapped / Ctrl held, PageUp/PageDown =
# Left/Right, F1-F4 = mute / volume -/+ / mic mute. Config: static/.config/xremap/izels-pi4/config.yml.
#
# A user service (the omnibook's runs from Home Manager too): F-key launchers reach the user's
# PipeWire. It reads keyboards (input group) and types through a virtual one (uinput), on every
# screen incl. the lock screen and text consoles, and picks up keyboards that connect later
# (Bluetooth) with --watch=device. Plain build: no compositor integration needed (no per-app
# remaps), so the same binary works under Hyprland, on the TTY and over VNC.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.xremap;
in
{
  options.sos.xremap = {
    enable = lib.mkEnableOption "xremap key remapping (the omnibook's)" // { default = true; };
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose session runs xremap.";
    };
    config = lib.mkOption {
      type = lib.types.path;
      default = ../../static/.config/xremap/izels-pi4/config.yml;
      description = "xremap config.yml.";
    };
    ignore = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # xremap takes every device that reports keys, and a touchscreen does (BTN_TOUCH): it then
      # re-sends it through its own keyboard/mouse, which can't carry multi-touch, and the touch
      # UI gets nothing (round 13b: Phosh's lock screen and keyboard dead on the Fairphone).
      default = [ "Touchscreen" "touchscreen" "ADS7846" ];
      description = "Input device names (or parts of them) xremap never takes.";
    };
    onlyWithKeyboard = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Run xremap only while a real keyboard (Bluetooth, USB) is connected. For a touch device:
        xremap's own virtual keyboard counts as an attached keyboard to phoc, and Phosh's
        on-screen keyboard (Stevia) then never shows (round 13b, the Fairphone's lock screen).
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [ {
    hardware.uinput.enable = true; # /dev/uinput for the uinput group (+ the module)
    users.users.${cfg.user}.extraGroups = [ "input" "uinput" ];
    systemd.user.services.xremap = {
      description = "xremap: the omnibook's key remaps";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      path = [ pkgs.wireplumber ]; # the F-key launchers (wpctl)
      serviceConfig = {
        # ExecStart = "${pkgs.xremap}/bin/xremap --watch=device ${cfg.config}";
        ExecStart = "${pkgs.xremap}/bin/xremap --watch=device ${lib.concatMapStringsSep " " (d: "--ignore ${lib.escapeShellArg d}") cfg.ignore} ${cfg.config}";
        Restart = "always";
        RestartSec = 2;
      };
    };
  }
  {
    systemd.user.services.xremap.wantedBy = lib.mkIf cfg.onlyWithKeyboard (lib.mkForce [ ]);
    # Starts xremap when a real keyboard is there and stops it when the last one goes (udev's
    # events, no polling). "Real": udev's ID_INPUT_KEYBOARD, not xremap's own device.
    systemd.user.services.sos-xremap-guard = lib.mkIf cfg.onlyWithKeyboard {
      description = "xremap only while a keyboard is connected";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      path = with pkgs; [ systemd gnugrep coreutils ];
      script = ''
        decide() {
          for d in /dev/input/event*; do
            p=$(udevadm info -q property "$d" 2>/dev/null) || continue
            echo "$p" | grep -q '^ID_INPUT_KEYBOARD=1' || continue
            echo "$p" | grep -qi '^NAME=.*xremap' && continue
            systemctl --user start xremap.service; return
          done
          systemctl --user stop xremap.service
        }
        decide
        udevadm monitor --udev --subsystem-match=input | while read -r _; do decide; done
      '';
      serviceConfig = { Restart = "always"; RestartSec = 3; };
    };
  } ]);
}
