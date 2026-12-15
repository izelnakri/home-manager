{
  description = "Izel's personal cluster of machines & system configurations";

  inputs = {
    disko.url = "github:nix-community/disko";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # iio-hyprland.url = "github:JeanSchoeller/iio-hyprland";
    ironbar.url = "github:JakeStanger/ironbar?ref=v0.16.1";
    hyprland.url = "github:hyprwm/Hyprland?ref=v0.57.2";

    nix-colors.url = "github:misterio77/nix-colors";
    nix-flatpak.url = "github:gmodena/nix-flatpak?ref=v0.6.0"; # unstable branch. Use github:gmodena/nix-flatpak/?ref=<tag> to pin releases.
    nixGL = {
      url = "github:guibou/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixinate = {
     url = "github:matthewcroughan/nixinate";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware.url = "github:nixos/nixos-hardware";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    # Content-aware diff viewer; `git review` (users/izelnakri) opens branch diffs in it.
    omnidiff.url = "github:ivankovic/omnidiff";
    # Disabled: a `path:` input copies the whole ~/Github/nixpkgs working tree into the
    # store on every lock/eval (slow) and it was only consumed by the dead `fork` overlay
    # below. For hacking on packages/modules use `make module-dev` instead, which does
    # `nixos-rebuild --override-input nixpkgs ~/Github/nixpkgs`.
    # nixpkgs-fork.url = "path:/home/izelnakri/Github/nixpkgs";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    ragenix.url = "github:yaxitech/ragenix";
    stylix.url = "github:danth/stylix/release-26.11";
    xremap-flake.url = "github:xremap/nix-flake/1924f2dc1a7c219b5323050a7fb27920e3a225d4";
    intel-npu-driver.url = "github:intel/linux-npu-driver/v1.24.0"; # NOTE: v1.28 doesnt work
  };

  # TODO: make alacritty configured with base16 (mako is: home/notifications.nix) https://www.youtube.com/watch?v=jO2o0IN0LPE
  outputs = inputs@{
    self, nixinate, nixpkgs, nixpkgs-unstable, nixos-hardware, nix-flatpak, home-manager, ragenix,
    hyprland, stylix, ...
  }:
    let
      allSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      system = "x86_64-linux";
      supportedSystems = [ "x86_64-linux" "aarch64-linux" ];
      # A function that provides a system-specific Nixpkgs for the desired systems
      forAllSystems = f: nixpkgs.lib.genAttrs allSystems (system: f {
        pkgs = import nixpkgs { inherit system; };
      });
      # The Pi's configuration minus its platform (used by pi4System below, and by checks.pi4-host,
      # the same config natively in a KVM VM).
      pi4Modules = [
        nixos-hardware.nixosModules.raspberry-pi-4
        # nix-flatpak.nixosModules.nix-flatpak
        ./hosts/izels-pi4/configuration.nix
        # The Pi's own, small Home Manager config (home/pi4.nix), built with the system.
        home-manager.nixosModules.home-manager
        {
          home-manager = {
            useGlobalPkgs = true; # the Pi's (cross) pkgs + overlays
            useUserPackages = true;
            # A file Home Manager now manages but that already exists (e.g. ~/.zshrc on a
            # card flashed before) is moved aside, not a failed activation.
            backupFileExtension = "before-home-manager";
            extraSpecialArgs = { inherit inputs; };
            users.izelnakri = import ./home/pi4.nix;
          };
        }
      ];
      # What the Pi actually runs on top of pi4Modules (izels-pi4, izels-pi4-image-full).
      pi4FullModule = {
        pi4.rootFs = "btrfs";
        sos.displaylink.enable = true;
        sos.streaming.sunshine.enable = true;
        sos.streaming.moonlight.enable = true;
        sos.gnome.enable = true; # (built natively only: modules/raspberry-pi/gnome.nix)
        sos.stardust.enable = true; # (built natively only too)
      };
      # One machine (izels-pi4), built on whichever computer you have: natively on an aarch64
      # machine (the Pi itself; packages come prebuilt from cache.nixos.org) or cross-compiled
      # from x86_64 (the laptop; more compiles, but no ARM machine needed). Same modules either
      # way; only nixpkgs.buildPlatform differs.
      pi4Encrypted = disk: role: pi4System {
        buildSystem = "aarch64-linux";
        modules = [ pi4FullModule { pi4.bootDisk = disk; pi4.encryption = { enable = true; inherit role; }; } ]
          ++ nixpkgs.lib.optional (role == "unlock") ./hosts/izels-pi4/unlock.nix
          # The main system installs the unlock system built with it (it runs on that one's kernel).
          ++ nixpkgs.lib.optional (role == "main") {
            pi4.encryption.unlockSystem = (pi4Encrypted disk "unlock").config.system.build.toplevel;
          };
      };
      pi4System = { buildSystem, modules ? [ ] }: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          {
            # nixGL.overlay dropped: redundant on NixOS (hardware.graphics provides GL
            # from the store) and its `auto` variant pulled in builtins.currentTime,
            # forcing --impure and defeating the flake eval cache. wrapNixGL is now a
            # no-op passthrough (see modules/functions/wrap-nix-gl.nix). Re-add
            # `nixGL.overlay` here (and restore the input + real wrapper) for a
            # generic-Linux / non-NixOS host.
            nixpkgs.hostPlatform = "aarch64-linux";
            nixpkgs.overlays = [ overlay-unstable ]; # [ overlay-unstable nixGL.overlay ];
          }
        ] ++ nixpkgs.lib.optional (buildSystem != "aarch64-linux") { nixpkgs.buildPlatform = buildSystem; }
        ++ pi4Modules ++ modules;
        specialArgs = { inherit inputs; };
      };
      # SD card images (`make pi4-image*`): packages.<your system>.izels-pi4-image-*, so
      # `nix build .#izels-pi4-image-full` builds natively on the Pi and cross on the laptop.
      pi4ImageModules = [
        ./modules/build-raspberry-pi-image.nix
        "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64-new-kernel-no-zfs-installer.nix"
      ];
      pi4Images = buildSystem:
        let image = modules: (pi4System { inherit buildSystem; modules = modules ++ pi4ImageModules; }).config.system.build.sdImage;
        in {
          # ext4 root: the first boot chain verified on the real Pi.
          izels-pi4-image-ext4 = image [ { pi4.rootFs = nixpkgs.lib.mkForce "ext4"; } ]; # the host config says btrfs (the card in use)
          # zstd btrfs root (modules/raspberry-pi/rootfs.nix).
          izels-pi4-image-btrfs = image [ { pi4.rootFs = "btrfs"; } ];
          # Everything, what the Pi runs: btrfs + DisplayLink + Sunshine/Moonlight
          # (modules/raspberry-pi/streaming.nix). The image you flash.
          izels-pi4-image-full = image [ pi4FullModule ];
          # The same on a USB drive: the backup that boots when the SD card is out (own disk labels,
          # scripts/pi4-usb-backup.sh).
          izels-pi4-image-usb = image [ pi4FullModule { pi4.bootDisk = "usb"; } ];
        };

      overlay-unstable = final: prev: {
        # Use the consuming host's own platform so this overlay is correct on aarch64
        # (pi4) too, instead of the hardcoded x86_64-linux `system` above.
        unstable = import nixpkgs-unstable {
          localSystem = {
            system = prev.stdenv.buildPlatform.system;
          };
          crossSystem = {
            config = prev.stdenv.hostPlatform.config;
          };
          config.allowUnfree = true;
        };

        # DisplayLink 6.3 from nixpkgs-unstable.
        displaylink = final.unstable.displaylink;

        # Disabled together with the nixpkgs-fork input above (was unused — only referenced
        # in commented-out `pkgs.fork.*` lines). Re-enable both to use a local nixpkgs fork.
        # fork = import nixpkgs-fork {
        #   system = prev.stdenv.hostPlatform.system;
        #   config.allowUnfree = true;
        # };
      };
      x86Pkgs = nixpkgs.legacyPackages.x86_64-linux;
      # x86Pkgs + VITURE's closed SDK (XRLinuxDriver's prebuilt libglasses.so), nothing else unfree.
      x86XrPkgs = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfreePredicate = p: nixpkgs.lib.getName p == "xr-linux-driver";
      };
      armPkgs = nixpkgs.legacyPackages.aarch64-linux;
      # The Pi's tests, the same set on either machine: natively on the Pi (aarch64, it has KVM)
      # or on an x86_64 laptop. `make pi4-test-fast` runs them; one with
      # `nix build .#checks.<system>.<name> -L`:
      #   sos-rust          cargo test (unit + mock-SDK end-to-end), clippy-clean
      #   bt-access         NixOS VM: two emulated controllers; "phone" pairs, gets trusted, logs in
      #                     over the Bluetooth serial console; the Pi uses a phone's internet (sos-tether)
      #   sos-dashboard     NixOS VM: the SPI-screen dashboard on the VM's framebuffer: a login and
      #                     its last command show up (OCR), command files stay private, sandboxed
      #   pi4-services      NixOS VM (~2 min): the Pi's services + Home Manager; no failed units,
      #                     autologin, sd diag, Tailscale join idle, Bluetooth up
      #   sos-hotspot       NixOS VM: two virtual radios; a "phone" joins sos-hotspot, gets DHCP,
      #                     reaches SSH + a dev server, shows in sos-links as "hotspot"
      #   sos-netd          NixOS VM: three radios; hotspot alongside 5 GHz Wi-Fi (shared internet),
      #                     off on 2.4 GHz, the fallback hotspot with no network
      #   pi4-boot-menu     NixOS VM: the boot menu on the screen (OCR); GNOME for one boot, a rollback
      #   sos-usb-access    NixOS VM: a virtual USB cable (dummy_hcd); the "laptop" gets DHCP (no route),
      #                     reaches SSH, and a login prompt on its ttyACM
      #   sos-usb-tether    NixOS VM: a phone's USB tethering through the real USB stack (dummy_hcd, a CDC NCM
      #                     gadget): NetworkManager takes it, the route goes through it, sos-uplink says so
      #   sos-route         two VMs, three links: `izels-pi4` on the cable, then the faster radio, then DNS
      #   sos-share         two VMs: pairing over SSH, lan-mouse on the route, audio through the firewall
      #   sos-printing      a virtual Wi-Fi printer (ippeveprinter, mDNS): found by itself, a PDF prints driverless
      #   sos-sync          two VMs: pair over SSH, ~/Sync both ways, pause/resume, no relays
      #   sos-unlock        the encrypted disk: disko layout, password prompt, soft-reboot into the main system, rollback, SSH on 2222, phone over USB (adb)
      #   sos-uboot-once    U-Boot in QEMU: "the next start from USB, once" (the menus' other-disk choice)
      #   tailnet-sites     *.izels-pi4 names: Split DNS + Caddy, a second VM resolving through the first
      #   sos-bt-keepalive, sos-headset   sandboxed script tests (no VM)
      #   sos-menu          the boot menu alone in a terminal: every key, a tap, search, the count (seconds, no VM)
      #   sos-keypad        the touch password keypad alone in a terminal: keys, taps, layers, bounce, show (seconds)
      #   fp6-boot          the Fairphone 6's boot image and its flash guard, on stand-ins (no phone, no VM)
      #   fp6-imei          the IMEIs from traceability into the modem: parsing and NV 550 encoding (seconds, no VM)
      #   fp6-timezone      the time zone from the network's country (Spain -> Europe/Madrid), offline: seconds
      #   fp6-modem-guard   ModemManager restarted when it loses a running modem (once per backoff): seconds
      #   fp6-quiet-wake    sleeping like a phone: which wakes are quiet, back to sleep or not, the call guard: seconds
      #   (fp6-sms-receive, not yet wired: texts from abroad, Unicode, two-part, a company sender,
      #    through the real ModemManager, only the modem emulated on a USB gadget: free)
      #   fp6-calls-survive-suspend  the config that keeps calls up in suspend (MM, NM patch, sleep hook): evaluation only
      #   fp6-carrier       the carrier profile from the firmware's own lists (the SIM's network -> its MCFG, else ROW): seconds
      #   fp6-voice         calls through imsd: imsd-ofonod on D-Bus for GNOME Calls, the bring-up, firewall (VM, real programs)
      #   fp6-data-usage    mobile data per billing cycle: the warning, the limit (data off), resume, new cycles: seconds
      #   fp6-call-audio    a call's audio measured: clipping, echo, double talk, gain (real PipeWire, WebRTC, imsd-media, AMR-WB): ~2 min
      #   fp6-call-wake     the screen on for every incoming call (Calls', the modem's own line + a notification): seconds
      #   fp6-firmware      the Fairphone 6+ firmware is where its kernel asks for it (device tree, GPU driver): seconds
      #   pi4-host          the real host config (what `nixos-rebuild switch --flake .#izels-pi4`
      #                     deploys) in a VM, only the Pi platform swapped: run it before switching
      #   fp6-host          the Fairphone 6+ config in a VM (its platform swapped): boot, Phosh, Waydroid, SSH over USB
      #   fp6-host-phone-kernel   the same on the phone's own kernel (+ QEMU's devices): hours the first build
      pi4Checks = pkgs: {
        sos-rust = pkgs.callPackage ./pkgs/sos-rust { };
        bt-access = import ./pkgs/sos-rust/bt-access-test.nix { inherit pkgs inputs; };
        sos-dashboard = import ./pkgs/sos-rust/sos-dashboard-test.nix { inherit pkgs; };
        pi4-services = import ./tests/pi4-services.nix { inherit pkgs inputs; };
        sos-hotspot = import ./tests/sos-hotspot.nix { inherit pkgs inputs; };
        sos-netd = import ./tests/sos-netd.nix { inherit pkgs inputs; };
        pi4-boot-menu = import ./tests/pi4-boot-menu.nix { inherit pkgs inputs; };
        sos-usb-access = import ./tests/sos-usb-access.nix { inherit pkgs; };
        sos-usb-tether = import ./tests/sos-usb-tether.nix { inherit pkgs; };
        sos-route = import ./tests/sos-route.nix { inherit pkgs; };
        sos-share = import ./tests/sos-share.nix { inherit pkgs overlay-unstable; };
        sos-printing = import ./tests/sos-printing.nix { inherit pkgs; };
        sos-sync = import ./tests/sos-sync.nix { inherit pkgs; };
        sos-unlock = import ./tests/sos-unlock.nix { inherit pkgs inputs; };
        sos-uboot-once = import ./tests/sos-uboot-once.nix { inherit pkgs; };
        tailnet-sites = import ./tests/tailnet-sites.nix { inherit pkgs; };
        sos-bt-keepalive = import ./tests/sos-bt-keepalive.nix { inherit pkgs; };
        sos-headset = import ./tests/sos-headset.nix { inherit pkgs; };
        fp6-boot = import ./tests/fp6-boot.nix { inherit pkgs; };
        fp6-imei = import ./tests/fp6-imei.nix { inherit pkgs; };
        fp6-carrier = import ./tests/fp6-carrier.nix { inherit pkgs; };
        fp6-timezone = import ./tests/fp6-timezone.nix { inherit pkgs; };
        fp6-modem-guard = import ./tests/fp6-modem-guard.nix { inherit pkgs; };
        fp6-quiet-wake = import ./tests/fp6-quiet-wake.nix { inherit pkgs; };
        # Not yet a check: on the Pi 4 its VM takes 4-8 min to boot and udev runs no rules on the
        # gadget's ttyACM0 there (no ID_MM_CANDIDATE: ModemManager skips it). To finish on an x86
        # host with KVM. (2026-12-14, nine runs.)
        # fp6-sms-receive = import ./tests/fp6-sms-receive.nix { inherit pkgs; };
        fp6-voice = import ./tests/fp6-voice.nix { inherit pkgs overlay-unstable; };
        fp6-data-usage = import ./tests/fp6-data-usage.nix { inherit pkgs; };
        fp6-call-audio = import ./tests/fp6-call-audio.nix { inherit pkgs overlay-unstable; };
        fp6-call-wake = import ./tests/fp6-call-wake.nix { inherit pkgs; };
        sos-menu = import ./tests/sos-menu.nix { inherit pkgs; };
        sos-keypad = import ./tests/sos-keypad.nix { inherit pkgs; };
        pi4-host = import ./tests/pi4-host.nix { inherit pkgs inputs pi4Modules pi4FullModule overlay-unstable; };
        fp6-host = import ./tests/fp6-host.nix { inherit pkgs inputs overlay-unstable; };
        fp6-host-phone-kernel = import ./tests/fp6-host.nix { inherit pkgs inputs overlay-unstable; phoneKernel = true; };
      };
      # The Fairphone 6+ (hosts/fairphone-6-plus): its configuration + what makes each root differ.
      fp6 = extra: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          ({ config, pkgs, ... }: {
            nixpkgs.overlays = [ overlay-unstable ];
          })
          ./hosts/fairphone-6-plus/configuration.nix
        ] ++ extra;
        specialArgs = { inherit inputs; };
      };
      # Its unlock system (hosts/fairphone-6-plus/unlock.nix): on `super`, asks for the password,
      # then hands over to the phone's or the card's system (modules/fairphone/unlock.nix).
      fp6Unlock = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          ({ ... }: { nixpkgs.overlays = [ overlay-unstable ]; })
          ./hosts/fairphone-6-plus/unlock.nix
        ];
        specialArgs = { inherit inputs; };
      };
      fp6UnlockMain = {
        sos.fp6.unlock = {
          role = "main";
          system = fp6Unlock.config.system.build.toplevel;
          kernel = fp6Unlock.config.boot.kernelPackages.kernel;
        };
      };
    in {
      apps = nixinate.nixinate.${system} self;

      devShells = forAllSystems ({ pkgs }: {
        default = let
          python = pkgs.python3.override {
            self = python;
            packageOverrides = pyfinal: pyprev: {
              # openvino_genai = pyfinal.callPackage ./build-openvino_genai.nix { };
            };
          };
        in pkgs.mkShell {
          name = "nix-default-develop-shell";
          buildInputs = [
            pkgs.pkg-config
            pkgs.meson
            pkgs.ninja

            pkgs.gnutls # could add: pkgs.curl, zlib, sqlite, freetype, libpng

            # (python.withPackages (python-pkgs: [
            #   # python-pkgs.openvino_genai
            # ]))
            # pkgs.python3Packages.virtualenv
            pkgs.openvino
            pkgs.zlib
            pkgs.stdenv.cc.cc.lib
          ];

          PKG_CONFIG_PATH = pkgs.lib.makeLibraryPath [ # Optional: Make pkg-config see everything
            pkgs.gnutls # could add: pkgs.glib, curl, zlib, sqlite, freeype, libpng
          ] + "/pkgconfig";

          shellHook = ''
            echo "🧪 [nix develop] Ready to build with Meson. Run:"
            echo "    meson setup build"
            echo "    ninja -C build"
            export LD_LIBRARY_PATH=$LD_LIBRARY_PATH:${pkgs.zlib}/lib:${pkgs.stdenv.cc.cc.lib}/lib

            $SHELL
          '';
        };
      });

      # add libs

      # packages = forAllSystems ({ pkgs }: { # https://github.com/arsalanses/Nix-flake-for-docker/blob/master/flake.nix
      #   default = {
      #     # Package definition
      #   };
      # });

      # SD card images, per build machine (pi4Images above): cross-built here on x86_64, native
      # on aarch64 (the Pi).
      packages.aarch64-linux = pi4Images "aarch64-linux";
      packages.x86_64-linux = pi4Images "x86_64-linux" // {
        # `nix run .#run-pi4 [-- --ssh izels-pi4 | --reboot | --tier uboot | --run CMD ...]`:
        # tests the ext4 image (result-izels-pi4-ext4) in QEMU (raspi4b: real U-Boot -> extlinux
        # -> kernel; virt: system to login + checks), or the running Pi over SSH. See
        # scripts/run-pi4.ts / `make run-pi4`.
        # Pinned toolchain (Deno + QEMU + tools); `deno run -A scripts/run-pi4.ts` works too.
        run-pi4 = x86Pkgs.writeShellApplication {
          name = "run-pi4";
          runtimeInputs = with x86Pkgs; [ deno qemu dtc mtools util-linux openssh sshpass ];
          # Deno runs the TypeScript directly (no build step); node: built-ins only, all I/O async.
          text = ''exec deno run --allow-all --quiet --no-prompt ${./scripts/run-pi4.ts} "$@"'';
        };

        # Rust tools for the Pi (pkgs/sos-rust: bt-access, viture-core) and Monado with the VITURE
        # glasses driver (pkgs/monado-viture), for x86_64 laptops too.
        sos-rust = x86Pkgs.callPackage ./pkgs/sos-rust { };
        monado-viture = x86XrPkgs.callPackage ./pkgs/monado-viture { };
        xr-linux-driver = x86XrPkgs.callPackage ./pkgs/xr-linux-driver.nix { };
      };

      # Unfree allowed in the tests as on the machines (Android platform-tools: gnirehtet's adb).
      # (Was: pi4Checks armPkgs / x86Pkgs, which refuse unfree packages.)
      checks.aarch64-linux = let armPkgs = import nixpkgs { system = "aarch64-linux"; config.allowUnfree = true; }; in pi4Checks armPkgs // {
        # (aarch64 only: it checks the real phone system, which builds natively on the Pi)
        fp6-firmware = import ./tests/fp6-firmware.nix { pkgs = armPkgs; system = self.nixosConfigurations.fairphone-6-plus; };
        # The phone's storage scripts on virtual disks (formats, keys, copy, backups, sos-boot).
        fp6-storage = import ./tests/fp6-storage.nix { pkgs = armPkgs; };
        # Every system the phone deploys keeps boot_a on the unlock system (round 14: the card's
        # deploy wrote its own image there): the same unlock system, never its own image flashed.
        fp6-boot-a = let
          c = n: self.nixosConfigurations.${n}.config;
          ok = n: !(c n).sos.fp6.flashOnRebuild && (c n).sos.fp6.unlock.system == self.nixosConfigurations.fairphone-6-plus-unlock.config.system.build.toplevel;
          bad = builtins.filter (n: !ok n) [ "fairphone-6-plus" "fairphone-6-plus-sd" ];
        in armPkgs.runCommand "fp6-boot-a" { } (if bad == [ ] then "touch $out"
          else "echo 'these would write their own image to boot_a: ${toString bad}' >&2; exit 1");
        # Calls survive a suspend (2026-12-14: a sleeping phone answered "busy"), the parts a
        # config change could lose: ModemManager leaves the modem alone at suspend (it removed it,
        # and aborted), NetworkManager disconnects only its own bearer (it took the IMS PDN down
        # with mobile data), and the sleep hook keeps the CPU cluster wakeable by the modem. The
        # check of the check: nixpkgs' NetworkManager, unpatched, must fail the patch test. On the
        # phone itself: `sudo sos-fp6-check --suspend` (a real 30 s suspend).
        fp6-calls-survive-suspend = let
          c = self.nixosConfigurations.fairphone-6-plus.config;
          lib = armPkgs.lib;
          has = name: nm: builtins.any (p: lib.hasSuffix name (toString p)) (nm.patches or [ ]);
          patched = nm: has "disconnect-only-own-bearer.patch" nm && has "keep-modems-up-across-suspend.patch" nm && has "apn-lookup-when-connected.patch" nm;
          checks = {
            "ModemManager --test-no-suspend-resume" = lib.hasInfix "--test-no-suspend-resume" (toString c.systemd.services.ModemManager.serviceConfig.ExecStart);
            "NetworkManager disconnects only its own bearer and keeps the modem up at suspend" = patched c.networking.networkmanager.package;
            "the sos-fp6-call-wake sleep hook" = c.environment.etc ? "systemd/system-sleep/sos-fp6-call-wake";
            "check of the check: nixpkgs' NetworkManager is not patched" = !(patched armPkgs.networkmanager);
          };
          bad = builtins.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in armPkgs.runCommand "fp6-calls-survive-suspend" { } (if bad == [ ] then "echo ok: ${lib.escapeShellArg (toString (builtins.attrNames checks))}; touch $out"
          else "echo 'calls would not survive a suspend; missing: ${lib.concatStringsSep "; " bad}' >&2; exit 1");
        # Monado's VITURE driver on aarch64 too (round 15: the phone and the Pi run it; it was
        # x86-only): a virtual VITURE One on USB, the mock SDK, the builder opens it.
        monado-viture = import ./pkgs/monado-viture/test.nix {
          pkgs = armPkgs;
          monado-viture = armPkgs.callPackage ./pkgs/monado-viture { withHeavyInputs = false; };
        };
        # Monado's compositor with a real OpenXR app, then Stardust XR's server (simulated headset,
        # null compositor, lavapipe): what xr-stardust runs, minus the glasses.
        xr-runtime = import ./tests/xr-runtime.nix { pkgs = armPkgs; };
        # The screen-mode choice, each host's own script and budget, on recorded monitor lists (seconds).
        # The Fairphone's Wi-Fi calibration packer, on linux-firmware's real WCN6750 board-2.bin: it
        # reads every entry, appends the Fairphone's (a stand-in for its data: the real one is on the
        # phone only), lists it back, and refuses a second one. Seconds.
        ath11k-board-add = armPkgs.runCommand "ath11k-board-add-test" { nativeBuildInputs = [ armPkgs.python3 armPkgs.zstd ]; } ''
          a=${./pkgs/fairphone-fp6/ath11k-board-add.py}
          cp ${armPkgs.linux-firmware}/lib/firmware/ath11k/WCN6750/hw1.0/board-2.bin in.bin  # (compressed only in the system)
          python3 -I $a list in.bin > before
          grep -q "qmi-board-id=255" before && ! grep -q Fairphone before
          head -c 60000 /dev/zero | tr '\\0' x > data
          python3 -I $a add in.bin out.bin "bus=ahb,qmi-chip-id=1,qmi-board-id=255,variant=Fairphone_Gen_6" data
          python3 -I $a list out.bin > after
          [ "$(head -n -1 after)" = "$(cat before)" ]   # (everything before untouched)
          tail -1 after | grep -q "^board	bus=ahb,qmi-chip-id=1,qmi-board-id=255,variant=Fairphone_Gen_6	60000	$(sha256sum data | cut -c1-12)$"
          ! python3 -I $a add out.bin twice.bin "bus=ahb,qmi-chip-id=1,qmi-board-id=255,variant=Fairphone_Gen_6" data
          touch $out
        '';
        sos-display-modes = import ./tests/sos-display-modes.nix {
          pkgs = armPkgs;
          pi = self.nixosConfigurations.izels-pi4.config.system.build.sos-display-modes;
          phone = self.nixosConfigurations.fairphone-6-plus.config.system.build.sos-display-modes;
        };
      };
      checks.x86_64-linux = pi4Checks (import nixpkgs { system = "x86_64-linux"; config.allowUnfree = true; }) // {
        # NixOS VM: virtual VITURE One on USB -> Monado's VITURE builder opens it
        monado-viture = import ./pkgs/monado-viture/test.nix {
          pkgs = x86Pkgs;
          monado-viture = self.packages.x86_64-linux.monado-viture;
        };
      };

      nixosModules = import ./modules { lib = nixpkgs.lib; };

      nixosConfigurations = {
        omnibook = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ({ config, pkgs, ... }: {
              # nixGL.overlay dropped: redundant on NixOS (hardware.graphics provides GL
              # from the store) and its `auto` variant pulled in builtins.currentTime,
              # forcing --impure and defeating the flake eval cache. wrapNixGL is now a
              # no-op passthrough (see modules/functions/wrap-nix-gl.nix). Re-add
              # `nixGL.overlay` here (and restore the input + real wrapper) for a
              # generic-Linux / non-NixOS host.
              nixpkgs.overlays = [ overlay-unstable ]; # [ overlay-unstable nixGL.overlay ];
            })
            # nix-flatpak.nixosModules.nix-flatpak
            home-manager.nixosModules.home-manager
            ragenix.nixosModules.default
            ./hosts/omnibook/configuration.nix
          ];
          specialArgs = { inherit inputs; };
        };

        # TODO: Implement btrfs with this: https://mt-caret.github.io/blog/posts/2020-06-29-optin-state.html
        # The Pi (izels-pi4), built ON the Pi (no x86 machine needed):
        #   sudo nixos-rebuild switch --flake ~/.config/home-manager#izels-pi4
        # aarch64 packages come prebuilt from cache.nixos.org; only local customisations compile.
        izels-pi4 = pi4System { buildSystem = "aarch64-linux"; modules = [ pi4FullModule ]; };
        # The Pi booted from its USB copy (pi4.bootDisk = "usb"): `nixos-rebuild switch --flake .#izels-pi4-usb`.
        izels-pi4-usb = pi4System { buildSystem = "aarch64-linux"; modules = [ pi4FullModule { pi4.bootDisk = "usb"; } ]; };
        # The encrypted layout (modules/raspberry-pi/encryption.nix), per disk: the main system and
        # the small one that unlocks it (`sudo make pi4-encrypt DEV=...` lays a disk out with both).
        # nixos-rebuild on an encrypted Pi: `--flake .#izels-pi4-<sd|usb>-encrypted`.
        izels-pi4-sd-encrypted = pi4Encrypted "sd" "main";
        izels-pi4-sd-unlock = pi4Encrypted "sd" "unlock";
        izels-pi4-usb-encrypted = pi4Encrypted "usb" "main";
        izels-pi4-usb-unlock = pi4Encrypted "usb" "unlock";

        # The same Pi, cross-built from an x86_64 laptop and pushed over SSH: `make pi4-deploy`
        # (nixinate.izels-pi4-cross). Same modules as izels-pi4, so a deploy from the laptop
        # can't drop what the Pi runs (DisplayLink, Sunshine: pi4FullModule).
        izels-pi4-cross = pi4System {
          buildSystem = "x86_64-linux";
          modules = [
            pi4FullModule
            {
              _module.args.nixinate = {
                # Tailscale MagicDNS name (after `tailscale up --hostname=izels-pi4` on the Pi).
                # (Not the .local mDNS name: blocked on campus Wi-Fi; "izels-pi4.lan" works on the LAN.)
                host = "izels-pi4";
                sshUser = "izelnakri";
                buildOn = "local"; # cross-build on the laptop, reusing the image's store paths; was "remote" (Pi compiles everything)
                substituteOnTarget = true; # if buildOn is "local" then it will substitute on the target, "-s"
                hermetic = false;
              };
            }
          ];
        };

        # Fairphone 6 / 6+: its mainline kernel, firmware and boot image (modules/fairphone/fp6.nix),
        # phase 1 (hosts/fairphone-6-plus/INSTALL.md): `fastboot boot` from RAM, root on microSD/USB.
        # (Was: "NOT yet a flashable device image: device kernel, DTBs, firmware, boot image
        # integration and installer are tracked in hosts/fairphone-6-plus/.")
        # Three roots, one configuration (modules/fairphone/storage.nix): UFS (the default
        # system, `make fp6-deploy`), the microSD's second system, and the first-install image.
        # (Was: fairphone-6-plus = fp6 [ { sos.fp6.storage.root = "ufs"; } ]; the card's the same,
        #  each with unl0kr's prompt in its initrd. Now the unlock system asks for both, and the
        #  phone's system installs it: round 13b.)
        fairphone-6-plus = fp6 [ { sos.fp6.storage.root = "ufs"; } fp6UnlockMain ];
        # The card's too (round 14): without it, `make fp6-deploy` from the card wrote the card's own
        # image to boot_a in place of the unlock system's (no menu, no unlocking over USB next start).
        # (Was: fairphone-6-plus-sd = fp6 [ { sos.fp6.storage.root = "sd"; sos.fp6.unlock.role = "main"; } ];)
        fairphone-6-plus-sd = fp6 [ { sos.fp6.storage.root = "sd"; } fp6UnlockMain ];
        fairphone-6-plus-unlock = fp6Unlock;
        fairphone-6-plus-image = fp6 [ ./hosts/fairphone-6-plus/image.nix ];
        # (Was: fairphone-6-plus = nixpkgs.lib.nixosSystem { ...configuration.nix }: the image.)
      };

      homeConfigurations = {
        izelnakri = home-manager.lib.homeManagerConfiguration {
          # pkgs = x86Pkgs; # (no unfree: ngrok, ... refused to evaluate)
          pkgs = import nixpkgs { system = "x86_64-linux"; config.allowUnfree = true; };
          modules = [
            {
              # nixGL.overlay dropped: redundant on NixOS (hardware.graphics provides GL
              # from the store) and its `auto` variant pulled in builtins.currentTime,
              # forcing --impure and defeating the flake eval cache. wrapNixGL is now a
              # no-op passthrough (see modules/functions/wrap-nix-gl.nix). Re-add
              # `nixGL.overlay` here (and restore the input + real wrapper) for a
              # generic-Linux / non-NixOS host.
              nixpkgs.overlays = [ overlay-unstable ]; # [ overlay-unstable nixGL.overlay ];
            }
            ./users/izelnakri
          ];
          extraSpecialArgs = { inherit inputs; };
        };
      };
    };
}
