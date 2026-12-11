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
  };
}
