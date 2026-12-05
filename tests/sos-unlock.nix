# Fast tier (KVM, ~3 min): the encrypted disk (modules/disk.nix + encryption.nix) on a second
# virtual disk. disko lays it out as declared (GPT names, the hybrid MBR the Pi firmware reads,
# LUKS2 label, btrfs subvolumes); then the unlock system's side: wrong passwords are refused, the
# right one opens the disk, the main system is loaded for kexec (with its key added to its
# initrd), a generation that failed twice is rolled back to the last good one, and SSH asks on
# port 2222 only.
#
#   nix build .#checks.aarch64-linux.sos-unlock -L      (part of make pi4-test-fast)
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "sos-unlock";
  node.specialArgs = { inherit inputs; };
  nodes.machine = { lib, ... }: {
    imports = [ ../modules/disk.nix ../modules/raspberry-pi/encryption.nix ];
    # What the Pi's other modules declare (rootfs.nix, boot-menu.nix).
    options.pi4 = {
      diskLabels = lib.mkOption {
        default = { firmware = "FIRMWARE_T"; root = "NIXOS_T"; crypt = "CRYPT_T"; unlock = "UNLOCK_T"; };
      };
      bootMenu.extlinuxConf = lib.mkOption { default = "/boot/extlinux/extlinux.conf"; };
    };
    config = {
      pi4.encryption = { enable = true; role = "unlock"; };
      # The layout on the VM's second disk, smaller; the VM itself boots as usual (its own disks).
      virtualisation.emptyDiskImages = [ 2048 ];
      sos.disk = { device = "/dev/vdb"; firmware.size = lib.mkForce "64M"; unlock.size = lib.mkForce "256M"; };
      disko.enableConfig = false;
      # A quick key derivation (the VM's memory, test speed); the real one: cryptsetup's defaults.
      disko.devices.disk.sos.content.partitions.root.content.extraFormatArgs =
        lib.mkForce [ "--type" "luks2" "--label" "CRYPT_T" "--pbkdf-memory" "65536" ];
      services.openssh.enable = true;
      environment.systemPackages = [ pkgs.cryptsetup pkgs.btrfs-progs pkgs.util-linux ];
    };
  };

  testScript = { nodes, ... }: ''
    machine.wait_for_unit("multi-user.target")
    env = "SOS_UNLOCK_CONF=/boot/main/extlinux/extlinux.conf SOS_UNLOCK_NO_KEXEC=1"

    with subtest("disko lays the disk out as declared"):
        machine.succeed(
            "mkdir -p /run/sos-disk && printf right > /run/sos-disk/password",
            "${nodes.machine.system.build.diskoScript} --yes-wipe-all-disks",
            "umount -R /mnt && cryptsetup close sos-root",
            "rm /run/sos-disk/password",
        )
        for part in ["FIRMWARE_T", "UNLOCK_T", "CRYPT_T"]:
            machine.succeed(f"test -b /dev/disk/by-partlabel/{part}")
        machine.succeed("blkid -s LABEL -o value /dev/disk/by-partlabel/FIRMWARE_T | grep -x FIRMWARE_T")
        machine.succeed("blkid -s LABEL -o value /dev/disk/by-partlabel/UNLOCK_T | grep -x UNLOCK_T")
        machine.succeed("cryptsetup luksDump /dev/disk/by-partlabel/CRYPT_T | grep -E 'Label:\\s+CRYPT_T'")
        # The MBR the Pi firmware reads: the FAT partition, type 0c, bootable.
        machine.succeed("sfdisk --label-nested dos -d /dev/vdb > /tmp/mbr; grep -E 'type=c, bootable' /tmp/mbr")
        machine.succeed(
            "printf right | cryptsetup open --key-file=- /dev/disk/by-partlabel/CRYPT_T t",
            "mount /dev/mapper/t /mnt && btrfs subvolume list /mnt > /tmp/subvols && umount /mnt && cryptsetup close t",
        )
        for sub in ["home", "nix", ".snapshots"]:
            machine.succeed(f"grep -E ' path {sub}$' /tmp/subvols")

    # A main system's boot menu, two generations: "new" (the default, nixos-default) and "old".
    # The kernel is this VM's own, for kexec to load.
    machine.succeed(
      "mkdir -p /boot/main/extlinux /boot/main/nixos",
      "cp $(readlink -f /run/booted-system/kernel) /boot/main/nixos/kernel",
      "cp $(readlink -f /run/booted-system/initrd) /boot/main/nixos/initrd",
    )
    def conf(default):
        machine.succeed(f"""cat > /boot/main/extlinux/extlinux.conf <<EOF
    DEFAULT {default}
    LABEL nixos-default
      LINUX ../nixos/kernel
      INITRD ../nixos/initrd
      APPEND init=/nix/store/new-system/init quiet
    LABEL nixos-old
      LINUX ../nixos/kernel
      INITRD ../nixos/initrd
      APPEND init=/nix/store/old-system/init quiet
    EOF""")
    def state(cmd):
        return machine.succeed(f"printf right | cryptsetup open --key-file=- /dev/disk/by-partlabel/CRYPT_T t; mount /dev/mapper/t /mnt; {cmd}; umount /mnt; cryptsetup close t")
    conf("nixos-default")

    with subtest("wrong passwords are refused, the right one opens the disk and loads the system"):
        out = machine.succeed(f"printf 'wrong\\nalso-wrong\\nright\\n' | {env} sos-unlock 2>&1")
        assert out.count("Wrong password") == 2, out
        assert "Starting new-system" in out, out
        machine.succeed("grep -qx 1 /sys/kernel/kexec_loaded")
        machine.fail("test -e /dev/mapper/sos-root")  # closed again before kexec
        machine.succeed("! ls /run/sos-unlock/key.* 2>/dev/null")  # the key file is gone
        machine.succeed("kexec -u")

    with subtest("a generation that never came up is tried twice, then rolled back"):
        state("echo /nix/store/old-system > /mnt/var/lib/sos-boot/good; rm -f /mnt/var/lib/sos-boot/tries")
        for n in [1, 2]:
            machine.succeed(f"printf 'right\\n' | {env} sos-unlock | grep 'Starting new-system'")
            state(f"grep -x '/nix/store/new-system {n}' /mnt/var/lib/sos-boot/tries")
        out = machine.succeed(f"printf 'right\\n' | {env} sos-unlock 2>&1")
        assert "failed to start twice" in out and "Starting old-system" in out, out
        machine.succeed("grep -x 'DEFAULT nixos-old' /boot/main/extlinux/extlinux.conf")
        state("grep -x /nix/store/new-system /mnt/var/lib/sos-boot/rolled-back")

    with subtest("the good generation starts without counting"):
        conf("nixos-old")
        machine.succeed(f"printf 'right\\n' | {env} sos-unlock | grep 'Starting old-system'")

    with subtest("SSH: port 2222 only, user unlock gets the prompt (no shell)"):
        machine.wait_for_open_port(2222)
        machine.succeed("ss -tln > /tmp/ss; ! grep ':22 ' /tmp/ss")
        machine.succeed("grep -q 'ForceCommand .*sos-unlock-shell' /etc/ssh/sshd_config")
        machine.succeed("getent passwd unlock | grep -q sos-unlock-shell")
  '';
}
