# The Fairphone 6's modem on NixOS: mobile data (LTE/5G), SMS, calls (no voice yet: the phone's
# own speaker and microphones don't work in mainline Linux, postmarketOS's status page).
#
# The modem is the SoC's own (milos), not a USB one: the kernel starts it (q6v5_pas, modem.mbn from
# firmware.nix), it talks QMI over QRTR (in-kernel), and its data goes through the IPA accelerator
# (ipa_fws.mbn). Userspace, as postmarketOS runs it:
#
#   rmtfs         the modem's own storage (modemst1/2, fsg, fsc on the phone's UFS), served to
#                 it; `-s` starts the modem once that's ready (first boot: modem "offline"
#                 without it). Writable since 2026-12-13 (approved; below): the modem keeps its
#                 file system in modemst1/2 and fsc, as on Android; fsg, the factory copy, is
#                 read-only by the kernel. (Was `-r`, read-only: the rule until the IMEI was
#                 found missing.)
#   ModemManager  the modem over QRTR (nixpkgs builds it and libqmi with qrtr); NetworkManager
#                 uses it for mobile data: Phosh's Settings > Mobile Network (APN from
#                 mobile-broadband-provider-info), or `nmcli connection add type gsm ...`.
#   Calls, Chatty Phosh's phone and messages apps (Chatty: SMS/MMS through ModemManager, and
#                 Matrix, through the insecure olm, below). Fractal: Matrix on maintained crypto.
#
# Check on the phone: `mmcli -L` (the modem), `mmcli -m any` (SIM, signal, operator),
# `nmcli device` (the wwan device), `cat /sys/class/remoteproc/*/state` (modem: running).
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.fp6;
  # qmicli with --pdc-load-config fixed (it crashed on every load; libqmi 1.38.0, the latest release,
  # and main still free the mapped file: ./libqmi-pdc-load-config-free.patch) and a setter for the
  # modem's own IMS services (imsd mode turns its VoLTE off: ./libqmi-ims-set-services.patch).
  # Both are for upstream: UPSTREAM.md.
  qmicli = "${pkgs.libqmi.overrideAttrs (o: {
    patches = (o.patches or [ ]) ++ [ ./libqmi-pdc-load-config-free.patch ./libqmi-ims-set-services.patch ];
    doCheck = false;
  })}/bin/qmicli";
  carrierEnv = {
    SOS_QMICLI = qmicli;
    SOS_MMCLI = "${config.networking.modemmanager.package}/bin/mmcli";
    SOS_CARRIERS = "${./fp6-carriers.conf}";
    SOS_VOICE = cfg.voice; # (voice.nix: with imsd, no carrier profile)
  };
  # /run/sos-firmware: the system's firmware (the path NixOS gives the kernel) as links to its
  # files, modem_a's modem files in place of ours; the kernel's firmware path pointed at it.
  # (sos-fp6-modem-fw below; and at each switch, whose activation points the path back at the store.)
  fwTree = pkgs.writeShellScript "sos-fp6-fw-tree" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    m=/run/sos-modem-a o=/run/sos-firmware p=/sys/module/firmware_class/parameters/path
    f=$(cat $p); [ "$f" = $o ] && f=$(cat $o.orig)
    rm -rf $o.new; mkdir -p $o.new; cp -rsL "$f"/. $o.new/
    d=$o.new/qcom/milos/fairphone/fp6
    rm -f $d/modem.mbn* $d/modem.mdt* $d/modem.b* $d/modemr.jsn*; rm -rf $d/modem_pr
    for x in $m/image/modem.mdt $m/image/modem.b* $m/image/modemr.jsn $m/image/modem_pr; do ln -s "$x" $d/; done
    ln -s modem.mdt $d/modem.mbn # (the loader takes the segments' names from it: modem.b00, ...)
    rm -rf $o; mv $o.new $o; printf '%s' "$f" > $o.orig
    printf '%s' $o > $p
  '';
