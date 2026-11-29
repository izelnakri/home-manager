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
    label {
      text = SUPER+Enter or Ctrl+Alt+T: terminal    SUPER+R: Wi-Fi
      color = rgb(5e6e5e)
      font_size = 14
      position = 0, 40
      halign = center
      valign = bottom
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
    real_connected() {
      for s in /sys/class/drm/card*-*/status; do [ "$(cat "$s" 2>/dev/null)" = connected ] && return 0; done
      return 1
    }
    # Monitors, in the background (the lock below comes first, always): a DisplayLink screen
    # reports "connected" only seconds after boot, once its manager attaches. Wait for it before
    # falling back to a virtual 1920x1080 screen for VNC, and drop that virtual screen as soon
    # as a real monitor appears (windows then move to the real one, nothing opens out of sight).
    # (Hyprland 0.57 in Lua mode has no `hyprctl keyword`; the headless default is 1920x1080@60.)
    (
      for _ in $(seq 1 30); do real_connected && exit 0; sleep 0.5; done
      hyprctl output create headless PI4-REMOTE >/dev/null
      while ! real_connected; do sleep 2; done
      hyprctl output remove PI4-REMOTE >/dev/null
    ) &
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
