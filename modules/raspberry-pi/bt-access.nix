# Reach the Pi from a phone over Bluetooth, with nothing configured on the Pi (no network needed).
#
#   pi4.bluetooth.access.enable = true;   (on in the default image)
#
# The Pi is always visible as "izels-pi4". Pair from the phone's Bluetooth settings: the Pi shows
# "Pair <phone>? <code>" (MHS screen + desktop notification) with the same code as the phone;
# accept with SUPER+Y (also on the lock screen) or `bt-accept` from any session. For 2 minutes
# after boot (or `bt-visible`) it pairs without asking (a first phone with no screen/keyboard
# around). The phone becomes trusted and can then, any time (crates/bt-access, Rust):
#   * Serial console: an app like "Serial Bluetooth Terminal" (Android) → Devices → izels-pi4 →
#     connect → `login:` prompt. Works with no network at all.
#   * SSH over Bluetooth networking (PAN): phone's Bluetooth settings → izels-pi4 → enable
#     "Internet access"/"Network access", then `ssh izelnakri@10.44.0.1` (Termux, ConnectBot).
#     The phone gets 10.44.0.x by DHCP; if the Pi is online it also shares its connection (NAT).
#   * Phone as keyboard/mouse: any Bluetooth HID keyboard app (pairs as an input device).
#
# Security: outside the 2-minute window nobody pairs without someone at the Pi (or logged in)
# accepting; during it anyone in radio range could pair and reach a login prompt (password still
# required). Trusted devices keep access; `bluetoothctl remove <MAC>` revokes one.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.bluetooth.access;
  tools = pkgs.callPackage ../../pkgs/pi4-rust { };
  # No sudo: a polkit rule (below) lets wheel users signal bt-access, and nothing else.
  bt-visible = pkgs.writeShellScriptBin "bt-visible" ''
    # Pairing WITHOUT a code again for ${toString cfg.window}s (a first phone, no screen/keyboard).
    exec ${config.systemd.package}/bin/systemctl kill --signal=USR1 bt-access.service
  '';
  bt-accept = pkgs.writeShellScriptBin "bt-accept" ''
    # Accept the Bluetooth pairing request the Pi is showing ("Pair <name>? <code>"; SUPER+Y).
    if [ ! -s /run/bt-access/pending ]; then echo "no pairing request waiting"; exit 1; fi
    IFS=$(printf '\t') read -r code name _ < /run/bt-access/pending
    ${config.systemd.package}/bin/systemctl kill --signal=USR2 bt-access.service &&
      echo "accepted: $name''${code:+ (code $code)}"
  '';
  # Called by bt-access with "<name> <code>": the request on every desktop session (the MHS
  # dashboard reads /run/bt-access/pending itself).
  bt-pair-prompt = pkgs.writeShellScript "bt-pair-prompt" ''
    # hyprctl: the system's own (no desktop: no sessions to notify, nothing to do).
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.util-linux ]}:/run/current-system/sw/bin:$PATH
    msg="Bluetooth: pair \"$1\"?''${2:+  Code $2 (same as on the device)}   SUPER+Y accepts (or: bt-accept)"
    for d in /run/user/*/hypr/*/; do
      [ -d "$d" ] || continue
      uid=$(stat -c %u "$d"); user=$(id -nu "$uid") || continue
      runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" HYPRLAND_INSTANCE_SIGNATURE="$(basename "$d")" \
        hyprctl notify 1 25000 0 "$msg" >/dev/null 2>&1 || true
    done
  '';
