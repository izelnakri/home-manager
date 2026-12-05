{ pkgs, config, lib, inputs, ... }:
{
  imports = [
    ../../modules/raspberry-pi/firmware.nix
    ../../modules/raspberry-pi/rootfs.nix # fileSystems."/": pi4.rootFs = "ext4" | "btrfs"
    ../../modules/raspberry-pi/encryption.nix # pi4.encryption: the whole disk LUKS2, its own unlock system
    ../../modules/disk.nix # sos.disk: the disk layout (disko); the encrypted one sets it
    ../../modules/raspberry-pi/bt-autopair.nix # sos.bluetooth.autoPair
    ../../modules/raspberry-pi/displaylink.nix # sos.displaylink.enable
    ../../modules/raspberry-pi/streaming.nix # sos.streaming.{sunshine,moonlight}.enable
    ../../modules/raspberry-pi/audio.nix # PipeWire + Bluetooth headsets (A2DP + HFP mic)
    ../../modules/raspberry-pi/xr-glasses.nix # sos.xrGlasses: VITURE One display + head tracking
    ../../modules/raspberry-pi/bt-access.nix # sos.bluetooth.access: phone pairing, serial console, SSH over Bluetooth
    ../../modules/raspberry-pi/usb-access.nix # sos.usb.access: SSH + serial console over the USB-C cable
    ../../modules/sos-route.nix # sos.route: peer names on their fastest link (`sos-route`)
    ../../modules/sos-share.nix # sos.share: keyboard + mouse and audio with the Omnibook (`sos-share`)
    ../../modules/printing.nix # sos.printing: any printer, by cable or wirelessly
    ../../modules/phone-link.nix # sos.phoneLink: KDE Connect with your phone (Valent)
    ../../modules/sync.nix # sos.sync: ~/Sync on all your devices (Syncthing, `sos-sync`)
    ../../modules/raspberry-pi/bt-keepalive.nix # Bluetooth always on: powers it on, restarts a hung chip
    ../../modules/raspberry-pi/vnc.nix # sos.vnc: the Hyprland desktop over VNC (localhost, via SSH)
    ../../modules/raspberry-pi/desktop-session.nix # sos.desktop.alwaysOn: boot into a locked Hyprland
    ../../modules/raspberry-pi/gnome.nix # sos.gnome.enable: GNOME as a second boot menu entry
    ../../modules/raspberry-pi/stardust.nix # sos.stardust.enable: Stardust XR, the 3D desktop (xr-stardust)
    ../../modules/raspberry-pi/boot-menu.nix # pi4.bootMenu.enable: the boot menu on every screen, DisplayLink too
    # (No CPU throttling module: the firmware already throttles from 80-85 °C under mainline too;
    # measured 1.1-1.2 GHz real at 84-85 °C while the kernel shows 1800 MHz. A kernel trip at 80 °C
    # would only lower the hot clock further. Faster builds when hot: a heatsink + fan.)
    ../../modules/raspberry-pi/passwords.nix # sos.password: the one password (login, sudo, root, disk, ...)
    ../../modules/raspberry-pi/mhs-screen.nix # pi4.screen: MHS SPI screen + sos-dashboard dashboard
    ../../modules/raspberry-pi/tailscale-join.nix # Tailscale, joining by itself with a key from pi4-flash
    ../../modules/raspberry-pi/remote.nix # sos-hotspot, sos-links, mosh, tailnet dev servers
    ../../modules/raspberry-pi/xremap.nix # sos.xremap: the omnibook's key remaps (CapsLock = Esc/Ctrl, ...)
    ../../modules/android.nix # scrcpy + adb: mirror/control a USB-connected phone or Quest
    ../../modules/raspberry-pi/dashboard-web.nix # the dashboard in any browser: http://izels-pi4:8090/
    ../../modules/raspberry-pi/sites.nix # http://izels-pi4, dashboard./desktop./shell./stream.izels-pi4
  ];

  disabledModules = [
    "${inputs.nixos-hardware}/raspberry-pi/common/firmware.nix"
  ];

  nix.settings = {
    experimental-features = lib.mkDefault [ "nix-command" "flakes" ]; # (26.11: a list; repl-flake: built in since Nix 2.19, now an unknown feature)
    # One build at a time on all 4 cores: 4 compilers, what the memory cap below fits (GCC 16 on
    # Hyprland: 0.3-1.5 GB each). "auto" x 0 (all cores) allowed 16 and froze the Pi; 2 x 2 left
    # half the CPU idle on the big builds (Hyprland, the kernel, Sunshine) that take the time.
    # Downloads from the cache are unaffected.
    # max-jobs = lib.mkDefault "auto";
    # cores = lib.mkDefault 0;
    # max-jobs = lib.mkDefault 2; cores = lib.mkDefault 2;
    max-jobs = lib.mkDefault 1;
    cores = lib.mkDefault 4;
    trusted-users = [ "root" "@wheel" ];
  };

  # Running out of memory must cost one program, never the whole Pi: 8 GB and no swap froze it
  # solid (several test VMs + builds at once; no OOM kill came, the kernel thrashed instead).
  # zram: compressed swap in RAM (zstd, ~3x), room for spikes without touching the SD card.
  # systemd-oomd: under sustained memory pressure it stops the heaviest unit (a build, a VM, a
  # browser) while the desktop and SSH still respond. `oomctl` shows what it watches.
  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };
  systemd.oomd = {
    enableRootSlice = true;
    enableSystemSlice = true;
    enableUserSlices = true;
  };
  # oomd didn't save it either: a whole-system Hyprland build thrashed for hours just under its
  # pressure limit (journald "Under memory pressure" until the Pi froze). Hard limits instead:
  # every build and test VM runs in nix-daemon's cgroup. Past MemoryHigh it is slowed down and
  # reclaimed; past MemoryMax the kernel kills a build process (that build fails, `nix build` again
  # resumes), and the desktop and SSH always keep over a quarter of RAM (+ zram).
  systemd.services.nix-daemon.serviceConfig = {
    MemoryHigh = "65%"; # of RAM: ~5 GB on this 8 GB Pi, and right on any other machine
    MemoryMax = "72%"; # ~5.5 GB here (pi4-host's test VM alone has 4 GB)
  };
  # And if the Pi hangs anyway (a kernel lockup, a stuck driver): the hardware watchdog reboots it
  # after a minute without systemd's heartbeat, instead of waiting for a power cycle.
  systemd.settings.Manager.RuntimeWatchdogSec = "60s";

  nixpkgs.config = {
    allowUnsupportedSystem = true;
    allowUnfree = true;
  };

  # ext4, not btrfs: nixpkgs builds btrfs images with mkfs.btrfs, which reads file owners
  # past fakeroot, so the image's /, /var and /nix/store were owned by uid 1000. systemd and
  # NetworkManager reject that (no tmpfiles, no Wi-Fi plugin, broken logins/Hyprland). The
  # ext4 builder (standard NixOS SD image path) produces root-owned files.
  # (fileSystems."/" now comes from modules/raspberry-pi/rootfs.nix; ext4 by default.
  #  btrfs works again via a fixed builder: izels-pi4-image-btrfs / pi4.rootFs = "btrfs".)
  # fileSystems."/" = {
  #   device = "/dev/disk/by-label/NIXOS_SD";
  #   fsType = "ext4";
  #   options = [ "noatime" ];
  # };
  # fileSystems."/" = {
  #   device = "/dev/disk/by-label/NIXOS_SD";
  #   fsType = "btrfs";
  #   options = [
  #     "compress=zstd"
  #     "noatime"
  #   ];
  # };

  # Without a declared layout (sos.disk: the encrypted one, which has its own /boot).
  fileSystems."/boot" = lib.mkIf (!(config.sos.disk.enable or false)) {
    # device = "/dev/disk/by-label/FIRMWARE";
    device = "/dev/disk/by-label/${config.pi4.diskLabels.firmware}"; # FIRMWARE (SD) or FIRMWAREUSB
    fsType = "vfat";
    options = [ "umask=0077" ];
  };

  # boot.initrd.supportedFilesystems = [ "btrfs" ];
  # boot.supportedFilesystems = [ "btrfs" ];

  nixpkgs.overlays = lib.optionals (config.nixpkgs.buildPlatform.system != config.nixpkgs.hostPlatform.system) [
    # Cross builds only (izels-pi4-cross and the images, from x86). Built on the Pi
    # itself (nixosConfigurations.izels-pi4), p11-kit comes from the binary cache as is: this
    # override would make the Pi rebuild everything that depends on it from source.
    # Was only in modules/build-raspberry-pi-image.nix; here so nixinate deploys share the
    # image's (cross-built, already in the store) closure instead of rebuilding from p11-kit up.
    # It also hits the build machine's native p11-kit (buildPackages). Scoping it to the cross
    # build only (`if super.stdenv.hostPlatform == super.stdenv.buildPlatform then super.p11-kit
    # else ...`) would be cleaner, but changes the hash of every native tool built against it:
    # a dry-run showed 547 rebuilds (295 aarch64: glib, bluez, gstreamer...). Kept as is.
    (final: super: {
      p11-kit = super.p11-kit.overrideAttrs (_: { doCheck = false; doInstallCheck = false; });
    })
  ] ++ [
    inputs.hyprland.overlays.hyprland-packages
    inputs.hyprland.overlays.hyprland-extras

    (final: prev: {
      xdg-desktop-portal-hyprland =
        prev.xdg-desktop-portal-hyprland.overrideAttrs (old: {
          buildInputs = (old.buildInputs or []) ++ [
            final.expat
          ];

          preConfigure = (old.preConfigure or "") + ''
            export PKG_CONFIG_PATH_aarch64_unknown_linux_gnu="\
            ${final.buildPackages.hyprwayland-scanner}/lib/pkgconfig\
            ''${PKG_CONFIG_PATH_aarch64_unknown_linux_gnu:+:$PKG_CONFIG_PATH_aarch64_unknown_linux_gnu}"
          '';
        });
        # Cross: its CMake asks pkg-config for wayland-scanner's pkgdatadir (wayland.xml), which
        # only the build-platform copy provides ("Couldn't load proto"). Make it visible.
        # (26.05 also needed unstable's hyprlock 0.9.7 for Hyprland 0.57's hyprutils, and GCC 16 like
        # its overlay's hyprlang/hyprgraphics; 26.11's hyprlock is both:)
        # hyprlock = (prev.hyprlock.override { gcc15Stdenv = final.hyprland.stdenv; }).overrideAttrs (old: {
        #   inherit (final.unstable.hyprlock) version src;
        hyprlock = prev.hyprlock.overrideAttrs (old: {
          # hyprutils: stock nixpkgs gets it through hyprlang/hyprgraphics; Hyprland's overlay versions
          # don't pass it on ("No package 'hyprutils' found").
          buildInputs = (old.buildInputs or []) ++ [ final.wayland-scanner final.expat final.hyprutils ];
        });
        hyprland = prev.hyprland.overrideAttrs (old: {
          buildInputs =
            (builtins.filter
              (dep: final.lib.getName dep != "wayland-protocols")
              (old.buildInputs or []))
            ++ [
              final.unstable.wayland-protocols
              final.expat
            ];
        });
    })
  ];

  hardware.graphics.enable = true;

  # DisplayLink (modules/raspberry-pi/displaylink.nix): plug the adapter in any time, its screen
  # joins the desktop (evdi card from boot, DisplayLinkManager started by udev). On by default
  # since its one-time build (kernel dev + evdi) is cached. The driver zip (displaylink-630.zip,
  # Synaptics EULA) must be in the store of the machine that builds the image.
  sos.displaylink.enable = lib.mkDefault true;
  # The card runs the btrfs image (izels-pi4-image-full, `make pi4-flash ROOTFS=btrfs-full`), so
  # deploys (`make pi4-deploy`) build for a btrfs root too. izels-pi4-image-ext4 stays ext4 (flake.nix).
  pi4.rootFs = "btrfs";

  # MHS 3.5" SPI screen on the GPIO header, showing the sos-dashboard dashboard (starts when the
  # panel appears; harmless without one). Other MHS boards: pi4.screen.model.
  pi4.screen.enable = true;
  pi4.screen.rotate = 270; # landscape, flipped: the Pi stands with its power cable on top
  sos.xrGlasses.enable = true; # small: prebuilt XRLinuxDriver, see modules/raspberry-pi/xr-glasses.nix
  # Sunshine host + moonlight-embedded client, Tailscale-only (modules/raspberry-pi/streaming.nix).
  # Off in the default images (large cross build; software encoding on the Pi 4). On in
  # izels-pi4-image-full.
  sos.streaming.sunshine.enable = lib.mkDefault false;
  sos.streaming.moonlight.enable = lib.mkDefault false;

  programs.hyprland = {
    enable = true;
    withUWSM = false;
    package = pkgs.hyprland;
    portalPackage = pkgs.xdg-desktop-portal-hyprland;
  };

  xdg.portal = {
    enable = true;
    extraPortals = [
      pkgs.xdg-desktop-portal-gtk
    ];
  };

  # Log in on the HDMI console (tty1) and Hyprland starts. Not `exec`: if Hyprland exits
  # or crashes you drop back into this shell instead of a login loop. Ctrl+Alt+F2 = plain
  # console. (greetd/tuigreet would be nicer, but they're Rust: cross-building them pulls a
  # whole cross rustc + cups/ghostscript/ffmpeg chain, ~200 extra derivations.)
  # Config: ~/.config/hypr/hyprland.lua if you made one, else /etc/hypr/hyprland.lua
  # (static/.config/hypr/hyprland.conf adapted for the Pi: hosts/izels-pi4/files/).
  # start-hyprland is Hyprland's watchdog launcher (plain `Hyprland` warns about it).
  programs.zsh.loginShellInit = ''
    if [ "$(tty)" = /dev/tty1 ] && [ -z "$WAYLAND_DISPLAY" ] && [ -z "$NO_HYPRLAND" ]; then
      ${lib.optionalString config.sos.desktop.alwaysOn ''
        # Auto-logged-in: Ctrl+C/Ctrl+Z/Ctrl+\ on the text console must not stop this script
        # and leave a shell (see the end of this block). The keys send no signals on tty1 now
        # (zsh can't trap TSTP); agetty resets the terminal for the next login.
        stty -isig 2>/dev/null; trap exit INT QUIT
      ''}
      hyprcfg=~/.config/hypr/hyprland.lua
      [ -f "$hyprcfg" ] || hyprcfg=/etc/hypr/hyprland.lua
      # Pi 4 has two DRM cards: v3d (render-only, no outputs) and vc4 (HDMI). Hyprland may
      # grab v3d and fail with "can't open drm", so point it at the card with connectors.
      # Pi 4: card0 = v3d (render-only), card1 = vc4 (HDMI), evdi = DisplayLink. List every card
      # that has connectors (vc4 first = primary), skipping v3d.
      cards=""
      for c in /sys/class/drm/card[0-9]; do
        if ls -d "$c"/"''${c##*/}"-* >/dev/null 2>&1; then
          cards="''${cards:+$cards:}/dev/dri/''${c##*/}"
        fi
      done
      [ -n "$cards" ] && export AQ_DRM_DEVICES="$cards"
      echo "Starting Hyprland on ''${AQ_DRM_DEVICES:-?} with $hyprcfg (log: ~/.hyprland.log; NO_HYPRLAND=1 skips)"
      start-hyprland -- --config "$hyprcfg" >~/.hyprland.log 2>&1
      echo "Hyprland exited ($?). Last lines of ~/.hyprland.log:"; tail -n 15 ~/.hyprland.log
      ${lib.optionalString config.sos.desktop.alwaysOn ''
        # tty1 logged in by itself (sos.desktop.alwaysOn): never leave that shell behind, or
        # Hyprland dying while locked would hand out an unlocked console. Log out instead:
        # getty logs in again and Hyprland comes back locked. (Ctrl+Alt+F2: normal login.)
        echo "Logging out in 10 s; tty1 starts a new locked session."; sleep 10; exit
      ''}
    fi
  '';
  # Lua: Hyprland 0.57's native config format, ported from static/.config/hypr/hyprland.lua
  # (the laptop runs it without config errors; the legacy .conf port showed an error overlay).
  environment.etc."hypr/hyprland.lua".source = ./files/hyprland.lua;
  # (the legacy hyprland.conf port was removed: 0.57 parses configs as Lua, "#" comments fail)
  # services.greetd = {
  #   enable = true;
  #   settings.default_session = {
  #     command = "${pkgs.tuigreet}/bin/tuigreet --time --remember --asterisks --cmd Hyprland";
  #     user = "greeter";
  #   };
  # };
  # ~/.zshrc (which also keeps zsh's new-user menu away) comes from Home Manager: home/pi4.nix.
  # systemd.tmpfiles.rules = [
  #   "f /home/izelnakri/.zshrc 0644 izelnakri users - # yours to edit; created on first boot"
  # ];
  environment.pathsToLink = [ "/share/zsh" ]; # completions for Home Manager's zsh

  hardware.raspberry-pi = {
    firmware = {
      enable = true;
      path = "/boot";

      uboot = {
        enable = true;
        package = pkgs.ubootRaspberryPiAarch64.override {
          extraConfig = ''
            CONFIG_BOOTSTD=y
            CONFIG_BOOTSTD_FULL=y
            CONFIG_BOOTSTD_DEFAULTS=y
            CONFIG_BOOTSTD_BOOTCOMMAND=y
            CONFIG_BOOTMETH_EXTLINUX=y
            CONFIG_CMD_BOOTDEV=y
            CONFIG_CMD_BOOTFLOW=y
            CONFIG_CMD_BOOTFLOW_FULL=y
            CONFIG_CMD_BOOTMETH=y
            CONFIG_CMD_BOOTSTD=y
            # Must be explicit: with CMD_BOOTFLOW_FULL, plain "bootflow scan" only
            # *lists* bootflows and drops to the U-Boot> prompt (found in QEMU,
            # `make pi4-vm-test`). Kconfig would default to "-lb", but buildUBoot
            # appends extraConfig after the defconfig already set "bootflow scan".
            CONFIG_BOOTCOMMAND="bootflow scan -lb"
            # CONFIG_BOOTMETH_EFI_BOOTMGR is not set
            # CONFIG_BOOTMETH_EFILOADER is not set
          '';
        };
      };
    };

    # U-Boot hands Linux the *mainline* DTB (FDTDIR, see boot.loader below), so
    # firmware-applied overlays never reach the kernel. vc4-kms-v3d was also written
    # for the downstream DT/rpi kernel; with mainline 7.x it was the likely cause of
    # HDMI going black once vc4 took over from the firmware framebuffer. Mainline's
    # bcm2711-rpi-4-b.dtb already enables vc4/hdmi/v3d.
    configtxt.deviceTreeOverlays.all = lib.mkForce [ ];
    # configtxt.deviceTreeOverlays.all = lib.mkForce [
    #   { vc4-kms-v3d.noaudio = true; }
    # ];
  };

  boot = {
    # Mainline kernel (already cross-built in the store). Set here instead of the
    # image module so the image and nixinate deploys run the same kernel; without
    # it nixos-hardware would mkDefault the rpi vendor kernel on first deploy.
    kernelPackages = lib.mkForce pkgs.linuxPackages_latest; # mkForce: sd-image *-new-kernel also sets it

    loader = {
      # The boot menu: U-Boot lists the newest generation ("NixOS - Default") and the older ones,
      # each also as "-gnome" (modules/raspberry-pi/gnome.nix), on HDMI and the serial console;
      # pick one with the number keys + Enter on a USB keyboard, or it boots the newest after 5 s.
      # (Not on DisplayLink screens: they only work once Linux runs; Linux shows the same menu
      # there right after, modules/raspberry-pi/boot-menu.nix. README "Boot menu".)
      timeout = 5;
      grub.enable = false;
      generic-extlinux-compatible = {
        enable = true;
        # true => extlinux.conf gets FDTDIR, U-Boot loads the kernel's own (mainline)
        # bcm2711-rpi-4-b.dtb: kernel and DT always match. (firmware.nix defaults it
        # to false to keep config.txt overlays, which only suits the vendor kernel.)
        useGenerationDeviceTree = true;
        configurationLimit = 10; # FAT partition is 512M; ~45M per generation
      };
    };
  };

  environment.systemPackages = with pkgs; [
    # `sos-wifi`: join a network from any text console, also the Bluetooth serial one (nmtui
    # needs a real terminal): lists networks numbered, pick one, type its password. Known
    # networks (the default profile too) stay and keep connecting on their own.
    (writeShellScriptBin "sos-wifi" ''
      export PATH=${lib.makeBinPath [ networkmanager iw iproute2 gawk coreutils ]}:$PATH
      # The current link (what streaming gets) and the Pi's name on that network.
      now() {
        d=$(nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" { print $1; exit }')
        l=$(iw dev "$d" link 2>/dev/null | awk '/SSID:/ { sub(/^[ \t]*SSID: /, ""); n = $0 } /freq:/ { f = int($2) }
          /signal:/ { s = $2 } /tx bitrate:/ { r = int($3) }
          END { if (f) printf "\"%s\", %s GHz ch %d, %d Mbit/s, signal %s dBm", n, (f >= 5000 ? "5" : "2.4"), (f >= 5000 ? (f - 5000) / 5 : (f - 2407) / 5), r, s }')
        a=$(ip -4 -o addr show "$d" 2>/dev/null | awk '{ sub("/.*", "", $4); print $4; exit }')
        if [ -z "$l" ]; then echo "now: no Wi-Fi"; return; fi
        echo "now: $l"
        echo "the Pi there: $(hostname).local (= $a; SSH keys), or Tailscale's $(hostname) (direct on it)"
      }
      nmcli dev wifi rescan 2>/dev/null; sleep 3
      mapfile -t nets < <(nmcli -t -f IN-USE,SIGNAL,FREQ,SECURITY,SSID dev wifi list | awk -F: '$5 != "" && !seen[$5]++' | sort -t: -k2 -nr)
      [ ''${#nets[@]} -gt 0 ] || { echo "no networks found"; exit 1; }
      i=1
      for n in "''${nets[@]}"; do
        IFS=: read -r use sig freq sec ssid <<<"$n"
        band=2.4; [ "''${freq%% *}" -ge 5000 ] && band=5
        mark=""; [ "$use" = "*" ] && mark="   <- now"
        printf '%2d) %-32s %3s%%  %-3s GHz  %s%s\n' "$i" "$ssid" "$sig" "$band" "''${sec:-open}" "$mark"
        i=$((i + 1))
      done
      now
      read -rp "Network number (Enter: cancel): " n
      [ -n "$n" ] || exit 0
      ssid=$(cut -d: -f5- <<<"''${nets[$((n - 1))]}")
      nmcli --ask dev wifi connect "$ssid" && echo "connected; remembered for next time" && sleep 2 && now
    '')
    alacritty # terminal (as on the omnibook; runs herdr: home/pi4.nix). Was foot (lighter).
    # foot # terminal (Wayland-native, light: good fit for the Pi 4 GPU)
    tmux
    bluez # bluetoothctl
    iw # `iw reg get`: the Wi-Fi country (wifi-country)
    libarchive
    gnumake
    vim
    git
    bat
    htop
    fastfetch
    zsh
  ];

  # The time zone of wherever the Pi is (it travels): tzupdate asks a geolocation service for the
  # internet address's zone, each time a network comes up and hourly. Through a VPN or a
  # Tailscale exit node it sees that place instead; `sudo timedatectl set-timezone Europe/Istanbul`
  # overrides it until the next network change. (The time itself: timesyncd, NTP.)
  # time.timeZone = "Europe/Madrid";
  services.tzupdate.enable = true;
  # Not at boot (NixOS's default waits for network-online.target, i.e. boot would wait for a
  # network: tests/pi4-host.nix); a new network starts it instead, and the hourly timer.
  systemd.services.tzupdate = {
    wantedBy = lib.mkForce [ ];
    wants = lib.mkForce [ ];
    after = lib.mkForce [ ];
    serviceConfig.SuccessExitStatus = 1; # offline: not a failed unit, the next network retries
  };
  networking.networkmanager.dispatcherScripts = [ {
    type = "basic";
    source = pkgs.writeShellScript "tzupdate-on-network" ''
      if [ "$2" = up ]; then ${pkgs.systemd}/bin/systemctl start --no-block tzupdate.service; fi
    '';
  } ];
  # The Wi-Fi rules (channels, power; a 5 GHz hotspot needs them) of the country of that time
  # zone (the system's zone.tab: Europe/Istanbul is TR): at boot, and whenever the zone changes.
  systemd.services.wifi-country = {
    description = "Wi-Fi country of the time zone";
    wantedBy = [ "multi-user.target" ];
    before = [ "NetworkManager.service" ]; # the hotspot starts under the right rules
    path = with pkgs; [ iw kmod gawk coreutils ];
    serviceConfig.Type = "oneshot";
    script = ''
      # (A fresh system has no zone yet: no /etc/localtime.)
      zone=$(readlink /etc/localtime || true); zone=''${zone#*zoneinfo/}
      cc=""
      [ -z "$zone" ] || cc=$(awk -v z="$zone" '!/^#/ && $3 == z { print $1; exit }' /etc/zoneinfo/zone.tab)
      if [ -z "$cc" ]; then echo "no country for time zone \"$zone\" (none yet, or UTC): keeping the Wi-Fi rules"; exit 0; fi
      modprobe cfg80211
      # Only a real change: this runs on every change in /etc (below), and setting the country
      # makes the Wi-Fi recheck its channels.
      now=$(iw reg get | awk '/^global/ { g = 1; next } g && /^country/ { print substr($2, 1, 2); exit }')
      if [ "$now" = "$cc" ]; then exit 0; fi
      iw reg set "$cc" && echo "Wi-Fi country: $cc"
    '';
  };
  # /etc, not /etc/localtime: that is a symlink, and the watch follows it to the zone file, which
  # a new zone never touches (timedatectl replaces the link; only the first zone was seen).
  systemd.paths.wifi-country = {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = "/etc";
    # pathConfig.PathChanged = "/etc/localtime";
  };
  i18n.defaultLocale = "en_US.UTF-8";

  users.users.izelnakri = {
    isNormalUser = true;
    # networkmanager: polkit lets this group manage connections, so nmtui/nmcli work without
    # sudo (on the Pi nmtui needed sudo).
    extraGroups = [ "wheel" "networkmanager" ]; # wheel: full root via sudo
    # The password: sos.password (modules/raspberry-pi/passwords.nix), hashed at build time.
    # (Not initialPassword: hashed at runtime on first boot by the cross-built activation, it gave
    # "Incorrect password" on the real Pi.) Was:
    # hashedPassword = "$6$Pi4nasSaltFixed1$cNl/40c57yX6T.sRmrTRYb/CNtsZxkwMzRb0viidPoYmLsK10iDk1xOZTYKjkYfDAvUVvK6htONWN.1VVYIGt1";
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = [
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDP2YFXzWEAwbYvefJzHNw1yu6Z0ZgiBCBFA1pJQ5ajrK18auaOlvCZ6Jqvn/91/Erl6qxc2bHKYNfHPa8YL0U07dZYvEKZ4pqxcpC1aLX29vVTuBQL/e8JenpKtLm6E+/e6x8NKoTb1teADsY/0thZBZSpTWt5q+GeTAkOVYtIFqew5Q7V0pwk+liV6FGHv7XOiGwtG06+KrD1hOwBJIlsMBOPoeye88aKDYnZ864xDCzrOjBALeRCnfXc8RIvCzbMKL78kdsbiowQyPZrc6zPXK1xx0KUNSAeNY6u5U0C6SFf7VikPkNaW7q/YjbbxwSA9ejvAaPcl2TOZnVIh8XaBwCP6jxW9EFljCqwIgjnnk4xE0vIITgZtwff+lTJQ12SqMXBwlD4CpLTo2G9ecUbXgJ6hjt8hsrYyhP+JiGXV45bMOmAVDRcICcCLMfFQQp96RjRGIylXhpUJxjt4AA1K4Op0v5ugxCry5b4mkc7VNMQl1cRCCkj9WE1wCk/qrs= izelnakri@x1-carbon"
      # omnibook (this laptop): key auth for `make pi4-deploy` / `make run-pi4 ARGS=--ssh ...`
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJwZQqINIghrteWbhRl9RtHimKF27o24AuJAbEnAuMgf contact@izelnakri.com"
    ];
  };

  # Root: the same password (modules/raspberry-pi/passwords.nix). Was:
  # users.users.root.hashedPassword = lib.mkForce config.users.users.izelnakri.hashedPassword;
  # users.users.root.initialHashedPassword = lib.mkForce null;

  # Console login said "System error" right after a correct password (VM and real Pi):
  #   pam_lastlog2(login:session): Cannot create/open database (/var/lib/lastlog/lastlog2.db)
  # pam_lastlog2 is a *required* session module, so a missing /var/lib/lastlog kills every
  # login. Last-login bookkeeping isn't worth that; off for console and SSH.
  security.pam.services.login.lastlog.enable = lib.mkForce false;
  security.pam.services.sshd.lastlog.enable = lib.mkForce false;

  programs.zsh.enable = true;
  security.polkit.enable = true;

  # boot.loader.systemd-boot.enable = true;
  # boot.loader.systemd-boot.configurationLimit = 25;
  # No EFI on this U-Boot/extlinux setup:
  # boot.loader.efi.canTouchEfiVariables = true;

  # boot.binfmt.emulatedSystems = [ "x86_64-linux" ];
  # boot.kernelParams = [
  #   "console=tty0"
  # ];
  # The *last* console= becomes /dev/console (where systemd prints its status), so
  # the HDMI tty must come last. "serial0" only exists when the Pi firmware rewrites
  # cmdline.txt, which never happens under U-Boot, so it was a dead entry.
  # loglevel=7 already comes from sd-image-aarch64.nix (boot.consoleLogLevel).
  # mkForce: sd-image-aarch64.nix adds console=ttyS0 + console=ttyAMA0. On the Pi 4, ttyAMA0
  # is the PL011 UART wired to the Bluetooth chip; a kernel console + serial getty on it broke
  # Bluetooth ("hci0: command tx timeout ... Failed to set baudrate"). Everything else that
  # ended up in APPEND is kept explicitly (root=fstab: systemd initrd; loglevel: console log
  # level; lsm: security defaults).
  boot.kernelParams = lib.mkForce [
    "console=ttyS1,115200" # mini-UART on GPIO14/15 (enable_uart=1) for a USB-TTL cable
    "console=tty1" # HDMI, last = /dev/console
    "root=fstab"
    "loglevel=7"
    "lsm=landlock,yama,bpf"
    # If the monitor still blanks when vc4 takes over, force a mode it surely supports:
    # "video=HDMI-A-1:1920x1080@60"
  ];
  # boot.kernelParams = [
  #   "console=tty0"
  #   "console=serial0,115200"
  #   "earlycon"
  #   "ignore_loglevel"
  #   "loglevel=7"
  # ];

  # boot.initrd.verbose = true; # 26.11: scripted stage 1 is gone (this initrd was systemd's already)

  # Wi-Fi via NetworkManager (`nmtui` / `nmcli`). Do NOT force networking.wireless off: the
  # NetworkManager module enables it itself in D-Bus-controlled mode, and that's where its
  # wpa_supplicant comes from ("Failed to D-Bus activate wpa_supplicant service" otherwise).
  # networking.wireless.enable = lib.mkForce false;
  networking.networkmanager.wifi.powersave = false; # brcmfmac power-save drops connections
  # In the VM test NetworkManager listed Wi-Fi devices as "unmanaged", which also matches
  # nmtui refusing them on the Pi. Always manage Wi-Fi explicitly.
  networking.networkmanager.settings."device-wifi-managed" = {
    match-device = "type:wifi";
    managed = 1;
  };
  hardware.wirelessRegulatoryDatabase = true;
  # The country: wifi-country (with the time zone, above), not one fixed here.
  # boot.extraModprobeConfig = "options cfg80211 ieee80211_regdom=ES";

  # Bluetooth (BCM4345C0 on the PL011 UART; the mainline DTB already describes it and the
  # firmware ships in raspberrypi-wireless-firmware). Use `bluetoothctl`.
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };
  # Paired by address (classic BR/EDR, read from the Quest 3's bonds). First time: put the device
  # in pairing mode near the Pi; it pairs + trusts itself, then reconnects on its own afterwards
  # (nudged at most once a minute while it's on and not connected).
  sos.bluetooth.autoPair = [
    "E6:7A:00:00:2C:8E" # "Bluetooth 5.1 Keyboard" (its Quest channel)
    "78:20:2E:0C:40:FC" # "JBL Tune Beam 2" headphones (multipoint: Pi + phone/Quest at once)
  ];
  # Phone → Pi over Bluetooth with no setup: pair within 5 min of boot, then serial console,
  # `mosh izels-pi4` over Bluetooth networking, or the phone as a keyboard.
  sos.bluetooth.access.enable = true;
  # A laptop on the USB-C cable: `mosh izels-pi4` (10.45.0.1), or `screen /dev/ttyACM0` → login.
  sos.usb.access.enable = true;
  # `omnibook` from the Pi on its fastest link too (lan-mouse, audio): found by its DHCP lease on
  # the links the Pi serves, by mDNS on a shared Wi-Fi, else Tailscale.
  sos.route.peers.omnibook = [
    { route = "usb"; tier = 1; lease = "/run/usb-gadget-dhcp/leases"; }
    { route = "hotspot"; lease = "/run/sos-netd/leases /var/lib/NetworkManager/dnsmasq-*.leases"; }
    { route = "bluetooth"; lease = "/run/bt-pan/leases"; }
    { route = "wifi"; mdns = "omnibook.local"; }
  ];
  # Keyboard + mouse both ways, and audio (`sos-share`; pair once: `sos-share pair omnibook`).
  # Its screen is to the left of this one: the pointer crosses over the left edge.
  sos.share = { enable = true; peers.omnibook = "left"; };
  # Print to any printer, Wi-Fi or USB (driverless, or the common free drivers): any app's
  # Print dialog, `lp file.pdf`, settings in `system-config-printer` / GNOME Settings.
  sos.printing.enable = true;
  # The phone as part of this machine: clipboard, notifications, files, touchpad (KDE Connect app).
  sos.phoneLink.enable = true;
  # ~/Sync, the same on all your devices; paused on metered connections (`sos-sync`).
  sos.sync.enable = true;
  # Phone/Quest as screen + keyboard + mouse: AVNC with its SSH tunnel to 127.0.0.1:5900.
  sos.vnc.enable = true;
  # Boot straight into a locked Hyprland (hyprlock), monitor or not: remote screens always
  # have a desktop; unlock with your password on HDMI or in AVNC/Moonlight.
  sos.desktop.alwaysOn = true;
  # The boot menu again on every screen (DisplayLink too), before the desktop: generation,
  # Hyprland or GNOME (modules/raspberry-pi/boot-menu.nix). From SSH: pi4-boot.
  pi4.bootMenu.enable = true;

  # BitBox02 hardware wallet bridge (web wallets talk to it on localhost:8178); it only runs
  # while a BitBox02 is plugged in.
  services.bitbox-bridge.enable = true;

  # Writes a hardware/network report to the FAT partition 2 min after boot, so it can be read
  # from the laptop's SD reader (no second screen or typing needed): /boot/pi4-diagnostics.txt
  systemd.timers.pi4-diagnostics = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = [ "2min" "10min" ]; # again at 10 min: late devices, the pairing window
  };
  systemd.services.pi4-diagnostics = {
    description = "Write boot diagnostics to /boot/pi4-diagnostics.txt";
    path = with pkgs; [ coreutils gnugrep gnused gawk findutils procps util-linux iproute2 networkmanager bluez systemd kmod ];
    serviceConfig.Type = "oneshot";
    script = ''
      # NixOS runs unit scripts with `set -e`; a grep without matches must not kill the report.
      set +e
      out=/boot/pi4-diagnostics.txt
      {
        echo "== $(date -Is) $(uname -r) boot $(cat /proc/sys/kernel/random/boot_id)"
        echo "== nmcli dev"; nmcli dev 2>&1
        echo "== nmcli -f GENERAL.STATE,GENERAL.REASON,GENERAL.DRIVER dev show wlan0"; nmcli -f GENERAL.STATE,GENERAL.REASON,GENERAL.DRIVER dev show wlan0 2>&1
        echo "== nmcli dev wifi list"; nmcli dev wifi list 2>&1 | head -15
        echo "== ip -br link"; ip -br link 2>&1
        echo "== lsmod (wifi/bt)"; lsmod | grep -iE 'brcm|bt|hci|cfg80211|sdhci|gpio' 2>&1
        echo "== dmesg (wifi/bt/mmc/firmware)"; dmesg | grep -iE 'brcm|mmc|wlan|firmware|hci|blue|pwrseq|gpio' | tail -60
        echo "== bluetoothctl list"; timeout 10 bluetoothctl list 2>&1
        echo "== systemctl --failed"; systemctl --failed --no-legend --plain 2>&1
        echo "== journal NetworkManager/wpa_supplicant/bluetooth"; journalctl -b -u NetworkManager -u wpa_supplicant -u bluetooth -o short-monotonic --no-pager 2>&1 | tail -60
        echo "== ~izelnakri/.hyprland.log"; tail -n 40 /home/izelnakri/.hyprland.log 2>&1
        echo "== MHS screen: SPI devices, framebuffers, modules, kernel log, dashboard"
        for d in /sys/bus/spi/devices/*; do [ -e "$d" ] && echo "$(basename $d) $(cat $d/modalias) driver=$(basename "$(readlink -f $d/driver)")"; done
        for f in /sys/class/graphics/fb*/name; do echo "$f: $(cat $f)"; done
        lsmod | grep -iE 'fbtft|fb_ili|ili9486|spi|ads7846' 2>&1
        dmesg | grep -iE 'spi|fbtft|ili94|ads7846|graphics fb|fb[0-9]' | tail -40
        journalctl -b -u sos-dashboard -o short-monotonic --no-pager 2>&1 | tail -20
        echo "== DisplayLink: outputs, DisplayLinkManager"
        for c in /sys/class/drm/card*-*/status; do echo "$c: $(cat $c)"; done
        journalctl -b -u dlm -o short-monotonic --no-pager 2>&1 | tail -20
        echo "== Bluetooth auto-pair + paired devices"
        journalctl -b -u bt-autopair -u bt-access -o short-monotonic --no-pager 2>&1 | tail -40
        timeout 10 bluetoothctl devices Paired 2>&1
        echo "== Home Manager"; journalctl -b -u home-manager-izelnakri --no-pager 2>&1 | tail -15
        echo "== sd diag all --quick"; bash ${../../static/scripts/diag}/all --quick 2>&1
      } > "$out.tmp" 2>&1
      mv "$out.tmp" "$out"; sync
    '';
  };

  networking = {
    hostName = "izels-pi4"; # the one name everywhere: Tailscale, Bluetooth, LAN (izels-pi4.lan), prompt, dashboard

    networkmanager = {
      enable = true;
      ensureProfiles.profiles.home-wifi = {
        connection = {
          id = "home-wifi";
          type = "wifi";
          autoconnect = true;
        };
        wifi.ssid = "Urban Campus | Members";
        wifi-security = {
          key-mgmt = "wpa-psk";
          psk = "L0v31sth3k3y";
        };
        ipv4.method = "auto";
        ipv6.method = "auto";
      };
    };
  };

  # Local HDMI text console.
  systemd.defaultUnit = lib.mkForce "multi-user.target";

  # Preserve normal SSH startup when composing with the SD-card installer profile.
  systemd.services.sshd.wantedBy = lib.mkOverride 40 [ "multi-user.target" ];
  # systemd.services."getty@tty1".wantedBy = [ "getty.target" ];

  system.stateVersion = "25.05";

  # services.xserver = {
  #   enable = true;
  #   videoDrivers = [ "modesetting" ]; # NOTE: should this be "intel-neo" instead?
  # };
  # services.displayManager.gdm.enable = true; # GDM supports Wayland; LightDM held DRM for its X greeter and made Hyprland abort with "Could not take device" on Lunar Lake.
  # services.desktopManager.gnome.enable = true;
  # services.displayManager.autoLogin.user = "izelnakri";
  # services.displayManager.defaultSession = "hyprland";
  # services.displayManager.hiddenUsers = [ "root" ];

  # Tailscale + joining by itself on first boot: modules/raspberry-pi/tailscale-join.nix

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    # Announce izels-pi4.local: `mosh izels-pi4.local` on the same Wi-Fi or Ethernet, no Tailscale.
    # publish = { enable = true; addresses = true; }; # (before 26.11)
    settings.publish = { disable-publishing = false; publish-addresses = true; };
  };

  services.openssh = {
    enable = true;
    settings.PermitRootLogin = lib.mkForce "no";
    # ed25519 only: what every current client uses. Generating the default RSA key too is the
    # slowest step of the first boot (seconds on the Pi, minutes in the emulated test VM).
    hostKeys = [ { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; } ];
  };
  # Flakes only (deploys use this repo): no nix-channel, whose first-boot setup is wasted work.
  nix.channel.enable = false;
  # Generic Linux binaries (mason's LSPs and debug adapters in nvim, prebuilt tools) run as on
  # any distro. Same as the omnibook.
  programs.nix-ld.enable = true;

  services.timesyncd.enable = true;

  fonts = {
    packages = with pkgs; [
      noto-fonts 
      noto-fonts-color-emoji 
      font-awesome
      nerd-fonts.meslo-lg
    ];
    fontconfig = {
      enable = true;
      defaultFonts = {
        monospace = [ "Meslo LG M Regular Nerd Font Complete Mono" ];
        serif = [ "Noto Serif" ];
        sansSerif = [ "Noto Sans" ];
      };
      # Emoji in the terminal (alacritty's Noto Sans Mono) in colour: without this, font-awesome
      # (ironbar's icons) answers for emoji codepoints first, in black and white: the status
      # bars' 💾 and 🟠/🔴 markers. Letters, digits and the icons stay where they were.
      localConf = ''
        <alias binding="same">
          <family>Noto Sans Mono</family>
          <accept><family>Noto Color Emoji</family></accept>
        </alias>
      '';
    };
  };
}

# -----------------------------------------------------------------------------\n# ORIGINAL hosts/izels-pi4/configuration.nix (uploaded by user), retained below.\n# Secret values are redacted; the active configuration above is evaluated.\n# -----------------------------------------------------------------------------\n# { pkgs, config, lib, inputs, ... }:
# {
#   imports = with inputs.self.nixosModules; [
# #     ./hardware-configuration.nix
# #     users-izelnakri # This is NOT the /users/path
# #     profiles-tailscale
# #     profiles-sway
# #     profiles-fail2ban
# #     profiles-steam
# #     profiles-wireless
# #     profiles-pipewire
# #     profiles-avahi
# #     mixins-obs
# #     mixins-v4l2loopback
# #     mixins-common
# #     mixins-i3status
# #     mixins-fonts
# #     mixins-bluetooth
# #     mixins-vaapi-intel-hybrid-codec
# #     mixins-zram
# #     editor-nvim
#   ];
#\n#   # nixpkgs.overlays = [
#   #   (self: super: {
#   #     mpv-unwrapped = super.mpv-unwrapped.override { ffmpeg_5 = super.ffmpeg_5-full; }; # Allows MPV to open /dev/video*
#   #     sway-unwrapped = super.sway-unwrapped.override { stdenv = super.withCFlags [ "-funroll-loops" "-O3" "-march=x86-64-v3" ] super.llvmPackages_15.stdenv; };
#   #     kitty = super.kitty.override { stdenv = super.withCFlags [ "-funroll-loops" "-O3" "-march=x86-64-v3" ] super.llvmPackages_15.stdenv; };
#   #     nixUnstable = super.nixUnstable.override { stdenv = super.withCFlags [ "-funroll-loops" "-O3" "-march=x86-64-v3" ] super.llvmPackages_15.stdenv; };
#   #   })
#   # ];
#\n#   nix.settings = {
#     experimental-features = lib.mkDefault "nix-command flakes repl-flake";
#     max-jobs = lib.mkDefault "auto";
#     cores = lib.mkDefault 0;
#     trusted-users = [ "root" "@wheel" ];
#   };
#\n#   nixpkgs = {
#     config = {
#       allowUnsupportedSystem = true;
#       allowUnfree = true;
#     };
#   };
#\n#   home-manager = {
#     useGlobalPkgs = true;
#     useUserPackages = true;
#     users = import "${inputs.self}/users";
#     extraSpecialArgs = {
#       inherit inputs;
#       headless = false;
#     };
#   };
#\n#   fileSystems."/" = {
#     device = "/dev/disk/by-label/NIXOS_SD";
#     fsType = "ext4"; # lib.mkForce "btrfs" doesnt work for now?
#   };
#\n#   environment.systemPackages = with pkgs; [
#     libarchive
#     gnumake
#     vim
#     git
#     bat
#     home-manager
#     htop
#     fastfetch
#     zsh
#   ];
#\n#   time.timeZone = "Europe/Madrid";
#   i18n.defaultLocale = "en_US.UTF-8";
#   sound.enable = true;
#\n#   hardware = {
#     pulseaudio.enable = true;
#     cpu.amd.updateMicrocode = true;
#   };
#\n#   users = {
#     users.izelnakri = {
#       isNormalUser = true;
#       extraGroups = [ "wheel" ];
#       password = "<REDACTED: original plaintext password was present>";
#       shell = pkgs.zsh;
#       openssh.authorizedKeys.keys = [
#         "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDP2YFXzWEAwbYvefJzHNw1yu6Z0ZgiBCBFA1pJQ5ajrK18auaOlvCZ6Jqvn/91/Erl6qxc2bHKYNfHPa8YL0U07dZYvEKZ4pqxcpC1aLX29vVTuBQL/e8JenpKtLm6E+/e6x8NKoTb1teADsY/0thZBZSpTWt5q+GeTAkOVYtIFqew5Q7V0pwk+liV6FGHv7XOiGwtG06+KrD1hOwBJIlsMBOPoeye88aKDYnZ864xDCzrOjBALeRCnfXc8RIvCzbMKL78kdsbiowQyPZrc6zPXK1xx0KUNSAeNY6u5U0C6SFf7VikPkNaW7q/YjbbxwSA9ejvAaPcl2TOZnVIh8XaBwCP6jxW9EFljCqwIgjnnk4xE0vIITgZtwff+lTJQ12SqMXBwlD4CpLTo2G9ecUbXgJ6hjt8hsrYyhP+JiGXV45bMOmAVDRcICcCLMfFQQp96RjRGIylXhpUJxjt4AA1K4Op0v5ugxCry5b4mkc7VNMQl1cRCCkj9WE1wCk/qrs= izelnakri@x1-carbon"
#       ];
#     };
#   };
#\n#   programs = {
#     zsh.enable = true;
#     hyprland = {
#       enable = true;
#       xwayland.enable = true;
#     };
#   };
#\n#   security = {
#     polkit.enable = true;
#     # pam.enableSSHAgentAuth = true;
#     # users.users.root.openssh.authorizedKeys.keys
#   };
#\n#   boot = {
#     binfmt.emulatedSystems = [ "x86_64-linux" ];
#   };
#\n#   # boot.loader.systemd-boot.enable = true;
#   # boot.loader.efi.canTouchEfiVariables = true;
#   # boot.binfmt.emulatedSystems = [ "aarch64-linux" ];
#\n#   networking = {
#     hostName = "izels-pi4";
#     # networkmanager.enable = true;  # Requires networking.supplication default network declaration
#     firewall.enable = false;
#     enableIPv6 = false;
#     interfaces."wlan0".useDHCP = true;
#     wireless = {
#       interfaces = [ "wlan0" ];
#       enable = true;
#       networks = {
#         UC_wifi_2D.pskRaw = "<REDACTED: original Wi-Fi PSK was present>";
#       };
#     };
#   };
#\n#   services = {
#     openssh = {
#       enable = true;
#       settings = {
#         PermitRootLogin = lib.mkForce "no";
#       };
#     };
#     timesyncd.enable = true;
#     # flatpak.enable = true;
#   };
#\n#   # NOTE: Takes long, optimize it(?)
#   # zopflipng -y "build/quantized_pngs/emoji_u1f1ea_1f1ea.png" "build/compressed_pngs/emoji_u1f1ea_1f1ea.png" 1> /dev/null 2>&1
#   fonts = {
#     packages = with pkgs; [
#       noto-fonts
#       noto-fonts-color-emoji
#       font-awesome
#       (nerdfonts.override { fonts = [ "Meslo" ]; })
#     ];
#     fontconfig = {
#       enable = true;
#       defaultFonts = {
#         monospace = [ "Meslo LG M Regular Nerd Font Complete Mono" ];
#         serif = [ "Noto Serif" ];
#         sansSerif = [ "Noto Sans" ];
#       };
#     };
#   };
#\n#   # OpenSSH is forced to have an empty `wantedBy` on the installer system[1], this won't allow it
#   # to be automatically started. Override it with the normal value.
#   # [1] https://github.com/NixOS/nixpkgs/blob/9e5aa25/nixos/modules/profiles/installation-device.nix#L76
#   systemd.services.sshd.wantedBy = lib.mkOverride 40 [ "multi-user.target" ];
#\n#   system.stateVersion = "25.05";
#\n#   # users.users.matthew.extraGroups = [ "video" ];
#\n#   # nix = {
#   #   # From flake-utils-plus
#   #   generateNixPathFromInputs = true;
#   #   generateRegistryFromInputs = true;
#   #   linkInputs = true;
#   # };
#\n#   # networking = {
#   #   firewall = {
#   #     # Syncthing ports
#   #     allowedTCPPorts = [ 22000 ];
#   #     allowedUDPPorts = [ 21027 22000 ];
#   #   };
#   #   hostName = "t480";
#   #   useNetworkd = true;
#   #   wireless = {
#   #     userControlled.enable = true;
#   #     enable = true;
#   #     interfaces = [ "wlp3s0" ];
#   #   };
#   #   useDHCP = false;
#   #   interfaces = {
#   #     "enp0s31f6".useDHCP = true;
#   #     "wlp3s0".useDHCP = true;
#   #   };
#   # };
#\n#   # services = {
#   #   udev.extraRules = ''
#   #     # Nreal Air Glasses
#   #     SUBSYSTEMS=="usb", ATTRS{idVendor}=="3318", ATTRS{idProduct}=="0424", GROUP="input", MODE="0666"
#   #     # Gamecube Controller Adapter
#   #     SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTRS{idVendor}=="057e", ATTRS{idProduct}=="0337", MODE="0666"
#   #     # Xiaomi Mi 9 Lite
#   #     SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTRS{idVendor}=="05c6", ATTRS{idProduct}=="9039", MODE="0666"
#   #     SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTRS{idVendor}=="2717", ATTRS{idProduct}=="ff40", MODE="0666"
#   #   '';
#   #   thermald.enable = true;
#   #   tlp = {
#   #     enable = true;
#   #     settings = {
#   #       PCIE_ASPM_ON_BAT = "powersupersave";
#   #       CPU_SCALING_GOVERNOR_ON_AC = "performance";
#   #       CPU_SCALING_GOVERNOR_ON_BAT = "powersave";
#   #       CPU_MAX_PERF_ON_AC = "100";
#   #       CPU_MAX_PERF_ON_BAT = "30";
#   #       STOP_CHARGE_THRESH_BAT1 = "95";
#   #       STOP_CHARGE_THRESH_BAT0 = "95";
#   #     };
#   #   };
#   #   logind.killUserProcesses = true;
#   # };
#\n#   # hardware = {
#   #   opengl.enable = true;
#   #   trackpoint = {
#   #     enable = true;
#   #     sensitivity = 255;
#   #   };
#   # };
# }
#\n# # Enable dconf
# # programs.dconf.enable = true;
#\n# # environment.gnome.excludePackages = (with pkgs; [
# #   gnome-photos
# #   gnome-tour
# # ]) ++ (with pkgs.gnome; [
# #   cheese # webcam tool
# #   gnome-music
# #   gnome-terminal
# #   gedit # text editor
# #   epiphany # web browser
# #   geary # email reader
# #   evince # document viewer
# #   gnome-characters
# #   totem # video player
# #   tali # poker game
# #   iagno # go game
# #   hitori # sudoku game
# #   atomix # puzzle game
# # ]);
#\n# # Many applications rely heavily on having an icon theme available, GNOME’s Adwaita is a good choice but most recent icon themes should work as well.
# # environment.systemPackages = [ gnome.adwaita-icon-theme ];
# # Systray Icons
# # environment.systemPackages = with pkgs; [ gnomeExtensions.appindicator ];
# # services.udev.packages = with pkgs; [ gnome.gnome-settings-daemon ];
#\n# # gnome.gnome-tweaks
#\n# # gnome3.gnome-tweak-tool
# # gnome3.evince # pdf reader
# # # extensions
# # gnomeExtensions.appindicator
# # gnomeExtensions.dash-to-dock
# # gnomeExtensions.battery-status
#\n#\n# # systemd.services."getty@tty1".enable = false;
# # systemd.services."autovt@tty1".enable = false;
#\n# # Gnome cheatsheet:
# # https://wiki.gnome.org/Projects/GnomeShell/CheatSheet
#\n# # dconf watch /
# # dconf write /org/gnome/desktop/interface/color-scheme "'default'"
# # dconf.settings = {
# #   "org/gnome/desktop/interface" = {
# #     color-scheme = "prefer-dark";
# #   };
# # "org/gnome/shell" = {
# # disable-user-extensions = false;
#\n# # # `gnome-extensions list` for a list
# # enabled-extensions = [
# #   "user-theme@gnome-shell-extensions.gcampax.github.com"
# #   "trayIconsReloaded@selfmade.pl"
# #   "Vitals@CoreCoding.com"
# #   "dash-to-panel@jderose9.github.com"
# #   "sound-output-device-chooser@kgshank.net"
# #   "space-bar@luchrioh"
# # ];
# #   favorite-apps = [
# #     "firefox.desktop"
# #     "code.desktop"
# #     "org.gnome.Terminal.desktop"
# #     "spotify.desktop"
# #     "virt-manager.desktop"
# #     "org.gnome.Nautilus.desktop"
# #   ];
# # "org/gnome/shell/extensions/user-theme" = {
# #   name = "palenight";
# # };
# # };
# # };
# # Also download extension packages from gnomeExtensions.user-themes etc
#\n# # $ dconf dump / > dconf.settings
#\n# # { lib, ... }:
# # let
# #   mkTuple = lib.hm.gvariant.mkTuple;
# # in
# # {
# #   dconf.settings = {
# #     "org/gnome/desktop/peripherals/mouse" = {
# #       "natural-scroll" = false;
# #       "speed" = -0.5;
# #     };
#\n# #     "org/gnome/desktop/peripherals/touchpad" = {
# #       "tap-to-click" = false;
# #       "two-finger-scrolling-enabled" = true;
# #     };
#\n# #     "org/gnome/desktop/input-sources" = {
# #       "current" = "uint32 0";
# #       "sources" = [ (mkTuple [ "xkb" "us" ]) ];
# #       "xkb-options" = [ "terminate:ctrl_alt_bksp" "lv3:ralt_switch" "caps:ctrl_modifier" ];
# #     };
#\n# #     "org/gnome/desktop/screensaver" = {
# #       "picture-uri" = "file:///home/gvolpe/Pictures/nixos.png";
# #     };
# #   };
# # }
# # dconf2nix
#\n# # installGnomeSessionScript = pkgs.writeShellScriptBin "install-gnome-session" ''
# #   sudo ln -fs ${pkgs.gnome.gnome-session.sessions}/share/wayland-sessions/gnome.desktop /usr/share/wayland-sessions/gnome.desktop
# # '';
#\n# # home.packages = [ installGnomeSessionScript ];
#\n# # TODO: implement pipewire with wireplumber + alsa, pulse, jack etc
