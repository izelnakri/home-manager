# The Fairphone 6 / 6+ on NixOS, phase 1 (INSTALL.md): its mainline kernel, firmware and boot image
# (modules/fairphone/fp6.nix), its root on a microSD card or a USB stick (the image below: the
# same image for either), Phosh (the phone shell postmarketOS uses: calls, on-screen keyboard),
# Waydroid, SSH over the USB cable. Android stays installed on the phone's own storage: the first
# boots are `fastboot boot` from RAM, nothing written to the phone.
#
#   nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.bootImage   boot.img
#   nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.sdImage     the root
#
# Phase 2 (INSTALL.md): the root on `userdata`, encrypted (sos.disk, unl0kr's on-screen keyboard
# in the initrd), and a boot menu over UFS, microSD and USB, as the Pi's.
{ config, lib, pkgs, modulesPath, ... }:
# (Was its own copy of the password, "testing" hashed here: now the Pi's sos.password, below.)
{
  imports = [
    ../../modules/sos-tzupdate.nix # tzupdate: a zone two of three asks agree on (shared with the Pi)
    ../../modules/sos-display.nix # each screen's mode: the sharpest ~60 Hz one within budget (dock.nix: 4K on USB 3)
    ../../modules/wifi-country.nix # the Wi-Fi country of the time zone
    ../../modules/claude-code-policy.nix # Claude Code may never read ~/.ssh, ~/.gnupg, ~/.password-store
    ../../modules/sos-route.nix # `mosh izels-pi4` / `omnibook` on the fastest link
    ../../modules/fairphone/sensors.nix # rotation, light, proximity: the ADSP sensor hub (hexagonrpcd + libssc)
    ../../modules/fairphone/audio.nix # the speakers (the card is made in the unlock system: its topology here too)
    ../../modules/fairphone/thermal.nix # CPU throttling from 85 °C (the device tree has no passive trips)
    ../../modules/raspberry-pi/vnc.nix # sos.vnc: the phone's screen over VNC (localhost, via SSH)
    # (The first-install card image moved to ./image.nix: fairphone-6-plus-image. Was:
    #   "${modulesPath}/installer/sd-card/sd-image.nix" # the root image (microSD or USB stick))
    ../../modules/fairphone/storage.nix # UFS + microSD: two systems, ~/Storage, daily backups, sos-boot
    ../../modules/fairphone/gestures.nix # two-finger swipes: dashboard ← Phosh → Waydroid
    ../../modules/fairphone/fp6.nix
    ../../modules/fairphone/usb-net.nix # SSH over the USB cable (172.16.42.1), awake while it's held
    ../../modules/fairphone/unlock.nix # the unlock system (on `super`) and this side of its hand-over
    ../../modules/android.nix # scrcpy + adb (shared with the Pi)
    ../../modules/disk.nix # sos.disk: phase 2's encrypted userdata, the Pi's declaration
    ../../modules/raspberry-pi/passwords.nix # sos.password: the Pi's one password (login, sudo, lock screen)
    ../../modules/raspberry-pi/tailscale-join.nix # Tailscale, as izels-fp6-plus
    ../../modules/fairphone/sessions.nix # Phosh or Hyprland (sos-session)
    ../../modules/fairphone/sleep.nix # quiet wakes (screen off), texts while asleep, wake reasons
    ../../modules/fairphone/dock.nix # DisplayLink (sandboxed), the Pi's Hyprland on a dock, awake while docked
    ../../modules/fairphone/xr.nix # VITURE glasses (head tracking) and Stardust XR through Monado, as on the Pi
    ../../modules/fairphone/modem.nix # mobile data, SMS, calls (rmtfs read-only, ModemManager)
    ../../modules/fairphone/voice.nix # calls: imsd (VoLTE in userspace, audio through PipeWire) or the modem's own
    ../../modules/fairphone/data-usage.nix # sos-data-usage: mobile data per billing cycle, a warning and a limit
    ../../modules/fairphone/hwcheck.nix # sos-fp6-check: the hardware, on the phone (make fp6-hwtest)
    ../../modules/fairphone/wifi-board.nix # its own Wi-Fi calibration, from its modem partition (5 GHz)
    ../../modules/fairphone/waydroid-gapps.nix # Waydroid's image with Google's apps, fetched once
    # The Pi's, shared (round 13):
    ../../modules/fairphone/home.nix # izelnakri's home: the Pi's (zsh, nvim, herdr, git, scripts...)
    ../../modules/sync.nix # sos.sync: ~/Sync on all your devices (Syncthing, `sos-sync`)
    ../../modules/phone-link.nix # sos.phoneLink: KDE Connect (Valent) with your computers
    ../../modules/printing.nix # sos.printing: any printer, by cable or wirelessly
    ../../modules/raspberry-pi/audio.nix # PipeWire + Bluetooth headsets (A2DP + HFP mic), bt-pair
    ../../modules/raspberry-pi/xremap.nix # sos.xremap: the omnibook's key remaps, for a keyboard on a dock
    ../../modules/fairphone/net.nix # the Pi's ways in: hotspot, Bluetooth, sharing both ways (round 13b)
  ];
  sos.xremap.onlyWithKeyboard = true; # (else Phosh's on-screen keyboard never shows: see xremap.nix)
  programs.nix-ld.enable = true; # as on the Pi: Claude Code's binary (home/claude-code.nix) and other plain Linux programs
  # Chromium-based apps (Brave, from home/pi4.nix; Electron ones) native on Wayland: sharp at the
  # phone's scale, real touch. The Pi sets it in hyprland.lua; Phosh had nothing, so XWayland.
  environment.sessionVariables.NIXOS_OZONE_WL = "1";
  # Bluetooth off for a sleep with nothing connected, on again at the wake. 2026-12-14 19:54 the
  # chip (WCN6755) missed the kernel's suspend commands (0x0c01, 0x0c1a: -110), hci_qca crashed it
  # for a dump, and it never answered again: its power comes through the PMU it shares with Wi-Fi
  # (pwrseq-qcom_wcn), so rfkill can't power-cycle it: only a reboot brings it back. Off, the kernel sends it
  # nothing at suspend, and it draws nothing. Connected (a headset), it stays on: a call keeps the
  # phone awake anyway (imsd's inhibitor). (bt-keepalive is frozen for the sleep: no race.)
  environment.etc."systemd/system-sleep/sos-fp6-bt".source = pkgs.writeShellScript "sos-fp6-bt-sleep" ''
    # (systemd: post's systemctl start. Without it, Bluetooth's return never started after a user's
    # wake, 2026-12-15: bt-keepalive powered it on ~13 s later instead.)
    # Was: export PATH=''${lib.makeBinPath (with pkgs; [ coreutils gnugrep util-linux bluez ])}
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep util-linux bluez systemd ])}
    mark=/run/sos-fp6-bt-off
    case "$1" in
      pre)
        # (Off with a mark: off from the sleep before, a quiet wake went back to sleep. It stays.)
        timeout 5 bluetoothctl show 2>/dev/null | grep -q "Powered: yes" || exit 0
        rm -f $mark
        [ -z "$(timeout 5 bluetoothctl devices Connected 2>/dev/null)" ] || { logger -t sos-fp6-sleep "Bluetooth kept on for the sleep (a device connected)"; exit 0; }
        timeout 5 bluetoothctl power off >/dev/null 2>&1 && touch $mark && logger -t sos-fp6-sleep "Bluetooth off for the sleep (nothing connected)"
        ;;
      post)
        # On after the wake (sos-fp6-bt-back), unless it's a quiet wake (a timer:
        # modules/fairphone/sleep.nix; bt-back waits for the wake's kind).
        [ -e $mark ] || exit 0
        # Was: systemd-run --no-block --collect --on-active=4 systemctl start --no-block sos-fp6-bt-back.service
        systemctl start --no-block sos-fp6-bt-back.service >/dev/null 2>&1
        ;;
    esac
    exit 0
  '';
  systemd.services.sos-fp6-bt-back = {
    description = "Bluetooth back after a sleep";
    serviceConfig.Type = "oneshot";
    path = with pkgs; [ coreutils gnugrep util-linux bluez ];
    script = ''
      # (Was: [ -e /run/sos-fp6-quiet-wake ] && ..., 4 s after the wake)
      for _ in $(seq 50); do [ -e /run/sos-fp6-wake.decided ] && break; sleep 0.2; done
      [ "$(cat /run/sos-fp6-wake.decided 2>/dev/null)" = quiet ] && { echo "a quiet wake: Bluetooth stays off"; exit 0; }
      [ -e /run/sos-fp6-bt-off ] || exit 0
      rm -f /run/sos-fp6-bt-off
      timeout 10 bluetoothctl power on >/dev/null 2>&1
      logger -t sos-fp6-sleep "Bluetooth on after the sleep: $(timeout 5 bluetoothctl show 2>/dev/null | grep -o "Powered: [a-z]*")"
    '';
  };

  sos.fp6.enable = true;
  # The Pi's (imports above), on here too:
  sos.sync.enable = true;
  sos.phoneLink.enable = true;
  sos.printing.enable = true;
  # Installed (round 13: boot_a holds NixOS): a rebuild on the phone writes its boot image to the
  # running slot's boot partition too, through sos-fp6-install's checks (pkgs/fairphone-fp6/tools.nix).
  sos.fp6.flashOnRebuild = true;
  # (Was: "NOT a flashable image yet": no kernel, DTB, firmware or boot image. Those are here now.)

  # The root: modules/fairphone/storage.nix (sos.fp6.storage.root, set per system in flake.nix);
  # the first-install card image (ext4 NIXOS_FP6 + FP6BOOT): ./image.nix. Was here:
  # # The root: ext4 labelled NIXOS_FP6, found by its label on the microSD card or a USB stick (OTG).
  # # Its first partition (FAT) carries this generation's boot.img too, for `fastboot boot` from
  # # any computer the card is read on.
  # image.baseName = "nixos-fp6";
  # sdImage = {
  #   rootVolumeLabel = "NIXOS_FP6";
  #   firmwarePartitionName = "FP6BOOT";
  #   # Room for boot.img (35 MB: the kernel and a 23 MB initrd) and the next one; the default
  #   # 30 MB stopped the first image build ("Disk full").
  #   firmwareSize = 128;
  #   compressImage = false;
  #   populateFirmwareCommands = ''
  #     cp ${config.system.build.bootImage} firmware/boot.img
  #   '';
  #   populateRootCommands = "";
  # };

  # One name everywhere, as the Pi's: Tailscale (`mosh izelnakri@izels-fp6-plus`), the LAN
  # (izels-fp6-plus.local), the prompt. Was: "fairphone-6-plus".
  networking.hostName = "izels-fp6-plus";
  services.avahi = {
    enable = true;
    nssmdns4 = true; # (and izels-pi4.local, omnibook.local from here)
    settings.publish = { disable-publishing = false; publish-addresses = true; };
  };
  # As on the Pi (remote.nix): tailnet devices are yours, everything is open to them; other
  # networks see SSH + mosh.
  networking.firewall.trustedInterfaces = [ "tailscale0" ];
  programs.mosh.enable = true;
  networking.networkmanager.enable = true;
  networking.firewall.enable = true;
  # The firewall on nftables (round 13, the first boot on the phone): the iptables one failed,
  # "Extension pkttype revision 0 not supported, missing kernel module?" (this kernel has nf_tables
  # but not every old xt_* match); nftables matches packet types natively.
  networking.nftables.enable = true;

  # NixOS's "grow the root to fill the card" failed on the first boot: `lsblk -o MAJ:MIN` pads its
  # output ("179:2  "), and sfdisk refused "-N2  ". (It also takes the minor number for the
  # partition's: equal on an SD card only by luck.) The partition number itself, trimmed. It only
  # runs on a card's first boot (its condition file is gone after that): a card whose first boot
  # failed to grow is grown by hand (`sfdisk -N2` + `resize2fs`, done for the first card in round 13).
  systemd.services.expand-root-partition.script = lib.mkForce ''
    rootPart=$(${lib.getExe' pkgs.util-linux "findmnt"} -n -o SOURCE /)
    bootDevice=$(${lib.getExe' pkgs.util-linux "lsblk"} -npo PKNAME "$rootPart")
    partNum=$(${lib.getExe' pkgs.util-linux "lsblk"} -npo PARTN "$rootPart" | tr -d '[:space:]')
    echo ",+," | ${lib.getExe' pkgs.util-linux "sfdisk"} -N"$partNum" --no-reread "$bootDevice"
    ${lib.getExe' pkgs.parted "partprobe"}
    ${lib.getExe' pkgs.e2fsprogs "resize2fs"} "$rootPart"
  '';

  # The time zone follows the phone, as on the Pi (tzupdate: by its address).
  time.timeZone = null;
  services.tzupdate.enable = true;
  # Offline (no default route): skipped, not failed (round 13: a failed unit on every boot and
  # every rebuild until the phone first went online).
  systemd.services.tzupdate.serviceConfig.ExecCondition = "${pkgs.bash}/bin/sh -c '${pkgs.iproute2}/bin/ip route show default | ${pkgs.gnugrep}/bin/grep -q .'";
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings.experimental-features = [ "nix-command" "flakes" "auto-allocate-uids" "cgroups" ];
  nix.settings.trusted-users = [ "root" "@wheel" ];
  # NixOS tests in systemd-nspawn containers, at the phone's own speed: it has no KVM (Qualcomm's
  # hypervisor keeps EL2), and its VMs, emulated, miss the test driver's 300 s boot limit. A
  # container test asks for "uid-range" (pid 0 inside the build's sandbox): builds get their own
  # UID ranges and cgroups. Tests that need their own kernel (modules, emulated USB, boot) stay
  # VMs, for the Pi (KVM). Was: nixpkgs' default features.
  nix.settings.auto-allocate-uids = true;
  nix.settings.use-cgroups = true;
  nix.settings.system-features = [ "nixos-test" "benchmark" "big-parallel" "uid-range" ];

  users.mutableUsers = false;
  users.users.izelnakri = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "render" "input" "feedbackd" "dialout" ];
    shell = pkgs.zsh;
    # (password: sos.password, modules/raspberry-pi/passwords.nix; was hashedPasswordFile = "${hash}")
    openssh.authorizedKeys.keys = import ../../modules/ssh-keys.nix;
  };
  # (root's too: passwords.nix; was users.users.root.hashedPasswordFile = "${hash}")

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = true;
  security.polkit.enable = true;

  # The phone's shell: Phosh (touch first, squeekboard's on-screen keyboard, the lock screen).
  # The on-screen keyboard at Phosh's own version (round 13, the first boot on the phone): nixpkgs
  # has Stevia 0.59 with phoc and phosh 0.54, and 0.59 waits for a clipboard protocol phoc 0.54
  # doesn't have (ext_data_control_manager_v1): "Failed to find all Wayland globals, giving up",
  # 48 restarts, and the lock screen's keyboard button did nothing. The three are released together;
  # back to nixpkgs' own once phoc catches up.
  nixpkgs.overlays = [
    (final: prev: {
      stevia = if prev.phoc.version != "0.54.0" || prev.stevia.version != "0.59.0" then prev.stevia else prev.stevia.overrideAttrs (old: {
        version = "0.54.0";
        src = final.fetchFromGitLab {
          domain = "gitlab.gnome.org";
          owner = "World/Phosh";
          repo = "stevia";
          tag = "v0.54.0";
          hash = "sha256-eCM2PSn0sDnL7iDbgt6phQsGmdeBfkVjOkxt42WxyXo=";
        };
        # 0.54 predates the govarnam option nixpkgs' 0.59 recipe turns off ("Unknown option").
        mesonFlags = builtins.filter (f: !(lib.hasPrefix "-Dgovarnam" f)) old.mesonFlags;
      });
      # Stock Phosh again (its number pad first, the keyboard button opening Stevia): the keyboard
      # never showed because of xremap's virtual keyboard (sos.xremap.onlyWithKeyboard), and the one
      # crash was me killing ibus under it. Kept, should the switch crash after all:
#      # The lock screen's password field keeps GTK's Wayland input module (round 13b). Phosh
#      # switches it to "none" while the keyboard is hidden and back on the keyboard button: GTK3's
#      # im-wayland crashed on that switch (Phosh restarted, the lock screen came back without a
#      # keyboard), and without text-input on the field phoc never lifts Stevia above the lock
#      # screen. pkgs/fairphone-fp6/phosh-keep-im.patch.
#      phosh = prev.phosh.overrideAttrs (old: {
#        patches = (old.patches or [ ]) ++ [ ../../pkgs/fairphone-fp6/phosh-keep-im.patch ];
#      });
      # Phosh crashed on a swipe up after an app failed to start or never showed a window: the
      # overview kept a pointer to that app's destroyed card and focused it on the next drag
      # (gtk_widget_grab_focus ← phosh_overview_refresh ← on_drag_state_changed; 2026-12-11 and
      # -13, the whole session with it). Not fixed upstream as of 0.54.0; for upstream.
      phosh = prev.phosh.overrideAttrs (old: {
        # And a timer's wake leaves the screen off (0002; modules/fairphone/sleep.nix, quiet wakes).
        # Was: patches = (old.patches or [ ]) ++ [ ../../pkgs/fairphone-fp6/patches/phosh/0001-overview-dangling-activity.patch ];
        patches = (old.patches or [ ]) ++ [
          ../../pkgs/fairphone-fp6/patches/phosh/0001-overview-dangling-activity.patch
          ../../pkgs/fairphone-fp6/patches/phosh/0002-quiet-resume.patch
        ];
      });
      # The speakerphone button in a call: PipeWire gives the Voice Call verb's earpiece and speaker
      # (one PCM, ../../pkgs/fairphone-fp6/audio.nix) a profile each, and callaudiod switched only
      # ports, so the speaker never came on (2026-12-14). And a headset keeps the defaults: callaudiod
      # made the card's speaker and microphone the defaults whenever they (re)appeared, which took a
      # call off a Bluetooth headset at every profile switch; now only when no other card's device
      # is the default. Both for upstream.
      callaudiod = prev.callaudiod.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ../../pkgs/fairphone-fp6/patches/callaudiod/0001-speaker-voice-profiles.patch
          ../../pkgs/fairphone-fp6/patches/callaudiod/0002-keep-other-card-default.patch
        ];
      });
    })
  ];
  # No ibus (nixpkgs' Phosh module turns it on, "else stevia doesn't work in text fields"): its
  # Wayland front end takes the compositor's one input-method slot, which is Stevia's, and GTK then
  # talks to ibus, not Wayland text-input, so the keyboard never shows (round 13b). postmarketOS
  # runs Phosh without it. GTK's own Wayland module (text-input-v3) is what Stevia answers.
  i18n.inputMethod.enable = lib.mkForce false;

  services.desktopManager.phosh = {
    enable = true;
    user = "izelnakri";
    group = "users";
  };
  # Android apps: Waydroid (the kernel has binder and binderfs: pkgs/fairphone-fp6/kernel.config).
  virtualisation.waydroid.enable = true;

  # (SSH over the USB cable, awake while a computer holds it: modules/fairphone/usb-net.nix)

  # Plugged in (a charger, the Pi's cable): no automatic suspend; on battery, as usual. Round 13:
  # idle, the phone suspended twice in the night and its USB network (SSH, `make fp6-deploy`)
  # went with it. (gnome-settings-daemon's power plugin, which Phosh runs.)
  # Suspend as s2idle, not the kernel's default "deep": deep doesn't sleep on this phone, the
  # firmware's system suspend comes straight back (CPUs off and on within 1 ms, 1.5 s for a 30 s
  # rtcwake; 2026-12-13), so every idle suspend left it awake. s2idle sleeps the whole time and
  # wakes on its alarm: 93 mA asleep (122 s, charge counter, no USB) against 641 awake with the
  # screen on. (The SoC still doesn't reach its deepest state, CXSD: ROADMAP row 10.)
  systemd.sleep.settings.Sleep.MemorySleepMode = "s2idle";
  programs.dconf.profiles.user.databases = [{
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-ac-type = "nothing";
    # Ask for the SIM's PIN (gnome-settings-daemon's wwan plugin, which Phosh runs): off by
    # default, where GNOME's Settings app turns it on; without it a locked SIM just stayed locked,
    # no prompt (2026-12-13).
    settings."org/gnome/settings-daemon/plugins/wwan".unlock-sim = true;
    # Phosh's overview key (empty here): the two-finger swipe back from Waydroid or the dashboard
    # types it (modules/fairphone/gestures.nix). Round 13b.
    settings."org/gnome/shell/keybindings".toggle-overview = [ "<Super>s" ];
  }];

  # The power button is Phosh's: a short press blanks or wakes the screen. Round 13: Phosh didn't
  # start (no GPU firmware), so systemd's default took the key: every press to wake the screen
  # powered the phone off. Without Phosh, a short press now does nothing; holding it still powers off.
  services.logind.settings.Login = {
    HandlePowerKey = "ignore";
    HandlePowerKeyLongPress = "poweroff";
  };

  services.openssh = {
    enable = true;
    settings.PermitRootLogin = "no";
  };

  environment.systemPackages = with pkgs; [
    git vim htop fastfetch usbutils pciutils
    wl-clipboard # wl-copy / wl-paste: the clipboard from a terminal (Waydroid carries its own)
    # The everyday apps: GNOME's adaptive ones (they fit a phone screen under Phosh), all prebuilt
    # on cache.nixos.org (round 13: nothing here may take long to build on the Pi).
    epiphany          # Web (GNOME's browser: touch-friendly, adaptive)
    gnome-console     # a terminal (Stevia's terminal layout: Ctrl, Esc, arrows)
    snapshot          # Camera (libcamera: the front and wide cameras work upstream)
    gnome-maps gnome-clocks gnome-weather gnome-calculator
    gnome-contacts gnome-calendar # (Calls and Chatty find names in Contacts)
    nautilus          # Files
    loupe             # Image Viewer
    amberol           # Music
    gnome-text-editor
  ];

  # (Was: [ "firmware-fairphone-fp6" ]. displaylink: DisplayLinkManager, the dock's screens: dock.nix.)
  # xr-linux-driver: VITURE's SDK inside it (the glasses' head tracking: modules/fairphone/xr.nix).
  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "firmware-fairphone-fp6" "displaylink" "xr-linux-driver" ];

  # The disk, declared like the Pi's (modules/disk.nix): Android's partitions stay as they are
  # (boot, vendor, modem: the boot chain needs them); NixOS takes `userdata`, all of it LUKS2 →
  # btrfs, unlocked in the initrd (phase 2: unl0kr's on-screen keyboard). Off in phase 1: the root
  # is the microSD/USB image above.
  sos.disk = {
    enable = false;
    device = "/dev/disk/by-partlabel/userdata";
    table = false;
    root = { label = "NIXOS_FP6"; cryptLabel = "CRYPT_FP6"; };
  };

  system.stateVersion = "26.05";

  # The Pi and the laptop by name on the fastest link (`sos-route` shows it): the Pi's USB-C
  # gadget when cabled, else its hotspot / Bluetooth / Wi-Fi, else Tailscale (round 15).
  sos.route.peers = {
    # + the cable the other way round (the Pi the USB host, the phone its network: usb-net.nix):
    izels-pi4 = config.sos.route.pi4Links
      ++ [ { route = "usb-phone"; tier = 1; lease = "/var/lib/dnsmasq/dnsmasq.leases"; } ];
    omnibook = [ { route = "wifi"; mdns = "omnibook.local"; } ];
  };
  # The phone's screen from a laptop (Phosh's compositor speaks wayvnc's protocols): `ssh -L
  # 5900:127.0.0.1:5900 izels-fp6-plus`, then a VNC viewer at localhost:5900. No browser variant
  # (that's the Pi's sites.nix).
  sos.vnc = { enable = true; websocketPort = null; preferScreencopy = true; };
}
