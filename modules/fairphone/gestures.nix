# Three screens, two-finger swipes (round 13), on top of Phosh:
#
#     [ 1 dashboard ]  ←2 fingers←  [ 2 Phosh ]  →2 fingers→  [ 3 Waydroid ]
#
#   two fingers right → left   from Phosh/an app: the dashboard (sos-dashboard --wayland);
#                              from Waydroid: back to Phosh
#   two fingers left → right   from Phosh/an app: Waydroid (started if it isn't running);
#                              from the dashboard: back to Phosh
#
# lisgd reads the touchscreen alongside Phosh (it doesn't take it: apps still see the touches;
# one-finger swipes stay Phosh's). The windows are found and switched over wlr-foreign-toplevel
# (wlrctl), the protocol Phosh's own app switcher uses. The dashboard samples only while shown.
{ config, lib, pkgs, ... }:
let
  dashboard = "${pkgs.callPackage ../../pkgs/sos-rust { withWayland = true; }}/bin/sos-dashboard";
  sos-swipe = pkgs.writeShellApplication {
    name = "sos-swipe";
    runtimeInputs = with pkgs; [ wlrctl coreutils util-linux waydroid ];
    text = ''
      # sos-swipe left|right   (lisgd's two-finger swipes; by hand too)
      active() { for a in "$@"; do wlrctl toplevel find "app_id:$a" state:active && return 0; done; return 1; }
      waydroid_ids=(Waydroid waydroid)
      case "''${1:-}" in
        left)
          if active "''${waydroid_ids[@]}"; then wlrctl toplevel minimize state:active
          elif ! wlrctl toplevel focus app_id:sos-dashboard; then setsid -f ${dashboard} --wayland >/dev/null 2>&1; fi;;
        right)
          if active sos-dashboard; then wlrctl toplevel minimize app_id:sos-dashboard
          elif ! wlrctl toplevel focus app_id:Waydroid && ! wlrctl toplevel focus app_id:waydroid; then
            setsid -f waydroid show-full-ui >/dev/null 2>&1
          fi;;
        *) echo "usage: sos-swipe left|right" >&2; exit 2;;
      esac
    '';
  };
in
{
  environment.systemPackages = [ sos-swipe pkgs.wlrctl ];
  # The touchscreen at a fixed name (its event number changes with probe order).
  services.udev.extraRules = ''
    SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="ESWIN Touchscreen", SYMLINK+="input/touchscreen", TAG+="systemd"
  '';
  users.users.izelnakri.extraGroups = [ "input" ]; # (lisgd reads the touchscreen)
  systemd.user.services.sos-gestures = {
    description = "Two-finger swipes: dashboard ← Phosh → Waydroid (lisgd)";
    wantedBy = [ "default.target" ];
    unitConfig.ConditionPathExists = "/dev/input/touchscreen";
    environment = { WAYLAND_DISPLAY = "wayland-0"; };
    serviceConfig = {
      # -t 300: a deliberate swipe (a third of the screen's short side is ~360), not a pan.
      ExecStart = lib.concatStringsSep " " [
        "${pkgs.lisgd}/bin/lisgd -d /dev/input/touchscreen -t 300 -m 900"
        "-g '2,RL,*,*,R,${sos-swipe}/bin/sos-swipe left'"
        "-g '2,LR,*,*,R,${sos-swipe}/bin/sos-swipe right'"
      ];
      Restart = "always";
      RestartSec = 3;
    };
  };
}
