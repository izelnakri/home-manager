# The whole disk encrypted (LUKS2), unlocked by a small system of its own that can ask for the
# password on any screen or connection, then hands over to the real one (kexec: no reboot).
#
#   FIRMWARE*  FAT     firmware, U-Boot, the unlock system's kernels (/extlinux, /nixos) and
#                      the main system's (/main: its generations, the boot menu's entries)
#   UNLOCK_*   ext4    the unlock system (pi4.encryption.role = "unlock")
#   CRYPT_*    LUKS2   the main system (role = "main"): /nix/store, /home, /var, everything else
#
# The layout itself is declared in sos.disk (modules/disk.nix, disko), set below. Only kernels,
# initrds and firmware stay readable, none of them secret. scripts/pi4-encrypt.sh
# lays a disk out like this (`sudo make pi4-encrypt DEV=/dev/sdX`); flake.nix builds both systems
# per disk (izels-pi4-<sd|usb>-encrypted + -unlock).
#
# Unlocking: U-Boot boots the unlock system (seconds). It asks for the disk password (sos.password)
# on the screen in use (DisplayLink, else HDMI; any keyboard, Bluetooth ones it knows too), on the
# serial consoles (USB-C cable: screen /dev/ttyACM0; GPIO UART), and over SSH from anywhere it is
# reachable: `ssh -p 2222 unlock@izels-pi4` (hotspot, Wi-Fi, USB-C, Bluetooth networking; own host
# key, no login password: the disk password is the check). The right one opens the disk, picks the
# generation (the boot menu's choice, with automatic rollback below) and starts it with kexec,
# handing the key over in memory (an extra initrd file, gone when it switches root). The main
# system's own initrd asks on HDMI if started without it (systemd asks when the key is missing).
#
# Automatic rollback: a generation that twice failed to come up (it marks itself good 2 minutes
# after booting; hangs end in the hardware watchdog, panics reboot after 10 s) is replaced by the
# last good one, which becomes the default again (as `pi4-boot use` would); `sos-notify` says so.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.encryption;
  labels = config.pi4.diskLabels;
  mapper = "sos-root";
  state = "/var/lib/sos-boot"; # on the main system: good / tries / rolled-back
  mainConf = "/boot/main/extlinux/extlinux.conf";

  # Opens the disk and starts the main system. As root, one at a time (the first right password
  # wins; the other prompts end with the kexec).
  sos-unlock = pkgs.writeShellApplication {
    name = "sos-unlock";
    runtimeInputs = with pkgs; [ coreutils util-linux cryptsetup kexec-tools cpio gawk gnused gnugrep systemd btrfs-progs ];
    text = ''
      dev=''${SOS_UNLOCK_DEV:-/dev/disk/by-partlabel/${labels.crypt}}
      conf=''${SOS_UNLOCK_CONF:-${mainConf}}
      mnt=/run/sos-unlock/main
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      printf '\n  izels-pi4 is encrypted.\n\n'
      for try in 1 2 3 4 5 6; do
        if [ -t 0 ]; then read -rsp "  Disk password: " pw; echo; else IFS= read -r pw; fi
        printf '%s' "$pw" | cryptsetup open --test-passphrase --key-file=- "$dev" && break
        echo "  Wrong password ($try)."; pw=""
        [ "$try" -lt 6 ] || { echo "  Too many tries; wait a minute."; sleep 60; exit 1; }
      done
      # Every prompt waits for a password on its own; the first right one starts the system.
      mkdir -p /run/sos-unlock
      exec 9>/run/sos-unlock/lock
      flock -n 9 || { echo "  Another prompt is already starting the system."; flock 9; }
      [ ! -e /dev/mapper/${mapper} ] || cryptsetup close ${mapper} 2>/dev/null || true
      printf '%s' "$pw" | cryptsetup open --key-file=- "$dev" ${mapper}

      mkdir -p "$mnt"; mount -o compress=zstd /dev/mapper/${mapper} "$mnt"
      st=$mnt${state}; mkdir -p "$st"
      label() { awk -v want="$1" '/^LABEL / { l = $2 } /^  APPEND / && index($0, "init=" want "/init") { print l; exit }' "$conf"; }
      field() { awk -v l="$1" -v k="$2" '/^LABEL / { cur = $2 } cur == l && $1 == k { $1 = ""; sub(/^ /, ""); print; exit }' "$conf"; }
      # The default entry (nixos-default: the newest), and the system it starts.
      def=$(awk '/^DEFAULT / { print $2; exit }' "$conf")
      system=$(field "$def" APPEND | grep -o 'init=[^ ]*' | sed 's|^init=||; s|/init$||')
      good=$(cat "$st/good" 2>/dev/null || true)
      if [ "$system" != "$good" ]; then
        tries=$(( $(awk -v s="$system" '$1 == s { print $2 }' "$st/tries" 2>/dev/null || echo 0) + 0 ))
        if [ "$tries" -ge 2 ] && [ -n "$good" ] && back=$(label "$good") && [ -n "$back" ]; then
          echo "  $(basename "$system") failed to start twice: back to the last good one."
          echo "$system" > "$st/rolled-back"
          sed "s/^DEFAULT .*/DEFAULT $back/" "$conf" > "$conf.tmp" && mv "$conf.tmp" "$conf"
          def=$back system=$good
        else
          echo "$system $((tries + 1))" > "$st/tries"
        fi
      fi
      dir=$(dirname "$conf")
      kernel=$(realpath "$dir/$(field "$def" LINUX)")
      initrd=$(realpath "$dir/$(field "$def" INITRD)")
      append=$(field "$def" APPEND)

      # The key, as one more initrd file (the kernel unpacks concatenated archives).
      tmp=$(mktemp -d /run/sos-unlock/key.XXXXXX)
      printf '%s' "$pw" > "$tmp/sos-unlock.key"; pw=""
      (cd "$tmp" && echo sos-unlock.key | cpio -o -H newc --quiet) > "$tmp/key.cpio"
      cat "$initrd" "$tmp/key.cpio" > "$tmp/initrd"
      sync; umount "$mnt"; cryptsetup close ${mapper}
      echo "  Starting $(basename "$system")..."
      kexec -l "$kernel" --initrd="$tmp/initrd" --append="$append"
      rm -rf "$tmp"
      [ -z "''${SOS_UNLOCK_NO_KEXEC:-}" ] || exit 0 # (tests)
      exec systemctl kexec
    '';
  };

  # The login shell of `unlock` (SSH, the serial consoles, the HDMI console): the prompt.
  unlock-shell = pkgs.writeShellScriptBin "sos-unlock-shell" ''
    exec /run/wrappers/bin/sudo ${lib.getExe sos-unlock}
  '' // { shellPath = "/bin/sos-unlock-shell"; };
