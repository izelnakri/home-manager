# Maybe I need: pkgs.linux-firmware on hardware.firmware?
{ config, lib, pkgs, inputs, modulesPath, ... }:
{
  disabledModules = [
    "${modulesPath}/hardware/video/displaylink.nix"
  ];

  imports = with inputs.self.nixosModules; [
    ./hardware-configuration.nix
    ./services.nix
    "${inputs.nixpkgs-unstable}/nixos/modules/hardware/video/displaylink.nix"
    ../../modules/sos-route.nix
    ../../modules/claude-code-policy.nix # Claude Code may never read ~/.ssh, ~/.gnupg, ~/.password-store
    ../../modules/sos-share.nix
    ../../modules/printing.nix
    ../../modules/phone-link.nix
    ../../modules/sync.nix
  ];
  # `mosh izels-pi4` on the fastest link: USB-C cable, else hotspot / Bluetooth / Wi-Fi, else
  # Tailscale (`sos-route` shows it).
  sos.route.peers.izels-pi4 = config.sos.route.pi4Links;
  # The phone the same way: its USB-C network (usb-net.nix) when cabled, else Wi-Fi, else Tailscale.
  sos.route.peers.izels-fp6-plus = [
    { route = "usb"; tier = 1; address = "172.16.42.1"; }
    { route = "wifi"; mdns = "izels-fp6-plus.local"; }
  ];
  # Keyboard + mouse both ways, and audio, with the Pi (`sos-share`); its screen is to the right.
  sos.share = { enable = true; peers.izels-pi4 = "right"; };
  sos.printing.enable = true; # any printer, Wi-Fi or USB (modules/printing.nix)
  sos.phoneLink.enable = true; # KDE Connect with the phone, via Valent (modules/phone-link.nix)
  sos.sync.enable = true; # ~/Sync on all your devices (modules/sync.nix, `sos-sync`)
  # Deploys the Pi from here (`make pi4-deploy`): builds its exact system (the same cached packages)
  # by running ARM code under emulation.
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # age = {
  #   identityPaths = [ "/home/izelnakri/.ssh/nix-secrets" ];
  #   secrets = {
  #     secrets."sample-secret".file = ../../secrets/sample-secret.age; # export SOME_VAR=${config.age.secrets."sample-secret".path}
  #   };
  # };

  # TODO: Try and maybe remove these:
  security.soteria.enable = true;
  # security.polkit.extraConfig = ''
  #   polkit.addRule(function(action, subject) {
  #     if (action.id.indexOf("net.hadess.SensorProxy") == 0) {
  #       return polkit.Result.YES;
  #     }
  #   });
  # '';

  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 25;
  boot.loader.efi.canTouchEfiVariables = true;

  # To enable DisplayLink adapters:
  boot.extraModprobeConfig = ''
    options evdi initial_device_count=1
  '';

  nix.package = pkgs.nixVersions.latest;
  nix.extraOptions = ''
    experimental-features = nix-command flakes
  '';
  nix.gc.automatic = true;
  nix.gc.dates = "monthly";
  nix.gc.options = "--delete-older-than 50d";

  nixpkgs.config.allowUnfree = true;

  # Pick only one of the below networking options.
  # networking.wireless.enable = true; # Enables wireless support via wpa_supplicant.
  networking.networkmanager.enable = true; # Easiest to use and most distros use this by default.
  networking.hostName = "omnibook";
  # NOTE: This is needed for k3s traefik proxying
  networking.extraHosts = ''
    127.0.0.1 backend.localhost backend.local
  '';

  # Configure network proxy if necessary networking.proxy.default = "http://user:password@proxy:port/"; networking.proxy.noProxy = "127.0.0.1,localhost,internal.domain";

  systemd.services.NetworkManager-wait-online.enable = false; # Workaround for an update problem

  time.timeZone = "Europe/Amsterdam";

  i18n.defaultLocale = "en_US.UTF-8";
  # console = { font = "Lat2-Terminus16"; keyMap = "us"; useXkbConfig = true; # use xkb.options in tty. };

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.groups.input = {};
  users.defaultUserShell = pkgs.zsh;
  users.users.izelnakri = {
    isNormalUser = true;
    # The plaintext password from the supplied file is intentionally not reproduced here.
    # Keep the existing password in /etc/shadow, or replace this with hashedPasswordFile
    # backed by an agenix/ragenix secret before managing it declaratively again.
    extraGroups = [ "kvm" "wheel" "input" "uinput" "render" "video" "scanner" "lp" ]; # NOTE: what if I removed "bitbox"
  };

  home-manager = {
    backupFileExtension = "backup";
    useGlobalPkgs = true;
    users = import "${inputs.self}/users";
    extraSpecialArgs = {
      inherit inputs;
      headless = false;
    };
  };

  # environment.systemPackages = with pkgs; [
  #   android-studio
  #   uv
  #
  #   # linuxKernel.packages.linux_6_17.iio-utils # is it needded for the sensor info?
  #
  #   unstable.ocl-icd # OpenCL ICD Loader for opencl-headers-2024.10.24
  #   # unstable.opencl-headers # opencl-headers-2024.10.24
  #
  #   intel-gpu-tools # provides lsgpu
  #   # maybe vpl-gpu-rt for video processing
  #   # unstable.llama-cpp
  #
  #   # unstable.openvino # has cudaSupport option! , TODO: research this further
  #   unstable.intel-compute-runtime
  #   # python312Packages.optimum # trying to see if this converts to intel optimized models via optimum-cli
  #
  #   copyq # Temporarily added for VM clipboard share test
  #   wget 
  #   curl
  #   kitty
  #   git
  #   home-manager
  #   brave
  #   script-directory
  #   sd-switch
  #   unstable.iio-sensor-proxy # NOTE: check later if this is needed
  #   # inputs.iio-hyprland.packages.${pkgs.system}.default # check the version
  #
  #   # https://github.com/nix-community/nix-ld?tab=readme-ov-file#my-pythonnodejsrubyinterpreter-libraries-do-not-find-the-libraries-configured-by-nix-ld
  #   # (pkgs.writeShellScriptBin "python" ''
  #   #   export LD_LIBRARY_PATH=$NIX_LD_LIBRARY_PATH
  #   #   exec ${pkgs.python3}/bin/python "$@"
  #   # '')
  #
  #   # TODO: Maybe add these later
  #   # (pkgs.callPackage ./intel-npu-driver.nix {})
  #   # pkgs.unstable.level-zero
  # ];

  environment.variables = {
    EDITOR = "nvim";
    CONTAINER_RUNTIME_ENDPOINT = "unix:///run/user/1000/k3s/containerd/containerd.sock";
    KUBECONFIG = "$HOME/.kube/k3s.yaml";
  };

  environment.etc."OpenCL/vendors/intel-neo.icd".source =
    "${pkgs.intel-compute-runtime}/etc/OpenCL/vendors/intel-neo.icd";

  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  # networking.firewall.enable = false; # Or disable the firewall altogether.

  system.stateVersion = "25.05";

  powerManagement.powertop.enable = true;

  programs.alvr.enable = true;
  programs.alvr.openFirewall = true;

  programs.hyprland = {
    enable = true;
    # Use the package and its matching portal from the official Hyprland flake.
    # Its own flake.lock pins Aquamarine and the rest of the Hyprland stack together.
    package = inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland;
    portalPackage = inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system}.xdg-desktop-portal-hyprland;
  };
  programs.hyprlock.enable = true;
  programs.iio-hyprland.enable = true;
  programs.zsh.enable = true;
  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };
  programs.firefox.enable = true;
  # programs.firefox.package = unstable.firefox; # TODO: upgrade firefox to enable debugging properly!!
  programs.git.lfs.enable = true;
  programs.java.enable = true;
  programs.mdevctl.enable = true;
  programs.nix-ld = {
    enable = true;
    # NOTE: probably enable this:
    # libraries = with pkgs; [
    #   zlib zstd stdenv.cc.cc curl openssl attr libssh bzip2 libxml2 acl libsodium util-linux xz systemd
    # ];
  };

  # programs.steam = {
  #   enable = true;
  #   remotePlay.openFirewall = true; # Open ports in the firewall for Steam Remote Play
  #   dedicatedServer.openFirewall = true; # Open ports in the firewall for Source Dedicated Server
  #   localNetworkGameTransfers.openFirewall = true; # Open ports in the firewall for Steam Local Network Game Transfers
  # };

  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/" ];
  };

  services.udev.extraRules = ''
    # xremap needs this:
    KERNEL=="uinput", GROUP="input", TAG+="uaccess"
  '';

  services.xserver = {
    enable = true;
    videoDrivers = [ "displaylink" "modesetting" ]; # NOTE: should this be "intel-neo" instead?
  };
  services.displayManager.gdm.enable = true; # GDM supports Wayland; LightDM held DRM for its X greeter and made Hyprland abort with "Could not take device" on Lunar Lake.
  services.desktopManager.gnome.enable = true;
  services.displayManager.autoLogin.user = "izelnakri";
  services.displayManager.defaultSession = "hyprland";
  services.displayManager.hiddenUsers = [ "root" ];

  # services.printing.enable = true; # sos.printing (above)

  # Enable sound. hardware.pulseaudio.enable = true; OR
  services.pipewire = {
    enable = true;
    pulse.enable = true;
    wireplumber.extraConfig."10-bluetooth" = {
      "monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true; # Higher bitrate SBC for headphones without AAC/LDAC support
        "bluez5.enable-msbc" = true; # Wideband (16kHz) mic audio in calls instead of 8kHz CVSD
        "bluez5.enable-hw-volume" = true; # Volume keys drive the headphones' own volume
      };
      # WirePlumber switches headphones to the call (HSP/HFP) profile whenever any app opens a mic.
      # That gives mono, low quality audio until reconnect. Keep A2DP; switch manually with `wpctl`/pavucontrol:
      "wireplumber.settings"."bluetooth.autoswitch-to-headset-profile" = false;
    };
  };

  services.libinput.enable = true; # Enable touchpad support (enabled default in most desktopManager).

  services = {
    # openssh.enable = true; # To enable openssh
    postgresql.enable = true;
    tailscale.enable = true;
    # taskchampion-sync-server.enable = true; # fails only on master branch
    # tlp.enable = true;
  };

  systemd.services = {
    dlm.wantedBy = [ "multi-user.target" ];

    # TODO: Enable in the future tailscale
    # tailscale-serve = {
    #   description = "Tailscale serve webserver";
    #   after = [ "network-online.target" ];
    #   serviceConfig = {
    #     ExecStart = "${pkgs.unstable.tailscale}/bin/tailscale funnel 9999";
    #     Restart = "always";
    #     RestartSec = "10";
    #   };
    #   wantedBy = [ "default.target" "webserver.service" ];
    # };
  };

  # systemd.sockets = {
  #   tailscaled = {
  #     description = "timescaled Activation Socket";
  #     listenStreams = [ "/var/run/tailscale/tailscaled.sock" ];
  #   };
  # };

  virtualisation = {
    containers.enable = true;
    podman = {
      enable = true;
      dockerCompat = true; # Create a `docker` alias for podman, to use it as a drop-in replacement
      defaultNetwork.settings.dns_enabled = true; # Required for containers under podman-compose to be able to talk to each other.
    };
    waydroid.enable = true;
  };

  # TODO: DO this with flake-project backend and test it on the systemd
  # virtualisation.oci-containers.backend = "podman";
  # virtualisation.oci-containers.containers = {
  #   container-name = {
  #     image = "container-image";
  #     autoStart = true;
  #     ports = [ "127.0.0.1:1234:1234" ];
  #   };
  # };

  systemd.services."user@".serviceConfig.Delegate = "cpuset cpu io memory pids";

  boot.kernel.sysctl = {
    "net.ipv4.ip_unprivileged_port_start" = 0; # Allow all ports
    "net.ipv4.ip_forward" = 1;
  };

  networking.firewall.allowedTCPPorts = [ 80 ];
  networking.firewall.extraCommands = ''
    iptables -t nat -A PREROUTING -p tcp --dport 80 -j REDIRECT --to-port 3333
    iptables -t nat -A PREROUTING -p tcp --dport 443 -j REDIRECT --to-port 3333
    iptables -t nat -A OUTPUT -p tcp -d 127.0.0.1 --dport 80 -j REDIRECT --to-port 3333
    iptables -t nat -A OUTPUT -p tcp -d 127.0.0.1 --dport 443 -j REDIRECT --to-port 3334
  '';
}