in
{
  options.sos.fp6.modem = lib.mkEnableOption "the Fairphone 6's modem: mobile data, SMS, calls" // { default = true; };

  config = lib.mkIf (cfg.enable && cfg.modem) (lib.mkMerge [
    {
      networking.modemmanager.enable = true;
      programs.calls.enable = true; # (GNOME Calls: its ModemManager plugin; call audio waits on the kernel)
      # Chatty: Phosh's messages app (SMS, MMS; also Matrix, which we don't use). It always builds
      # its Matrix part (libcmatrix), which needs libolm: deprecated by its authors, marked
      # insecure in nixpkgs (CVE-2024-45191/2/3: side channels in its end-to-end encryption, for
      # Matrix chats only: theoretical, its authors doubt they work over a network). SMS never runs
      # that code. Matrix in Chatty is fine for everyday chats; for chats that must stay private:
      # Fractal (below: Matrix in Rust on matrix-rust-sdk, its crypto vodozemac, maintained).
      # Allowed by exact version: a different olm stops the evaluation, for a fresh look.
      # (Round 13: was left out, SMS through mmcli only: [ pkgs.mobile-broadband-provider-info ].)
      # Also from a terminal: `mmcli -m any --messaging-list-sms`.
      environment.systemPackages = [ pkgs.chatty pkgs.fractal pkgs.mobile-broadband-provider-info ];
      nixpkgs.config.permittedInsecurePackages = [ "olm-3.2.16" ];
      # Chats in the background from the session's start (2026-12-14: after a reboot it wasn't,
      # until opened by hand: texts came with no notification). Its unit says
      # WantedBy=gnome-session.target, but NixOS ignores a packaged unit's [Install]: this says it.
      systemd.packages = [ pkgs.chatty ];
      systemd.user.services."sm.puri.Chatty-daemon".wantedBy = [ "gnome-session.target" ];

      # Mobile data after a boot with a SIM PIN (2026-12-14): NetworkManager asked for the PIN
      # before anyone was there (the session starts after the disk), took the cancel as final and
      # left mobile data off for the boot, after the PIN was typed at Phosh's prompt. This waits
      # for the SIM to be unlocked, then connects once, if mobile data is meant to be on (the
      # connection autoconnects, WWAN on) and isn't up.
      systemd.services.sos-fp6-data-after-unlock = {
        description = "Mobile data once the SIM is unlocked";
        wantedBy = [ "multi-user.target" ];
        after = [ "ModemManager.service" "NetworkManager.service" ];
        serviceConfig.Type = "simple";
        path = with pkgs; [ coreutils gnugrep gawk util-linux config.networking.networkmanager.package config.networking.modemmanager.package ];
        script = ''
          while true; do
            m=$(timeout 10 mmcli -m any -K 2>/dev/null)
            lock=$(echo "$m" | awk -F': ' '/modem.generic.unlock-required/ { print $2; exit }')
            state=$(echo "$m" | awk -F': ' '/modem.generic.state  / { print $2; exit }')
            case "$lock" in none|sim-pin2|--) case "$state" in registered|connected|connecting) break ;; esac ;; esac
            sleep 10
          done
          for try in $(seq 6); do
            [ "$(nmcli -t radio wwan)" = enabled ] || { echo "mobile data off (WWAN off): leaving it"; exit 0; }
            dev=$(nmcli -t -f DEVICE,TYPE,STATE device | awk -F: '$2 == "gsm" { print $1 ":" $3; exit }')
            [ -n "$dev" ] || { sleep 10; continue; }
            [ "''${dev#*:}" = connected ] && { echo "mobile data up (try $try)"; exit 0; }
            con=$(nmcli -t -f NAME,TYPE,AUTOCONNECT connection | awk -F: '$2 == "gsm" && $3 == "yes" { print $1; exit }')
            [ -n "$con" ] || { echo "no mobile data connection set to autoconnect: leaving it"; exit 0; }
            echo "SIM unlocked, mobile data down: connecting ($con, try $try)"
            nmcli --wait 30 connection up "$con" ifname "''${dev%%:*}" >/dev/null 2>&1
            sleep 5
          done
          echo "mobile data still down after the SIM unlock"
        '';
      };

      # Mobile data, any SIM, anywhere: the APN (and user/password) from the mobile broadband
      # provider database by the SIM's operator (NetworkManager's gsm.auto-config), so a Vodafone
      # TR SIM at home and any other SIM in any country need no setup. Roaming data off by default,
      # as Android does (no surprise bills abroad): calls and SMS roam regardless. Abroad, Phosh's
      # Settings > Mobile Network > Roaming, or `nmcli connection modify mobile gsm.home-only no`.
      # Made once, when there's no mobile connection yet: after that it's yours (Settings, nmcli),
      # kept across switches and boots; delete it to get these defaults back. (Was
      # networking.networkmanager.ensureProfiles, which rewrote it at every switch: a roaming
      # switch flipped in Settings went back.)
      systemd.services.sos-fp6-mobile-connection = {
        description = "Mobile data: a default connection, once";
        wantedBy = [ "multi-user.target" ];
        after = [ "NetworkManager.service" ];
        requires = [ "NetworkManager.service" ];
        path = [ config.networking.networkmanager.package pkgs.gnugrep ];
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        script = ''
          if nmcli -t -f TYPE connection show | grep -qx gsm; then echo "a mobile connection exists: kept as it is"; exit 0; fi
          nmcli connection add type gsm con-name mobile ifname "*" connection.autoconnect yes \
            gsm.auto-config yes gsm.home-only yes ipv4.method auto ipv6.method auto ipv6.addr-gen-mode stable-privacy
          echo "made the default mobile connection (APN by the SIM's operator, no data roaming)"
        '';
      };
    }
    # The phone's own modem (not in the VM test, which has none).
    (lib.mkIf cfg.hardware {
      systemd.packages = [ pkgs.rmtfs ];
      systemd.services.rmtfs = {
        wantedBy = [ "multi-user.target" ];
        # Writable since 2026-12-13 (approved): modemst1/2 were all zeros, Fairphone's flashing
        # erases them for Android's first boot to rebuild from fsg (the factory copy), and this
        # phone never booted Android after. Read-only, the modem's rebuilt file system lived in RAM
        # and it came up with IMEI "unknown": every network refused it (Turkcell, Türk Telekom,
        # Vodafone: "roaming not allowed", "network timeout"). Now the modem keeps its file system
        # (modemst1/2, fsc), as on Android. fsg stays read-only, by the kernel (blockdev --setro):
        # the factory copy can't change, whatever the modem asks. Backup of all four from before:
        # /var/lib/sos-modem-backup/2026-12-13 (root only, never off the phone: it holds the IMEI).
        # Was: rmtfs -r -P -s (-r: writes kept in a RAM shadow, never on the partitions).
        after = [ "sos-fp6-modem-fw.service" "sos-fp6-modemst-reset.service" ];
        wants = [ "sos-fp6-modem-fw.service" "sos-fp6-modemst-reset.service" ];
        serviceConfig.ExecStartPre = [ "${pkgs.util-linux}/bin/blockdev --setro /dev/disk/by-partlabel/fsg" ];
        serviceConfig.ExecStart = [ "" "${pkgs.rmtfs}/bin/rmtfs -P -s" ];
      };
      # The modem's firmware from the phone's own modem_a, not ours: FairBlobs' modem is
      # MPSS.DE.3.1.4-00683, the phone's (Fairphone's factory image, Oct 2026) MPSS.DE.3.1.4.c4-00209,
      # the build its factory copy of the modem's file system (fsg) is from. With ours the modem
      # rebuilt its file system without the IMEI (2026-12-13). The partition read-only; the kernel's
      # firmware path pointed at /run/sos-firmware, a tree of links to the system's firmware with
      # modem_a's modem files in place of ours. No modem.mdt there (another phone): ours, as before.
      # (Was: a bind mount over the firmware directory in the store. Reads of the store then saw
      # modem_a's files: copying the closure to the unlock partition failed its hash check, and the
      # links in it looped back on themselves, so the Wi-Fi's wpss.mbn didn't load.)
      systemd.services.sos-fp6-modem-fw = {
        description = "The modem's firmware from the phone's own modem_a partition";
        before = [ "rmtfs.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.util-linux pkgs.coreutils pkgs.gnugrep ];
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        script = ''
          m=/run/sos-modem-a
          mkdir -p $m
          mountpoint -q $m || mount -o ro /dev/disk/by-partlabel/modem_a $m
          [ -e $m/image/modem.mdt ] || { echo "no modem.mdt on modem_a: our modem firmware stays"; exit 0; }
          ${fwTree}
          # The kernel started the modem at boot, from ours: once more, from modem_a's, before rmtfs
          # serves its file system. Only the remoteproc named "modem" (never the ADSP's).
          for r in /sys/class/remoteproc/remoteproc*; do
            [ "$(cat $r/name)" = modem ] || continue
            [ "$(cat $r/state)" = running ] && echo stop > $r/state
            echo start > $r/state
          done
          echo "the modem's firmware: modem_a's ($(grep -o '"modem": *"[^"]*"' $m/verinfo/ver_info.txt 2>/dev/null | cut -d'"' -f4))"
        '';
      };
      # A switch points the kernel's firmware path back at the store (udev.nix): at the tree again,
      # rebuilt for the new system, when the service made one (no modem restart).
      system.activationScripts.sos-fp6-fw = {
        deps = [ "udevd" ];
        text = "[ -e /run/sos-firmware.orig ] && [ -e /run/sos-modem-a/image/modem.mdt ] && ${fwTree} || true";
      };
      # Once, when asked for (/var/lib/sos-modem-backup/reset-modemst): modemst1/2 back to the
      # backup's state (as Fairphone's script leaves them: empty), before the modem starts, so it
      # rebuilds its file system from fsg as on Android's first boot.
      systemd.services.sos-fp6-modemst-reset = {
        description = "The modem's file system back to the backup (once, when asked)";
        before = [ "rmtfs.service" "sos-fp6-modem-fw.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig.ConditionPathExists = "/var/lib/sos-modem-backup/reset-modemst";
        path = [ pkgs.coreutils ];
        serviceConfig.Type = "oneshot";
        script = ''
          b=$(cat /var/lib/sos-modem-backup/reset-modemst)
          n=/var/lib/sos-modem-backup/before-reset-$(date +%F-%H%M%S); mkdir -m 700 $n
          for p in modemst1 modemst2 fsc; do dd if=/dev/disk/by-partlabel/$p of=$n/$p.img bs=1M status=none; done
          chmod 400 $n/*; echo "the state before: $n"
          for p in modemst1 modemst2; do
            [ -s "$b/$p.img" ] || { echo "no $b/$p.img: nothing done"; exit 1; }
          done
          for p in modemst1 modemst2; do
            dd if="$b/$p.img" of=/dev/disk/by-partlabel/$p bs=1M conv=fsync status=none
            [ "$(sha256sum < "$b/$p.img")" = "$(sha256sum < /dev/disk/by-partlabel/$p)" ] && echo "$p: back to the backup" || { echo "$p: MISMATCH"; exit 1; }
          done
          rm /var/lib/sos-modem-backup/reset-modemst
        '';
      };
      # ModemManager after the modem's storage is served (it probes the QRTR modem at start),
      # and after the SIM's session is set up (below).
      # The IMEIs into the modem at every start, as Android's tctd does (fp6-imei.py: Fairphone's QMI
      # service 0x2ff, from the traceability partition). Without it: no IMEI on Linux, and the
      # networks reject the phone ("illegal ME"; 2026-12-13, after weeks of "the IMEI was lost").
      # Again whenever the modem starts again (sos-fp6-modem-fw restarts it; a deploy).
      systemd.services.sos-fp6-imei = {
        description = "The phone's IMEIs into its modem (from the traceability partition)";
        after = [ "rmtfs.service" "sos-fp6-modem-fw.service" ];
        wants = [ "rmtfs.service" ];
        partOf = [ "sos-fp6-modem-fw.service" "rmtfs.service" ];
        before = [ "ModemManager.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.python3Minimal}/bin/python3 -I ${./fp6-imei.py}";
          # (read-only: the partition is only read; nothing else written)
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
        };
      };
      # ModemManager 1.24.2 (the latest release, 2025-07) crashed (SIGSEGV, a use-after-free in
      # mm-netlink.c) as every mobile data connection started (2026-12-13): fixed upstream after
      # 1.24.2, commit 9317cbc4 (2026-10-04), here verbatim; drop it with the next release. Only the
      # daemon is patched: NetworkManager, Calls and Phosh keep nixpkgs' libmm-glib.
      # (Was: our own patch of the same fix, plus NLMSG_DATA (hdr) for NLMSG_DATA (buf), still in
      # upstream main: it matters only with several replies in one read, not what crashed.)
      networking.modemmanager.package = pkgs.modemmanager.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [
          ./modemmanager-netlink-uaf.patch
          # It aborted at every incoming call: a QMI call state it doesn't map (2026-12-13).
          # Not fixed upstream (main still asserts): ours, to send upstream.
          ./modemmanager-voice-unknown-state.patch
        ];
      });
      # The modem's carrier profile for the SIM (fp6-carrier.py, fp6-carriers.conf): VoLTE, the
      # operator's APNs and network policy; ROW for operators without one. And every network type
      # and band on. In the background: the SIM's operator is readable only after its PIN.
      systemd.services.sos-fp6-carrier = {
        description = "The modem's carrier profile for the SIM, and its radio settings";
        after = [ "ModemManager.service" "sos-fp6-modem-fw.service" "sos-fp6-imei.service" ];
        wants = [ "ModemManager.service" ];
        wantedBy = [ "multi-user.target" ];
        environment = carrierEnv;
        serviceConfig = {
          Type = "exec";
          ExecStart = "${pkgs.python3Minimal}/bin/python3 -I ${./fp6-carrier.py}";
        };
      };
      # The time zone from the network the phone is on (fp6-timezone.py): its country's main zone,
      # offline (abroad with data roaming off, GNOME's automatic time zone has no way to locate the
      # phone). time.timeZone is null on this host: the zone is the system's, set at runtime.
      systemd.services.sos-fp6-timezone = {
        description = "The time zone from the mobile network's country";
        after = [ "ModemManager.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ config.networking.modemmanager.package config.systemd.package ];
        environment = {
          MBPI = "${pkgs.mobile-broadband-provider-info}/share/mobile-broadband-provider-info/serviceproviders.xml";
          ZONETAB = "${pkgs.tzdata}/share/zoneinfo/zone.tab";
        };
        serviceConfig = {
          Type = "exec";
          ExecStart = "${pkgs.python3Minimal}/bin/python3 -I ${./fp6-timezone.py}";
          Restart = "always";
          RestartSec = 30;
        };
      };
      # ModemManager keeps the modem: restarted when it lists none while the modem runs (after a
      # resume, 2026-12-14: callers heard "busy" for 10 minutes). fp6-modem-guard.sh.
      systemd.services.sos-fp6-modem-guard = {
        description = "Restart ModemManager when it loses a running modem";
        after = [ "ModemManager.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ config.networking.modemmanager.package config.systemd.package pkgs.gnugrep pkgs.coreutils ];
        serviceConfig = {
          Type = "exec";
          ExecStart = "${pkgs.bash}/bin/bash ${./fp6-modem-guard.sh}";
          Restart = "always";
          RestartSec = 10;
        };
      };
      # Calls ring a sleeping phone. In suspend (s2idle) the CPU cluster took its deepest state,
      # where only the PDC's interrupts wake it; the modem's (IPA 654, IPCC 229) aren't routed to
      # the PDC, so an incoming call waited for the next alarm (2026-12-14: 25 minutes of 3-minute
      # suspends, no call woke it; packets over mobile data neither). The cluster only powers down
      # when its CPUs take their deepest idle state, and suspend skips disabled states: so, for
      # the suspend only, each CPU's deepest state is disabled (state2; the prime core has one deep
      # state, and the cluster can't power down without the others). Awake, all states as before.
      # (The kernel's own way, /dev/cpu_wakeup_latency, needs CONFIG_PM_QOS_CPU_SYSTEM_WAKEUP:
      # kernel.config has it for the next kernel build.)
      # And mobile data pauses for the sleep (the IMS PDN stays: calls, SMS): with it up, its
      # traffic (replies to what moved off Wi-Fi as it went down, a server's keepalive) woke the
      # phone within 1-6 s, every suspend, on the same IPA interrupt calls use: awake all day on
      # battery (`sos-fp6-check --suspend`: asleep). NetworkManager disconnects only its own bearer
      # (the patch above); the resume reconnects it. Mobile data off by hand stays off.
      environment.etc."systemd/system-sleep/sos-fp6-call-wake".source = pkgs.writeShellScript "sos-fp6-call-wake-sleep" ''
        # (Through NetworkManager, which accepts it while asleep: it keeps track. The first try
        # failed only for want of a PATH. Was, for a day: the bearer disconnected behind its back
        # through ModemManager, which left NetworkManager "connected" with no bearer, then stuck.)
        # (systemd-sleep runs hooks with no PATH: rm, timeout weren't found.)
        export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep gnused gawk util-linux systemd ])}
        log() { logger -t sos-fp6-sleep "$*"; }
        nmcli=${config.networking.networkmanager.package}/bin/nmcli
        mmcli=${config.networking.modemmanager.package}/bin/mmcli
        mark=/run/sos-fp6-data-paused
        case "$1" in pre) v=1 ;; post) v=0 ;; *) exit 0 ;; esac
        for s in /sys/devices/system/cpu/cpu*/cpuidle/state2/disable; do
          [ -e "$s" ] && echo $v > "$s"
        done
        if [ "$v" = 1 ]; then
          # (Not connected with a mark: still paused from the sleep before, a texts check went back
          # to sleep without bringing data back. The mark stays.)
          dev=$($nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null | awk -F: '$2 == "gsm" && $3 == "connected" { print $1; exit }')
          if [ -n "$dev" ] && timeout 15 $nmcli device disconnect "$dev" >/dev/null 2>&1; then
            echo "$dev" > $mark
            # Until ModemManager has the bearer down: nmcli returns first, and the modem's answer
            # arriving in the suspend woke the phone (1-5 s asleep). Then a moment for the last
            # packets. (At most 10 s.)
            imsdev=$(sed -n 's/^DEV=//p' /run/imsd.env 2>/dev/null)
            for _ in $(seq 20); do
              up=0
              for b in $(timeout 5 $mmcli -m any -K 2>/dev/null | awk -F': ' '/modem.generic.bearers.value/ { print $2 }'); do
                k=$(timeout 5 $mmcli -b "''${b##*/}" -K 2>/dev/null)
                echo "$k" | grep -q "status.connected *: yes" || continue
                [ "$(echo "$k" | sed -n 's/^bearer.status.interface *: //p')" = "$imsdev" ] || up=1
              done
              [ "$up" = 0 ] && break
              sleep 0.5
            done
            sleep 1
            log "mobile data paused for the sleep ($dev; the IMS PDN stays)"
          fi
        elif [ -s $mark ]; then
          # Data back a few seconds after the wake (sos-fp6-data-back), unless the wake is a texts
          # check (sos-fp6-sms-poll: it says so before then, and decides).
          systemd-run --no-block --collect --on-active=4 systemctl start --no-block sos-fp6-data-back.service >/dev/null 2>&1
          log "mobile data back after the sleep, unless it's a texts check ($(cat $mark))"
        fi
        exit 0
      '';
      # Mobile data back after a sleep (the sleep hook above starts it, 4 s after the wake), until
      # ModemManager has a data bearer up again (its word, not NetworkManager's). Not after a wake
      # that's a texts check going back to sleep (sos-fp6-sms-poll): data stays paused.
      systemd.services.sos-fp6-data-back = {
        description = "Mobile data back after a sleep";
        serviceConfig.Type = "oneshot";
        script = ''
          [ -e /run/sos-fp6-poll-wake ] && { echo "a texts check: mobile data stays paused"; exit 0; }
          [ -s /run/sos-fp6-data-paused ] || exit 0
          set -- "$(cat /run/sos-fp6-data-paused)"; rm -f /run/sos-fp6-data-paused
            export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep gnused gawk util-linux ])}
            nmcli=${config.networking.networkmanager.package}/bin/nmcli
            mmcli=${config.networking.modemmanager.package}/bin/mmcli
            imsdev=$(sed -n 's/^DEV=//p' /run/imsd.env 2>/dev/null)
            data_up() { # a connected bearer other than imsd's
              for b in $(timeout 5 $mmcli -m any -K 2>/dev/null | awk -F': ' '/modem.generic.bearers.value/ { print $2 }'); do
                k=$(timeout 5 $mmcli -b "''${b##*/}" -K 2>/dev/null)
                echo "$k" | grep -q "status.connected *: yes" || continue
                [ "$(echo "$k" | sed -n 's/^bearer.status.interface *: //p')" = "$imsdev" ] || return 0
              done
              return 1
            }
            for try in $(seq 6); do
              data_up && { logger -t sos-fp6-sleep "mobile data up (try $try)"; exit 0; }
              # (A disconnect by hand blocks autoconnect: connect it again, once it's awake.)
              $nmcli --wait 20 device connect "$1" >/dev/null 2>&1
              sleep 5
            done
            data_up && logger -t sos-fp6-sleep "mobile data up" || logger -t sos-fp6-sleep "mobile data still down after the resume"
                  '';
      };

      # Texts while asleep (2026-12-15): a text doesn't wake the phone (calls do: IPA reports a wake;
      # the modem's QMI indications come over glink, which doesn't), so it waited in the modem until
      # the next wake: imsd's keepalive, every 30 min. Every 3 min the phone wakes, ModemManager
      # takes what the modem kept, Chats stores and notifies; then, screen still off and on battery,
      # straight back to sleep (in ~5 s, not gsd-power's 30-60 s), mobile data and Bluetooth left
      # paused. Anything else (screen on, a call: its inhibitor refuses the sleep, the charger):
      # everything back. ~20 wakes of ~5 s an hour. Until the kernel wakes on texts (ROADMAP).
      systemd.timers.sos-fp6-sms-poll = {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnCalendar = "*:0/3"; WakeSystem = true; AccuracySec = "1s"; };
      };
      systemd.services.sos-fp6-sms-poll = {
        description = "Texts check while asleep";
        serviceConfig.Type = "oneshot";
        path = with pkgs; [ coreutils gnugrep gawk systemd util-linux config.networking.modemmanager.package ];
        script = ''
          poll=/run/sos-fp6-poll-wake
          touch $poll # (first: the wake's data/Bluetooth return looks for it at 4 s)
          # Only right after a wake: the timer also fires while the phone is awake.
          if ! journalctl -k --since -10s -o cat --no-pager 2>/dev/null | grep -q "PM: suspend exit"; then rm -f $poll; exit 0; fi
          sleep 6 # (after the wake's data/Bluetooth return at 4 s has seen the mark and passed)
          # What the modem kept: ModemManager reads each, Chats stores it and deletes it there.
          for _ in $(seq 20); do
            timeout 5 mmcli -m any --messaging-list-sms 2>/dev/null | grep -q "(received)" || break
            sleep 1
          done
          sess=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$4 == "seat0" { print $2 " " $3; exit }')
          screen=""
          if [ -n "$sess" ]; then
            uid=''${sess%% *}; user=''${sess#* }
            screen=$(runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus \
              busctl --user get-property org.gnome.Mutter.DisplayConfig /org/gnome/Mutter/DisplayConfig \
              org.gnome.Mutter.DisplayConfig PowerSaveMode 2>/dev/null | awk '{ print $2 }')
          fi
          ac=$(cat /sys/class/power_supply/*/online 2>/dev/null | grep -c '^1' || true)
          # (Tests on the charger: sos-fp6-check --sms-sleep creates this for its run.)
          [ ! -e /run/sos-fp6-sms-poll.as-on-battery ] || ac=0
          rm -f $poll
          if [ -n "$screen" ] && [ "$screen" != 0 ] && [ "$ac" = 0 ] &&
             systemctl suspend --check-inhibitors=yes 2>/dev/null; then
            logger -t sos-fp6-sleep "texts checked: back to sleep"
            exit 0
          fi
          logger -t sos-fp6-sleep "texts checked: staying awake (screen power: ''${screen:-unknown}, charger: $ac)"
          systemctl start --no-block sos-fp6-data-back.service sos-fp6-bt-back.service
        '';
      };

      # The same from a terminal: `sudo sos-fp6-carrier --list` (every network the firmware has a
      # profile for, and the pick), `--dry`; and qmicli, the fixed one, for the modem's QMI services
      # (MANUAL-TESTS.md: VoLTE status, profiles).
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "sos-fp6-carrier" ''
          ${lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}\n") carrierEnv)}exec ${pkgs.python3Minimal}/bin/python3 -I ${./fp6-carrier.py} "$@"
        '')
        (pkgs.writeShellScriptBin "qmicli" ''exec ${qmicli} "$@"'')
      ];
      # NetworkManager disconnects only its own bearer (pkgs/networkmanager, upstreamable): it
      # passed none to ModemManager, which then disconnects them all, so the IMS PDN (imsd's,
      # not NetworkManager's) went down whenever mobile data did: at every suspend (callers heard
      # "busy" from a sleeping phone, 2026-12-14), and with data switched off or at its limit.
      # And it leaves the modem up at suspend (as it does Wake-on-LAN devices): taking it down
      # removed the shared data link, every bearer with it (the IMS PDN too, even with the patch
      # above: `sos-fp6-check --suspend`). The modem stays on while the phone sleeps anyway.
      # The daemon only: what links libnm keeps nixpkgs' (nothing else rebuilt).
      networking.networkmanager.package = pkgs.networkmanager.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [
          ../../pkgs/networkmanager/disconnect-only-own-bearer.patch
          ../../pkgs/networkmanager/keep-modems-up-across-suspend.patch
          # (With the IMS PDN up the modem is "connected", never "registered" again, and the
          # APN lookup waited for "registered": mobile data stuck in "prepare" after it was
          # switched off and on, or paused for a sleep. 2026-12-14.)
          ../../pkgs/networkmanager/apn-lookup-when-connected.patch
        ];
      });
      systemd.services.ModemManager = {
        after = [ "rmtfs.service" "sos-fp6-uim.service" "sos-fp6-imei.service" ];
        wants = [ "rmtfs.service" "sos-fp6-uim.service" "sos-fp6-imei.service" ];
        # Started at boot, not only on demand (D-Bus/udev): a deploy stopped it as a changed
        # unit and nothing started it again, so the phone had no modem until a reboot (round 13).
        wantedBy = [ "multi-user.target" ];
        # Nothing done at suspend: ModemManager's default removes every modem when the host sleeps
        # and re-scans after (right for a USB modem that loses power; this one stays on). So at
        # each suspend the modem vanished, imsd (PartOf it) stopped, and callers heard "busy"
        # (2026-12-14); 1.24.2 also aborted on the way (mm_iface_modem_count_bearers: the IPA's
        # bearers are all multiplexed, checked against the non-multiplexed limit, 0), and the
        # re-scan after a resume sometimes failed (sos-fp6-modem-guard). Quick mode
        # (--test-quick-suspend-resume: the modem kept, only call/SMS signals while asleep) goes
        # through the same count: after a ModemManager patch (ROADMAP.md).
        serviceConfig.ExecStart = [ "" "${config.networking.modemmanager.package}/sbin/ModemManager --test-no-suspend-resume" ];
      };
      # The SIM's session. Android's radio layer opens it at boot; nothing on Linux does, so the
      # modem said "SIM missing" with a SIM in it (round 13: "GW primary session index unknown";
      # qmicli: the card present, its USIM detected, "Primary GW: session doesn't exist").
      # postmarketOS's msm-modem-uim-selection does the same: the first USIM application on a
      # present card becomes the primary session. Runtime only (the modem's storage is rmtfs's,
      # read-only): nothing on the phone changes.
      systemd.services.sos-fp6-uim = {
        description = "The SIM's session on the modem (before ModemManager)";
        after = [ "rmtfs.service" ];
        wants = [ "rmtfs.service" ];
        path = [ pkgs.libqmi pkgs.gawk pkgs.coreutils pkgs.gnugrep ];
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        script = ''
          # slot,aid of the first USIM application on a present card.
          pick() { awk '
            /^Slot \[[0-9]+\]:/ { gsub(/[^0-9]/, "", $2); slot = $2; present = 0 }
            /Card state: .present./ { present = 1 }
            /Application type: .*usim/ { usim = present }
            /Application ID:/ { getline; if (usim) { gsub(/[ \t]/, ""); print slot "," $0; exit } }' <<<"$status"; }
          # Until the card lists its USIM, up to a minute: the modem answers QMI once it's up (rmtfs
          # -s starts it), but the card a moment later still has no applications (2026-12-13: run
          # 2.5 s after the modem came up, "no USIM on a present card" with the SIM in, and no
          # modem in ModemManager). Was: the first answer decided.
          status=""; p=""
          for _ in $(seq 30); do
            status=$(qmicli -d qrtr://0 --uim-get-card-status 2>/dev/null) || status=""
            if grep -q "Primary GW:   slot" <<<"$status"; then echo "the SIM's session is already open"; exit 0; fi
            p=$(pick); [ -z "$p" ] || break
            sleep 2
          done
          [ -n "$status" ] || { echo "the modem doesn't answer (no QMI): nothing to do"; exit 0; }
          [ -n "$p" ] || { echo "no USIM on a present card after a minute (no SIM?)"; exit 0; }
          pick=$p
          qmicli -d qrtr://0 --uim-change-provisioning-session="slot=''${pick%%,*},activate=yes,session-type=primary-gw-provisioning,aid=''${pick#*,}"
          echo "the SIM's session: slot ''${pick%%,*}"
        '';
      };
    })
  ]);
}