in
{
  options.pi4.bluetooth.access = {
    enable = lib.mkEnableOption "zero-setup Bluetooth access (pairing window, serial console, SSH over PAN)";
    name = lib.mkOption {
      type = lib.types.str;
      default = "izels-pi4";
      description = "Bluetooth name the phone sees.";
    };
    window = lib.mkOption {
      type = lib.types.ints.between 0 3600;
      default = 120;
      description = ''
        Seconds after boot (or bt-visible) during which new devices pair WITHOUT a code (a first
        phone when there's no screen/keyboard to accept on). Any other time a device pairs when
        accepted on the Pi: SUPER+Y or bt-accept (the Pi shows the request and its code).
      '';
    };
    serialChannel = lib.mkOption {
      type = lib.types.ints.between 1 30;
      default = 22; # clear of BlueZ's own HFP/HSP/OBEX channels
      description = "RFCOMM channel of the serial console (apps find it via SDP).";
    };
    network = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Bluetooth networking (PAN NAP) so the phone can SSH in.";
      };
      address = lib.mkOption {
        type = lib.types.str;
        default = "10.44.0.1";
        description = "The Pi's address on the Bluetooth network (/24).";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      hardware.bluetooth.enable = true;
      # Re-pairing a phone that forgot the Pi goes through the agent (i.e. the window), too.
      hardware.bluetooth.settings.General.JustWorksRepairing = "confirm";
      boot.kernelModules = [ "uhid" ]; # phone-as-keyboard: BlueZ HID devices via /dev/uhid
      environment.systemPackages = [ bt-visible bt-accept ];
      # bt-visible / bt-accept without sudo (also from a key binding): wheel users may send
      # signals to bt-access.service, and only that.
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit") == "bt-access.service" && action.lookup("verb") == "kill" &&
              subject.isInGroup("wheel")) {
            return polkit.Result.YES;
          }
        });
      '';

      systemd.services.bt-access = {
        description = "Bluetooth access: pairing window, serial console, PAN";
        after = [ "bluetooth.service" ] ++ lib.optional cfg.network.enable "bt-pan.service";
        requires = [ "bluetooth.service" ];
        wants = lib.optional cfg.network.enable "bt-pan.service";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = lib.escapeShellArgs ([
            "${tools}/bin/bt-access"
            "--name" cfg.name
            "--window" (toString cfg.window)
            "--serial-channel" (toString cfg.serialChannel)
            "--login" "${pkgs.shadow}/bin/login"
            "--state-dir" "/run/bt-access"
            "--prompt-cmd" "${bt-pair-prompt}"
          ] ++ lib.optionals cfg.network.enable [ "--nap-bridge" "pan0" ]);
          Restart = "always";
          RestartSec = 3;
          # /run/bt-access: "pending" (the request the dashboard shows), "window" (bt-autopair).
          RuntimeDirectory = "bt-access";
          RuntimeDirectoryMode = "0755";
          # Root: it spawns `login` (PAM) for serial sessions, like getty.
        };
      };
    }

    (lib.mkIf cfg.network.enable {
      boot.kernelModules = [ "bnep" "bridge" ];

      # pan0: the bridge BlueZ adds each phone's bnep interface to; DHCP for phones on it.
      systemd.services.bt-pan = {
        description = "Bluetooth network bridge (pan0) + DHCP for phones";
        before = [ "bt-access.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.iproute2 ];
        preStart = ''
          ip link show pan0 >/dev/null 2>&1 || ip link add pan0 type bridge
          ip addr replace ${cfg.network.address}/24 dev pan0
          ip link set pan0 up
        '';
        serviceConfig = {
          ExecStart = lib.escapeShellArgs [
            "${pkgs.dnsmasq}/bin/dnsmasq" "--keep-in-foreground" "--conf-file=/dev/null"
            "--interface=pan0" "--bind-dynamic" "--except-interface=lo"
            "--port=0" # DHCP only, no DNS server
            "--dhcp-range=${lib.removeSuffix ".1" cfg.network.address}.10,${lib.removeSuffix ".1" cfg.network.address}.50,255.255.255.0,12h"
            "--dhcp-option=option:router,${cfg.network.address}"
            "--dhcp-option=option:dns-server,9.9.9.9,1.1.1.1"
            "--dhcp-leasefile=/run/bt-pan/leases"
          ];
          RuntimeDirectory = "bt-pan";
          Restart = "always";
          RestartSec = 3;
        };
      };

      networking.networkmanager.unmanaged = [ "interface-name:pan0" "interface-name:bnep*" ];
      networking.firewall.interfaces.pan0.allowedUDPPorts = [ 67 ]; # DHCP (SSH is open already)
      # Share the Pi's connection with the phone (otherwise Android may treat the link as useless).
      networking.nat = {
        enable = true;
        internalInterfaces = [ "pan0" ];
      };
    })
  ]);
}
