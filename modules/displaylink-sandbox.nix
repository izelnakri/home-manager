# DisplayLinkManager (closed source; nixpkgs' module runs it as root with every capability) as an
# unprivileged, network-less service. Same screens, hotplug and resolutions: everything it touches
# is a device file or its own log, handed to it by group instead of by root.
#
#   sos.displaylink.sandbox = true;   (with nixpkgs' services.xserver.videoDrivers = [ "displaylink" ])
#
# Measured on the Pi (what the running root DisplayLinkManager had open): the adapter
# (/dev/bus/usb/*, vendor 17e9), its evdi screen (/dev/dri/cardN), /var/log/displaylink, two
# message pipes in /tmp, a Unix socketpair and a netlink socket (udev: plug/unplug); at start one
# IPv4 UDP socket it needs to exist (no traffic).
# So it gets:
#   - its own throwaway user (DynamicUser), in `video` (the evdi screens) and `displaylink` (the
#     adapters, by the udev rule below; and evdi's root-only "add a screen" file, for docks with
#     more outputs than evdi.initial_device_count);
#   - no capabilities, no privilege gains, no IP traffic at all (every packet dropped);
#   - a read-only system, no /home, a private /tmp, only USB and DRM devices.
# It still sees what it draws on that screen (that's its job); it can't read your files, reach the
# network, or become root, so a malicious dock or a bug in it stays inside.
#
# Not for machines that suspend yet: nixpkgs' powerManagement hooks talk to it through
# /tmp/PmMessagesPort_*, which the private /tmp hides (the Pi never suspends; the omnibook does).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.displaylink;
  # evdi makes more screens when this (root-only) sysfs file is written: hand it to the group.
  evdiAdd = "/sys/devices/evdi/add";
  allowEvdiAdd = pkgs.writeShellScript "dlm-evdi-add" ''
    [ -e ${evdiAdd} ] || exit 0
    ${pkgs.coreutils}/bin/chgrp displaylink ${evdiAdd}
    ${pkgs.coreutils}/bin/chmod 0220 ${evdiAdd}
  '';
in
{
  options.sos.displaylink.sandbox = lib.mkEnableOption "DisplayLinkManager as an unprivileged service without network access";

  config = lib.mkIf cfg.sandbox {
    users.groups.displaylink = { };

    # DisplayLink adapters and docks (vendor 17e9): DisplayLinkManager's group may open them.
    services.udev.extraRules = ''
      SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="17e9", GROUP="displaylink", MODE="0660"
    '';

    # As early as it can: the screen is how this machine talks to you, so the manager starts as
    # soon as udev, the modules and a writable /var are there (not after basic.target and
    # display-manager, nixpkgs' order: 3-4 s later on the Pi), and goes first while the rest of
    # the boot competes for the CPU and the disk.
    systemd.services.dlm = {
      after = lib.mkForce [ "systemd-udevd.service" "systemd-modules-load.service" "local-fs.target" "systemd-tmpfiles-setup.service" ];
      before = [ "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      unitConfig.DefaultDependencies = false;
    };
    systemd.services.dlm.serviceConfig = {
      Nice = -5;
      CPUWeight = 1000;
      IOWeight = 1000;
      DynamicUser = true;
      SupplementaryGroups = [ "video" "displaylink" ];
      ExecStartPre = [ "+${allowEvdiAdd}" ]; # (+: as root, before it drops to its user)
      ReadWritePaths = [ "-${evdiAdd}" ]; # (-: no evdi loaded, no error)
      UMask = "0077";

      # No rights: no capabilities, no setuid, nothing it could gain.
      CapabilityBoundingSet = "";
      AmbientCapabilities = "";
      NoNewPrivileges = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      SystemCallArchitectures = "native";

      # No network. It needs Unix sockets and netlink (udev's plug/unplug events), and opens one IPv4
      # UDP socket at start (exits without it; measured: socket(AF_INET, SOCK_DGRAM) then exit 1),
      # so IPv4 sockets may be made, but every IP packet in or out is dropped (IPAddressDeny, also
      # loopback). (Not PrivateNetwork: udev's events only reach the host's network namespace.)
      RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" "AF_INET" ];
      IPAddressDeny = "any";

      # Sees only what it needs: system read-only, no homes, private /tmp, USB + DRM devices.
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      ProtectProc = "invisible";
      DevicePolicy = "closed";
      DeviceAllow = [ "char-usb_device rw" "char-drm rw" ];
    };

    # Every start says how it went (`journalctl -u dlm-check`): which screen came up and when, or
    # why none did. A dock its group can't open (its device file still by another system's
    # numbers: round 6 on the Pi) is fixed on the spot (the device added again: udev's rule),
    # and the manager restarted once if still nothing. Its "DisplayLink:" lines in the journal.
    systemd.services.dlm-check = {
      description = "DisplayLink: a screen within a minute of the manager's start, or why not";
      wantedBy = [ "dlm.service" ];
      after = [ "dlm.service" ];
      bindsTo = [ "dlm.service" ];
      path = [ pkgs.coreutils config.systemd.package ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; RuntimeDirectory = "dlm-check"; RuntimeDirectoryPreserve = "yes"; };
      script = ''
        docks() { for d in /sys/bus/usb/devices/*; do [ "$(cat "$d/idVendor" 2>/dev/null)" = 17e9 ] && echo "$d"; done; }
        # A connector of an evdi card (DisplayLink's) with a screen on it.
        screen() {
          for c in /sys/class/drm/card*-*; do
            [ "$(cat "$c/status" 2>/dev/null)" = connected ] || continue
            # Its card's driver: the connector's own directory first (/sys/class/drm holds links;
            # their dirname is /sys/class/drm, which has no driver: every screen looked missing, and
            # the manager was restarted a minute in, the screen going dark under the password prompt).
            # case $(readlink -f "$(dirname "$c")/device/driver" 2>/dev/null) in *evdi*) echo "''${c##*/}"; return 0 ;; esac
            case $(readlink -f "$(dirname "$(readlink -f "$c")")/device/driver" 2>/dev/null) in *evdi*) echo "''${c##*/}"; return 0 ;; esac
          done
          return 1
        }
        [ -n "$(docks)" ] || { echo "DisplayLink: no dock on USB (the manager waits for one)"; exit 0; }
        for t in $(seq 1 60); do
          if s=$(screen); then echo "DisplayLink: screen on $s after ''${t}s"; rm -f /run/dlm-check/restarted; exit 0; fi
          sleep 1
        done
        fixed=""
        for d in $(docks); do
          node=/dev/bus/usb/$(printf %03d "$(cat "$d/busnum")")/$(printf %03d "$(cat "$d/devnum")")
          g=$(stat -c %G "$node" 2>/dev/null || echo "?")
          if [ "$g" != displaylink ]; then
            echo "DisplayLink: the dock ($node) belongs to group $g, not displaylink: the manager can't open it. Adding the device again (udev's rule)."
            udevadm trigger --action=add "$d"; fixed=1
          fi
        done
        udevadm settle --timeout=10 || true
        if [ -n "$fixed" ] || [ ! -e /run/dlm-check/restarted ]; then
          echo "DisplayLink: no screen 60 s after the manager started (none plugged into the dock?): restarting the manager once."
          touch /run/dlm-check/restarted
          systemctl restart --no-block dlm.service
        else
          echo "DisplayLink: still no screen after a restart. A screen plugged into the dock and on? Its cable? The manager's log: /var/log/displaylink (encrypted, for DisplayLink's support)."
        fi
      '';
    };
  };
}
