# Waydroid with Google's apps (Play Store, Gmail, Maps, YouTube, Drive...) on the phone.
#
# Its Android image (LineageOS + GApps, ~1 GB from Waydroid's own servers) can't be part of the
# system image: `sos-waydroid-init` fetches it once, the first time the phone is online and has no
# image yet (/var/lib/waydroid/images), then never again (`sudo waydroid upgrade` for updates).
#
# One step only you can do, once: Google lets the Play Store sign in on a device it doesn't
# certify only after you register it. `sos-waydroid-gapps-id` prints its Android ID and the page
# (google.com/android/uncertified): sign in there with your Google account, paste the ID, wait a
# few minutes, then restart Waydroid's session (`waydroid session stop`, open an app again).
#
# What it can't do (round 13): calls, SMS and RCS. Android here has no SIM or modem; those are
# NixOS's (modem.nix: Calls, Chatty, mmcli).
{ config, lib, pkgs, ... }:
let
  waydroid = config.virtualisation.waydroid.package;
  gappsId = pkgs.writeShellScriptBin "sos-waydroid-gapps-id" ''
    # Waydroid's Android ID (Google Services Framework), for google.com/android/uncertified.
    id=$(sudo ${lib.getExe waydroid} shell -- sh -c \
      "sqlite3 /data/data/com.google.android.gsf/databases/gservices.db \"select value from main where name = 'android_id';\"" 2>/dev/null | tr -d '\r')
    if [ -z "$id" ]; then
      echo "No Android ID yet: start Waydroid once (open any Android app, or: waydroid session start), then run this again."
      exit 1
    fi
    echo "Android ID: $id"
    echo "Register it (once): https://www.google.com/android/uncertified (your Google account; paste the ID)"
    echo "Then, a few minutes later: waydroid session stop, and open the Play Store again."
  '';
in
{
  config = lib.mkIf config.virtualisation.waydroid.enable {
    environment.systemPackages = [ gappsId ];
    # A timer, every 5 minutes until there is an image: offline, the service is skipped (its
    # condition), never "failed" (round 13: a retrying service showed as a failed unit on every
    # rebuild until the phone went online). Not part of the boot either.
    systemd.timers.sos-waydroid-init = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "1min"; OnUnitInactiveSec = "5min"; };
    };
    systemd.services.sos-waydroid-init = {
      description = "Waydroid's Android image with Google's apps, once (sos-waydroid-gapps-id after)";
      after = [ "NetworkManager.service" "waydroid-container.service" ];
      # Only while there's no image yet; afterwards this does nothing at all.
      unitConfig.ConditionPathExists = "!/var/lib/waydroid/images/system.img";
      path = [ waydroid pkgs.iproute2 pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
        # Online only (a default route); else skipped until the timer's next try.
        ExecCondition = "${pkgs.bash}/bin/sh -c '${pkgs.iproute2}/bin/ip route show default | ${pkgs.gnugrep}/bin/grep -q .'";
        TimeoutStartSec = "2h"; # (~1 GB on a phone's Wi-Fi)
      };
      script = ''
        waydroid init -s GAPPS -f
        systemctl restart waydroid-container.service
      '';
    };

    # Android's graphics in software (SwiftShader), round 13b: Waydroid's image has Mesa 26.0.8,
    # which doesn't know this phone's Adreno ("unsupported GPU id 0x0 / chip id 0xf244010000"; the
    # phone's own Mesa 26.3 does), so its gralloc allocated nothing and SurfaceFlinger crashed in a
    # loop: a black Waydroid. Apps work; heavy 3D is slow. Back to the GPU (delete these two) once
    # a Waydroid image brings a Mesa that knows it. waydroid.cfg's [properties] survive upgrades.
    systemd.services.sos-waydroid-props = {
      description = "Waydroid's Android properties (software graphics)";
      wantedBy = [ "multi-user.target" ];
      before = [ "waydroid-container.service" ];
      unitConfig.ConditionPathExists = "/var/lib/waydroid/waydroid.cfg";
      path = [ waydroid pkgs.gnugrep pkgs.gnused pkgs.coreutils ];
      serviceConfig.Type = "oneshot";
      script = ''
        cfg=/var/lib/waydroid/waydroid.cfg changed=0
        grep -q '^\[properties\]' "$cfg" || printf '\n[properties]\n' >> "$cfg"
        for kv in "ro.hardware.gralloc = default" "ro.hardware.egl = swiftshader"; do
          k=''${kv%% =*}
          grep -qxF "$kv" "$cfg" && continue
          sed -i "/^$k[ =]/d" "$cfg"; sed -i "/^\[properties\]/a $kv" "$cfg"; changed=1
        done
        if [ $changed = 1 ] && [ -e /var/lib/waydroid/images/system.img ]; then waydroid upgrade --offline; fi
      '';
    };

    # Android running from login on (round 13b: "Waydroid should boot on startup"), so the swipe
    # right shows it at once. Costs ~1 GB of RAM while it runs; `waydroid session stop` ends it.
    systemd.user.services.sos-waydroid-session = {
      description = "Waydroid's Android session, from login on";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "izelnakri";
      environment.WAYLAND_DISPLAY = "wayland-0";
      serviceConfig = {
        ExecStartPre = "${pkgs.bash}/bin/bash -c 'for _ in $(seq 300); do [ -S \"$XDG_RUNTIME_DIR/wayland-0\" ] && [ -e /var/lib/waydroid/images/system.img ] && exit 0; sleep 1; done; exit 1'";
        ExecStart = "${lib.getExe waydroid} session start";
        ExecStop = "${lib.getExe waydroid} session stop";
        TimeoutStartSec = 310;
        Restart = "on-failure";
        RestartSec = 30;
      };
    };
  };
}
