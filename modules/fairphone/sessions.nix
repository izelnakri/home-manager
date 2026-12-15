# The phone's two desktops, one at a time on the screen (tty1):
#
#   Phosh     the default: touch first (lock screen, on-screen keyboard, calls, notifications)
#   Hyprland  for the phone on a dock: a monitor, a keyboard and a mouse (USB-C), as on the Pi
#
#   sos-session              which one runs, and which one the next boot starts
#   sos-session hyprland     switch now, and keep it for the next boots
#   sos-session phosh        back (from Hyprland: over SSH, or its terminal)
#
# The choice is a file (/var/lib/sos-session/hyprland: there, Hyprland), so it survives reboots
# and every generation agrees on it. Both units are the same kind of session (PAM login on tty1,
# as nixpkgs' phosh.service): logind gives either one the seat, the GPU and the input devices.
{ config, lib, pkgs, ... }:
let
  phosh = config.services.desktopManager.phosh;
  flag = "/var/lib/sos-session/hyprland";
  sos-session = pkgs.writeShellScriptBin "sos-session" ''
    set -eu
    now() { if systemctl is-active -q sos-hyprland.service; then echo hyprland; else echo phosh; fi; }
    next() { if [ -e ${flag} ]; then echo hyprland; else echo phosh; fi; }
    case ''${1:-} in
      "") echo "now: $(now), next boot: $(next)  (sos-session hyprland|phosh)" ;;
      hyprland)
        sudo sh -c 'mkdir -p ${dirOf flag} && touch ${flag} && systemctl stop phosh.service && systemctl start sos-hyprland.service' ;;
      phosh)
        sudo sh -c 'rm -f ${flag} && systemctl stop sos-hyprland.service && systemctl start phosh.service' ;;
      *) echo "usage: sos-session [hyprland|phosh]" >&2; exit 2 ;;
    esac
  '';
in
{
  config = lib.mkIf phosh.enable {
    # The on-screen keyboard, started when Phosh first asks for it (round 13b: after the unlock's
    # hand-over Phosh asked 1.5 s before Stevia was up, "sm.puri.OSK0 ... is not activatable", and
    # the lock screen had no keyboard: no password could be typed). D-Bus now starts its unit.
    services.dbus.packages = [
      (pkgs.writeTextDir "share/dbus-1/services/sm.puri.OSK0.service" ''
        [D-BUS Service]
        Name=sm.puri.OSK0
        Exec=${pkgs.coreutils}/bin/false
        SystemdService=mobi.phosh.OSK.service
      '')
    ];
    programs.hyprland.enable = true;
    environment.systemPackages = [ sos-session pkgs.kitty ]; # (Hyprland's default config opens kitty)

    # Phosh only when Hyprland isn't the choice (it already conflicts with getty@tty1). Their
    # conditions alone pick one; no Conflicts= between them (round 13: queuing sos-hyprland at boot
    # stopped Phosh through it, though Hyprland then skipped itself: a phone with no shell, at
    # random, caught by fp6-host). sos-session stops one and starts the other itself.
    systemd.services.phosh.unitConfig.ConditionPathExists = "!${flag}";
    # Unlocked on the phone's own screen a moment ago (modules/fairphone/unlock.nix writes it): this
    # first Phosh starts unlocked (GDMSESSION=phosh: "a display manager logged you in"), and the
    # file goes, so any later start (a crash, sos-session) is locked. Remotely unlocked: locked.
    systemd.services.phosh.serviceConfig.EnvironmentFile = "-/run/sos-unlock/phosh-unlocked.env";
    systemd.services.phosh.serviceConfig.ExecStartPost = [ "+${pkgs.coreutils}/bin/rm -f /run/sos-unlock/phosh-unlocked.env" ];
    systemd.services.sos-hyprland = {
      description = "Hyprland on the phone's screen (sos-session)";
      wantedBy = [ "graphical.target" ];
      after = [ "getty@tty1.service" "systemd-user-sessions.service" ];
      conflicts = [ "getty@tty1.service" ]; # (was also phosh.service: see above)
      unitConfig.ConditionPathExists = flag;
      serviceConfig = {
        ExecStart = "${config.programs.hyprland.package}/bin/Hyprland";
        User = phosh.user;
        Group = phosh.group;
        PAMName = "login";
        WorkingDirectory = "~";
        Restart = "on-failure";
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
      environment = {
        XDG_CURRENT_DESKTOP = "Hyprland";
        XDG_SESSION_DESKTOP = "Hyprland";
        XDG_SESSION_TYPE = "wayland";
      };
    };
  };
}
