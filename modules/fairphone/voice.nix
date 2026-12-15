# Calls on the Fairphone 6: whose VoLTE carries them.
#
#   "imsd"   imsd (pkgs/imsd: Catcrafts, GPL-3.0), VoLTE in userspace: it registers with the
#            operator's IMS over the modem's ims PDN (SIP, IMS-AKA from the SIM, kernel IPsec), and a
#            call's audio is RTP it plays and records through PipeWire (AMR-WB/AMR/G.711). The only
#            call audio this phone has on Linux: the modem's own VoLTE has no route to the speaker and
#            microphones (no Voice Call UCM verb, no audio DSP path in mainline). GNOME Calls reaches
#            it through imsd-ofonod (oFono's D-Bus API). Verified by its author on the FP6 with KPN,
#            Telekom DE, Phonero, Telia NO, O2 UK; emergency calls through it are not verified.
#   "modem"  the modem's own VoLTE through ModemManager (GNOME Calls' mm plugin): calls connect and
#            ring both ways, but carry no audio. The way back if imsd misbehaves.
#
# Both: ModemManager keeps mobile data and SMS (SMS stays on the modem: SMS_OVER_IMS off, upstream's
# default). The kernel's IPsec (XFRM_USER, INET_ESP, INET6_ESP: modules) is on either way.
#
# Check on the phone: `systemctl status imsd imsd-ofonod`, `journalctl -u imsd -b` ("REGISTERED"),
# `busctl introspect net.catcrafts.IMS1 /net/catcrafts/IMS1`; MANUAL-TESTS.md: calls both ways.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
  imsd = pkgs.callPackage ../../pkgs/imsd/imsd.nix { };
  scripts = import ./voice-scripts.nix { inherit pkgs; };
in
{
  options.sos.fp6.voice = lib.mkOption {
    type = lib.types.enum [ "imsd" "modem" ];
    default = "imsd";
    description = ''
      Whose VoLTE carries calls: "imsd" (userspace, with audio through PipeWire) or "modem" (the
      modem's own, through ModemManager: no audio on this phone yet).
    '';
  };

  config = lib.mkIf (cfg.enable && cfg.modem && cfg.voice == "imsd") {
    environment.systemPackages = [ imsd ];
    services.dbus.packages = [ imsd ];        # net.catcrafts.IMS1 and org.ofono: root owns them
    # (its polkit actions, net.catcrafts.IMS1.Voice/Messaging, come with systemPackages: the active
    # local session may call and text, as upstream ships them.)
    systemd.packages = [ imsd ];              # imsd.service, imsd-ofonod.service: upstream's units
    systemd.services.imsd = {
      wantedBy = [ "multi-user.target" ];
      after = [ "sos-fp6-carrier.service" "ModemManager.service" ];
      # Restarted with ModemManager (a fresh PDN and registration): after ModemManager restarted
      # (a system switch, 2026-12-14) the modem registered anew, imsd's registration went stale on
      # the network, and two calls rang only on the modem's own line. Was: after the carrier only.
      partOf = [ "ModemManager.service" ];
      # imsd-media ran a call's pw-record/pw-play as the seat's user with `sudo -u`: NixOS's sudo is
      # the setuid wrapper, off a service's PATH (the first calls: no audio either way, the far end
      # hearing the silence fallback as beeps, 2026-12-13). It drops to the user itself now
      # (../../pkgs/imsd: imsd-media-helpers-without-sudo.patch). Was:
      #   path = [ "/run/wrappers" ];
      environment = (import ./call-audio-settings.nix).imsdEnv;  # (why: there)
      # (EnvironmentFile=-/etc/imsd.env: none needed; the ims profile is looked up by APN, the
      # P-CSCF read from the PDN's PCO.)
    };
    systemd.services.imsd-ofonod.wantedBy = [ "multi-user.target" ];
    # imsd registered again when what it registered over changes (why: ./voice-scripts.nix).
    systemd.services.sos-fp6-ims-watch = {
      description = "Register imsd again when the modem's network or the IMS PDN changes";
      wantedBy = [ "multi-user.target" ];
      after = [ "imsd.service" ];
      serviceConfig.ExecStart = lib.getExe scripts.imsWatch;
      serviceConfig.Restart = "always";
      serviceConfig.RestartSec = 2;
    };

    # The screen on for an incoming call: Calls' (imsd's), and one over the modem's own line, with
    # a notification (why: ./voice-scripts.nix). Was the first alone, inline: gdbus monitor on
    # org.gnome.Calls, InterfacesAdded with 'Inbound': <true> -> PowerSaveMode 0.
    # Said when calls can't reach the phone (why: ./voice-scripts.nix).
    systemd.user.services.sos-fp6-volte-status = {
      description = "Say when calls can't reach the phone (VoLTE not registered)";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      serviceConfig.ExecStart = lib.getExe scripts.volteStatus;
      serviceConfig.Restart = "always";
      serviceConfig.RestartSec = 5;
    };
    # A headset that connects becomes the default (why: ./voice-scripts.nix).
    systemd.user.services.sos-fp6-headset-route = {
      description = "Make a headset the default when it connects";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" "pipewire.service" "wireplumber.service" ];
      serviceConfig.ExecStart = lib.getExe scripts.headsetRoute;
      serviceConfig.Restart = "always";
      serviceConfig.RestartSec = 2;
    };
    systemd.user.services.sos-fp6-call-wake = {
      description = "Turn the screen on for an incoming call";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      serviceConfig.ExecStart = lib.getExe scripts.callWake;
      serviceConfig.Restart = "always";
      serviceConfig.RestartSec = 2;
    };

    # GNOME Calls through imsd-ofonod only: with "mm" too, the modem's audio-less voice would be a
    # second origin (upstream's 90_imsd-ofono.gschema.override). Its system default; a user's own
    # setting still wins.
    programs.dconf.profiles.user.databases = [{
      settings."org/gnome/Calls".autoload-plugins = [ "ofono" ];
    }];

    # What ims-pdn-up.sh would insert into pmOS's `inet filter` table (NixOS's is nixos-fw: it
    # finds none): the IMS protected ports and ESP, from the mobile interface only. The network's
    # requests (incoming calls, registration events) come in on them after IPsec.
    networking.firewall.interfaces."qmapmux*" = {
      allowedTCPPortRanges = [{ from = 45061; to = 45062; }];
      allowedUDPPortRanges = [{ from = 45061; to = 45062; }];
    };
    networking.firewall.extraInputRules = ''
      iifname "qmapmux*" meta l4proto esp accept comment "imsd: IPsec ESP from the IMS core"
    '';
  };
}
