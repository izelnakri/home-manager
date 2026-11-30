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
  cfg = config.pi4.xremap;
in
{
  options.pi4.xremap = {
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
  };

  config = lib.mkIf cfg.enable {
    hardware.uinput.enable = true; # /dev/uinput for the uinput group (+ the module)
    users.users.${cfg.user}.extraGroups = [ "input" "uinput" ];
    systemd.user.services.xremap = {
      description = "xremap: the omnibook's key remaps";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = cfg.user;
      path = [ pkgs.wireplumber ]; # the F-key launchers (wpctl)
      serviceConfig = {
        ExecStart = "${pkgs.xremap}/bin/xremap --watch=device ${cfg.config}";
        Restart = "always";
        RestartSec = 2;
      };
    };
  };
}
