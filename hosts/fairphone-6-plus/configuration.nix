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
    # (The first-install card image moved to ./image.nix: fairphone-6-plus-image. Was:
    #   "${modulesPath}/installer/sd-card/sd-image.nix" # the root image (microSD or USB stick))
    ../../modules/fairphone/storage.nix # UFS + microSD: two systems, ~/Storage, daily backups, sos-boot
    ../../modules/fairphone/gestures.nix # two-finger swipes: dashboard ← Phosh → Waydroid
    ../../modules/fairphone/fp6.nix
    ../../modules/android.nix # scrcpy + adb (shared with the Pi)
    ../../modules/disk.nix # sos.disk: phase 2's encrypted userdata, the Pi's declaration
    ../../modules/raspberry-pi/passwords.nix # sos.password: the Pi's one password (login, sudo, lock screen)
    ../../modules/raspberry-pi/tailscale-join.nix # Tailscale, as izels-fp6-plus
    ../../modules/fairphone/sessions.nix # Phosh or Hyprland (sos-session)
    ../../modules/fairphone/modem.nix # mobile data, SMS, calls (rmtfs read-only, ModemManager)
    ../../modules/fairphone/hwcheck.nix # sos-fp6-check: the hardware, on the phone (make fp6-hwtest)
    ../../modules/fairphone/waydroid-gapps.nix # Waydroid's image with Google's apps, fetched once
    # The Pi's, shared (round 13):
    ../../modules/fairphone/home.nix # izelnakri's home: the Pi's (zsh, nvim, herdr, git, scripts...)
    ../../modules/sync.nix # sos.sync: ~/Sync on all your devices (Syncthing, `sos-sync`)
    ../../modules/phone-link.nix # sos.phoneLink: KDE Connect (Valent) with your computers
    ../../modules/printing.nix # sos.printing: any printer, by cable or wirelessly
    ../../modules/raspberry-pi/audio.nix # PipeWire + Bluetooth headsets (A2DP + HFP mic), bt-pair
    ../../modules/raspberry-pi/xremap.nix # sos.xremap: the omnibook's key remaps, for a keyboard on a dock
  ];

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

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.trusted-users = [ "root" "@wheel" ];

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
    })
  ];

  services.desktopManager.phosh = {
    enable = true;
    user = "izelnakri";
    group = "users";
  };
  # Android apps: Waydroid (the kernel has binder and binderfs: pkgs/fairphone-fp6/kernel.config).
  virtualisation.waydroid.enable = true;

  # SSH over the USB cable, as postmarketOS does: the phone is a USB network device (NCM) at
  # 172.16.42.1, the computer gets 172.16.42.2 from it: `ssh izelnakri@172.16.42.1`. The way in
  # when the screen doesn't come up.
  boot.kernelModules = [ "libcomposite" ];
  systemd.services.sos-fp6-usb-net = {
    description = "SSH over the USB cable (NCM gadget, 172.16.42.1)";
    wantedBy = [ "multi-user.target" ];
    after = [ "sys-kernel-config.mount" ];
    path = [ pkgs.coreutils pkgs.iproute2 pkgs.kmod ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      modprobe libcomposite || true
      g=/sys/kernel/config/usb_gadget/sos
      if [ ! -d $g ]; then
        mkdir -p $g/strings/0x409 $g/configs/c.1/strings/0x409 $g/functions/ncm.usb0
        echo 0x1d6b > $g/idVendor; echo 0x0104 > $g/idProduct # (Linux Foundation, multifunction)
        echo Fairphone > $g/strings/0x409/manufacturer
        echo "fairphone-6-plus (NixOS)" > $g/strings/0x409/product
        echo NCM > $g/configs/c.1/strings/0x409/configuration
        # The same MAC addresses every boot (round 13: random ones each boot, and the computer's old
        # lease held the one address: "no address available").
        echo 02:f6:00:00:00:01 > $g/functions/ncm.usb0/dev_addr  # the phone's side
        echo 02:f6:00:00:00:02 > $g/functions/ncm.usb0/host_addr # the computer's side
        ln -s $g/functions/ncm.usb0 $g/configs/c.1/
      fi
      udc=$(ls /sys/class/udc | head -1)
      [ -n "$udc" ] || { echo "no USB device controller (the port is a host now?)"; exit 0; }
      echo "$udc" > $g/UDC || true
      dev=$(cat $g/functions/ncm.usb0/ifname)
      ip link set "$dev" up
      ip addr replace 172.16.42.1/24 dev "$dev"
    '';
  };
  # Awake while a computer holds the cable's data link (the gadget "configured"): deploys, SSH and
  # fastboot work without waking the phone by hand (round 13: it slept on battery mid-session;
  # the Pi's USB-A port doesn't charge it, so it counted as on battery). Unplugged, or on a
  # plain charger, it suspends as always.
  systemd.services.sos-fp6-awake-on-usb = {
    description = "No suspend while a computer is connected over USB";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils pkgs.systemd ];
    serviceConfig.Restart = "always";
    script = ''
      held=""
      while :; do
        state=$(cat /sys/class/udc/*/state 2>/dev/null | head -1)
        if [ "$state" = configured ] && [ -z "$held" ]; then
          systemd-inhibit --what=sleep:idle --who="USB link" --why="a computer is connected" sleep infinity &
          held=$!; echo "a computer is connected: staying awake"
        elif [ "$state" != configured ] && [ -n "$held" ]; then
          kill "$held" 2>/dev/null; held=""; echo "the computer is gone: suspend allowed again"
        fi
        sleep 5
      done
    '';
  };
  services.dnsmasq = {
    enable = true;
    resolveLocalQueries = false;
    settings = {
      interface = "usb0";
      bind-dynamic = true;
      # The computer gets .2; a second one (another cable, a stale lease) up to .9.
      # Was: [ "172.16.42.2,172.16.42.2,255.255.255.0,1h" ]
      dhcp-range = [ "172.16.42.2,172.16.42.9,255.255.255.0,1h" ];
      dhcp-host = [ "02:f6:00:00:00:02,172.16.42.2" ];
      dhcp-authoritative = true; # (a lease from a previous boot doesn't block a new one)
      dhcp-option = [ "3" "6" ]; # (no gateway or DNS: the computer keeps its own internet)
      port = 0; # (DHCP only)
    };
  };
  networking.networkmanager.unmanaged = [ "usb0" ];
  networking.firewall.interfaces.usb0.allowedUDPPorts = [ 67 ];

  # Plugged in (a charger, the Pi's cable): no automatic suspend; on battery, as usual. Round 13:
  # idle, the phone suspended twice in the night and its USB network (SSH, `make fp6-deploy`)
  # went with it. (gnome-settings-daemon's power plugin, which Phosh runs.)
  programs.dconf.profiles.user.databases = [{
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-ac-type = "nothing";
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

  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "firmware-fairphone-fp6" ];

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
}
