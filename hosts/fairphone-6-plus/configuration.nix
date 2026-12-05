{ lib, pkgs, ... }:
{
  imports = [
    ../../modules/android.nix # scrcpy + adb (shared with the Pi)
    ../../modules/disk.nix # sos.disk: the disk layout, the same declaration as the Pi's
  ];

  # Fairphone 6 / 6+ NixOS userspace scaffold.
  #
  # This is intentionally NOT a flashable image yet. Do not flash this
  # configuration to the phone until the device-specific boot integration,
  # kernel, DTBs, firmware, rootfs layout and installer have been implemented.

  networking.hostName = "fairphone-6-plus";
  networking.networkmanager.enable = true;
  networking.firewall.enable = true;

  time.timeZone = "Europe/Madrid";
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.trusted-users = [ "root" "@wheel" ];

  nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";

  users.mutableUsers = true;
  users.users.izelnakri = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "render" "input" ];
    shell = pkgs.zsh;
    # Set with passwd after boot, or use a secret-backed hashedPasswordFile.
  };

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = true;
  security.polkit.enable = true;

  services.openssh = {
    enable = true;
    settings.PermitRootLogin = "no";
  };

  environment.systemPackages = with pkgs; [
    git vim htop fastfetch usbutils pciutils
  ];

  # Do not choose linuxPackages_latest here. The FP6 requires its supported
  # device-specific kernel and matching DTBs, which are not integrated yet.
  hardware.enableRedistributableFirmware = true;

  # PLACEHOLDERS so the system closure evaluates and builds (README: "Flake target"). The real
  # root partition and boot chain come with the device integration (fp6-img audit, README
  # "Required next work"); replace both then. Not a bootable configuration as is.
  fileSystems."/" = lib.mkDefault { device = "/dev/disk/by-label/NIXOS_ROOT"; fsType = "ext4"; };

  # The disk, declared like the Pi's (modules/disk.nix): Android's partitions stay as they are
  # (boot, vendor, modem: the boot chain needs them); NixOS takes `userdata`, all of it LUKS2 →
  # btrfs (/home, /nix, /.snapshots), unlocked in the initrd. Off until the device integration
  # exists: the initrd then needs the unlock (an on-screen keyboard, like mobile-nixos's), and
  # enabling this replaces the placeholder above.
  sos.disk = {
    enable = false;
    device = "/dev/disk/by-partlabel/userdata";
    table = false;
    root = { label = "NIXOS_FP6"; cryptLabel = "CRYPT_FP6"; };
  };
  boot.loader.grub.enable = lib.mkDefault false;

  system.stateVersion = "26.05";
}