in
{
  options.pi4.encryption = {
    enable = lib.mkEnableOption "the encrypted disk layout (LUKS2, unlocked by its own small system)";
    role = lib.mkOption {
      type = lib.types.enum [ "main" "unlock" ];
      default = "main";
      description = "main: the system on the encrypted partition. unlock: the one that opens it.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      # A kernel panic reboots (the rollback counts it) instead of hanging. mkForce: the host's list
      # is forced too (mkForce lists of the same priority are merged).
      boot.kernelParams = lib.mkForce [ "panic=10" ];
      # The layout (modules/disk.nix, disko): partitions, filesystems and what each system mounts.
      sos.disk = {
        enable = true;
        mount = if cfg.role == "main" then "root" else "unlock";
        firmware = { size = "1G"; label = labels.firmware; mbr = true; };
        unlock = { size = "4G"; label = labels.unlock; }; # its closure: 2.9 GiB (mesa + llvm for the prompt's screen: 0.8); make pi4-encrypt installs it whole
        root = { label = labels.root; cryptLabel = labels.crypt; inherit mapper; };
      };
    }

    (lib.mkIf (cfg.role == "main") {
      # (Was: fileSystems."/".device = lib.mkForce "/dev/mapper/${mapper}"; now from sos.disk.)
      boot.initrd.luks.devices.${mapper} = {
        device = "/dev/disk/by-partlabel/${labels.crypt}";
        keyFile = "/sos-unlock.key"; # from the unlock system; without it systemd asks (HDMI, serial)
        allowDiscards = true;
        bypassWorkqueues = true; # faster on the Pi's 4 cores
      };
      # Its generations next to the unlock system's on the FAT partition, where U-Boot doesn't look.
      boot.loader.generic-extlinux-compatible.mirroredBoots = lib.mkForce [ { path = "/boot/main"; } ];
      pi4.bootMenu.extlinuxConf = mainConf;

      # Came up: this generation is good (the unlock system rolls back to it).
      systemd.timers.sos-boot-good = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnBootSec = "2min";
      };
      systemd.services.sos-boot-good = {
        description = "Mark this generation as booting fine (automatic rollback)";
        serviceConfig.Type = "oneshot";
        script = ''
          mkdir -p ${state}
          readlink -f /run/booted-system > ${state}/good
          rm -f ${state}/tries
          if [ -e ${state}/rolled-back ]; then
            ${lib.getExe' pkgs.coreutils "env"} PATH=/run/current-system/sw/bin sos-notify --urgency=critical \
              "Rolled back" "$(basename "$(cat ${state}/rolled-back)") failed to start twice; this is the last good one." || true
            rm -f ${state}/rolled-back
          fi
        '';
      };
    })

    (lib.mkIf (cfg.role == "unlock") {
      # (Was: fileSystems."/".device = lib.mkForce "/dev/disk/by-label/${labels.unlock}"; now from sos.disk.)
      boot.loader.generic-extlinux-compatible.configurationLimit = lib.mkForce 3;
      environment.systemPackages = [ sos-unlock ];

      # Who asks: user `unlock`, whose shell is the prompt. On the serial consoles it logs
      # in by itself; over SSH (port 2222, all networks) without a login password.
      users.users.unlock = { isNormalUser = true; shell = unlock-shell; hashedPassword = ""; };
      security.sudo.extraRules = [ { users = [ "unlock" ]; commands = [ { command = lib.getExe sos-unlock; options = [ "NOPASSWD" ]; } ]; } ];
      services.getty.autologinUser = lib.mkForce "unlock";
      services.openssh = {
        ports = lib.mkForce [ 2222 ];
        hostKeys = lib.mkForce [ { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; } ];
        extraConfig = ''
          Match User unlock
            PasswordAuthentication yes
            PermitEmptyPasswords yes
            ForceCommand ${lib.getExe unlock-shell}
        '';
      };
      security.pam.services.sshd.allowNullPassword = true;
      networking.firewall.allowedTCPPorts = [ 2222 ];

      # The screen in use: the prompt full-screen (DisplayLink, else HDMI). tty1 is its own.
      systemd.services.sos-unlock-screen = {
        description = "Disk password prompt on the screen in use";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-user-sessions.service" "systemd-logind.service" "dlm.service" ];
        wants = [ "systemd-logind.service" ];
        unitConfig.ConditionPathExists = "/dev/tty1";
        environment = { XDG_SESSION_CLASS = "greeter"; XDG_SESSION_TYPE = "wayland"; };
        serviceConfig = {
          # Again and again: no screen yet (one may be plugged in later), or too many wrong tries.
          Restart = "always";
          RestartSec = 10;
          User = "unlock";
          ExecStart = "${import ./kiosk.nix { inherit pkgs; } { name = "sos-unlock-screen"; fontSize = 20; }}/bin/sos-unlock-screen ${lib.getExe unlock-shell}";
          PAMName = "login";
          TTYPath = "/dev/tty1";
          TTYReset = "yes";
          TTYVHangup = "yes";
        };
      };
      users.users.unlock.extraGroups = [ "video" "input" ];
      # (Was: the prompt as a oneshot before getty@tty1, the console asking once it ended. A prompt
      #  that waits for a password never ends, and held up the boot.)
      systemd.services."getty@tty1".enable = false;
      systemd.services."autovt@tty1".enable = false;
    })
  ]);
}
