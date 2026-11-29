# Zero-config desktop: the Pi boots straight into a *locked* Hyprland session, with or without a
# monitor, so remote screens (AVNC/VNC, Moonlight) always have a desktop to show.
#
#   pi4.desktop.alwaysOn = true;   (on in the default image)
#
# Boot → tty1 logs in izelnakri automatically → Hyprland starts → hyprlock locks it at once.
# Unlock with your password: on the HDMI screen, or remotely in AVNC/Moonlight (they show the
# same lock screen). Security is the same as a login prompt (PAM, same password), only the
# session already exists. With no monitor connected, a virtual 1920x1080 output is created
# for the remote screens. Other consoles (Ctrl+Alt+F2..F6, serial, Bluetooth) keep their login.
#
# If the lock screen app ever dies, Hyprland stays locked and shows an error; recover over SSH:
#   pi4-relock
# If Hyprland itself exits (crash or SUPER+M), tty1 logs out and the cycle starts again, locked.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.desktop;
  hyprlockConf = pkgs.writeText "hyprlock.conf" ''
    general {
      hide_cursor = false
      immediate_render = true
    }
    background {
      color = rgb(1a1b26)
    }
    label {
      text = ${cfg.user}@izels-pi4
      color = rgb(c0caf5)
      font_size = 28
      position = 0, 120
      halign = center
      valign = center
    }
    input-field {
      size = 360, 56
      placeholder_text = password
      fade_on_empty = false
      position = 0, 0
      halign = center
      valign = center
    }
  '';
  # Run by Hyprland's start hook (hyprland.lua): virtual output if headless, then lock.
  session-start = pkgs.writeShellScriptBin "pi4-session-start" ''
    connected=0
    for s in /sys/class/drm/card*-*/status; do
      [ "$(cat "$s" 2>/dev/null)" = connected ] && connected=1
    done
    # (Its default mode is 1920x1080@60; Hyprland 0.57 in Lua mode has no `hyprctl keyword`.)
    if [ $connected = 0 ]; then
      hyprctl output create headless PI4-REMOTE >/dev/null
    fi
    exec ${pkgs.hyprlock}/bin/hyprlock --config ${hyprlockConf}
  '';
  relock = pkgs.writeShellScriptBin "pi4-relock" ''
    # Restart the lock screen after a crash (run over SSH as ${cfg.user}).
    export XDG_RUNTIME_DIR=/run/user/$(id -u)
    sig=$(ls "$XDG_RUNTIME_DIR"/hypr/ 2>/dev/null | head -1)
    [ -n "$sig" ] || { echo "no Hyprland session running" >&2; exit 1; }
    export HYPRLAND_INSTANCE_SIGNATURE=$sig WAYLAND_DISPLAY=wayland-1
    # misc.allow_session_lock_restore is on in /etc/hypr/hyprland.lua, so a new hyprlock may lock.
    exec ${pkgs.hyprlock}/bin/hyprlock --config ${hyprlockConf}
  '';
in
{
  options.pi4.desktop = {
    alwaysOn = lib.mkEnableOption "booting into a locked Hyprland session (tty1 autologin + hyprlock)";
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "User whose session starts at boot.";
    };
  };

  config = lib.mkIf cfg.alwaysOn {
    environment.systemPackages = [ session-start relock pkgs.hyprlock ];
    security.pam.services.hyprlock = { }; # hyprlock authenticates through PAM ("hyprlock")

    # The user's services (PipeWire, wayvnc, Sunshine, xr-driver) run from boot, not per login:
    # tty1 logs out whenever Hyprland exits (see the tty1 launcher), which must not stop them.
    users.users.${cfg.user}.linger = true;

    # Autologin on tty1 only (services.getty.autologinUser would cover every console).
    # A drop-in (getty@tty1.service.d), not a full unit: NixOS's getty@.service.d drop-in applies
    # to every instance and is read after a unit file, so it reset ExecStart to the plain login
    # prompt; an instance's own drop-in comes after the template's. Keeps Restart=always too.
    systemd.services."getty@tty1".overrideStrategy = "asDropin";
    systemd.services."getty@tty1".serviceConfig.ExecStart = lib.mkForce [
      ""
      "@${pkgs.util-linux}/sbin/agetty agetty --login-program ${pkgs.shadow}/bin/login --autologin ${cfg.user} --noclear --keep-baud %I 115200,38400,9600 $TERM"
    ];
  };
}
