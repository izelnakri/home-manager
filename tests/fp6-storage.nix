# The Fairphone's storage scripts (modules/fairphone/storage.nix) on virtual disks, the real
# binaries: sos-fp6-storage (formats, keys, copy), sos-backup (snapshots, incremental sends,
# names, thinning) and sos-boot (the other root's boot image through sos-fp6-install's checks).
# (Booting from the encrypted root with unl0kr is the phone's own manual test: nixpkgs' unl0kr VM
# test is broken on aarch64, its virtual GPU.)
#
#   vdb  "the phone's UFS": one GPT partition named userdata
#   vdc  "the microSD": sd-format makes FP6BOOT, CRYPT_FP6_SD, CRYPT_FP6_DATA, CRYPT_FP6_BACKUP
{ pkgs, overlay-unstable ? null }:
pkgs.testers.runNixOSTest {
  name = "fp6-storage";
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs)
  nodes.machine = { pkgs, lib, ... }: {
    imports = [ ../modules/fairphone/storage.nix ];
    sos.fp6.storage.root = "image"; # (the scripts; this VM's own root is the test framework's)
    virtualisation.emptyDiskImages = [ 1024 2048 ];
    virtualisation.memorySize = 1536;
    boot.supportedFilesystems = [ "btrfs" ];
    environment.systemPackages = with pkgs; [ gptfdisk parted cryptsetup btrfs-progs ];
    users.users.izelnakri = { isNormalUser = true; uid = 1000; };
  };
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    pw = "correct horse"
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkdir -p /t")  # (the test's own mount point; the scripts use /mnt/sos-*)
    machine.succeed("sgdisk -n1:0:0 -c1:userdata /dev/vdb && partprobe /dev/vdb && udevadm settle")

    with subtest("ufs-format: userdata becomes LUKS2 (password + the key file) → btrfs subvolumes"):
        machine.succeed(f"echo '{pw}' | sos-fp6-storage ufs-format")
        machine.succeed("cryptsetup luksDump /dev/disk/by-partlabel/userdata | grep -q 'Label:.*CRYPT_FP6'")
        n = machine.succeed("cryptsetup luksDump /dev/disk/by-partlabel/userdata | grep -cE '^ +[0-9]+: luks2'").strip()
        assert n == "2", f"key slots: {n} (want the password + the key file)"
        machine.succeed("test $(stat -c %a /etc/sos/fp6-sd.key) = 400")
        machine.succeed(f"echo -n '{pw}' | cryptsetup open --test-passphrase /dev/disk/by-partlabel/userdata -")
        machine.succeed("mount /dev/mapper/fp6-ufs /t && for s in @ @home @nix @snapshots; do btrfs subvolume show /t/$s >/dev/null; done")
        machine.succeed("test $(stat -c %a /t/@nix) = 755 && umount /t")

    with subtest("refused: a mounted card, and a device that isn't a card"):
        machine.fail(f"echo '{pw}' | sos-fp6-storage sd-format /dev/vda")
        machine.fail(f"echo '{pw}' | sos-fp6-storage sd-format /dev/mapper/fp6-ufs")

    with subtest("sd-format: four named partitions, three encrypted, the same password and key"):
        # (vdc is no mmcblk/sd device: the test links it under a card-like name)
        machine.succeed("ln -sf /dev/vdc /dev/sdz")
        machine.succeed(f"echo '{pw}' | SOS_FP6_SD_SIZE=400M SOS_FP6_DATA_SIZE=300M sos-fp6-storage sd-format /dev/sdz")
        machine.succeed("udevadm settle")
        for p in ["FP6BOOT", "CRYPT_FP6_SD", "CRYPT_FP6_DATA", "CRYPT_FP6_BACKUP"]:
            machine.succeed(f"test -b /dev/disk/by-partlabel/{p}")
        for p in ["CRYPT_FP6_SD", "CRYPT_FP6_DATA", "CRYPT_FP6_BACKUP"]:
            machine.succeed(f"echo -n '{pw}' | cryptsetup open --test-passphrase /dev/disk/by-partlabel/{p} -")
            machine.succeed(f"cryptsetup open --test-passphrase --key-file /etc/sos/fp6-sd.key /dev/disk/by-partlabel/{p}")
        machine.succeed("blkid -s TYPE -o value /dev/disk/by-partlabel/FP6BOOT | grep -q vfat")
        machine.succeed("mount /dev/mapper/fp6-data /t && test $(stat -c %u /t) = 1000 && umount /t")

    with subtest("copy: /home and the state onto the UFS root"):
        machine.succeed("mkdir -p /home/izelnakri/notes && echo hello > /home/izelnakri/notes/a.txt && chown -R 1000:100 /home/izelnakri")
        machine.succeed("sos-fp6-storage copy ufs")
        machine.succeed("grep -q hello /mnt/sos-ufs/home/izelnakri/notes/a.txt")
        machine.succeed("test $(stat -c %u /mnt/sos-ufs/home/izelnakri/notes/a.txt) = 1000")
        machine.succeed("test -e /mnt/sos-ufs/etc/machine-id && test -d /mnt/sos-ufs/var/lib")

    with subtest("sos-backup: read-only snapshots, incremental, browsable, `latest`, thinning"):
        machine.succeed("mkdir -p /backups && mount /dev/mapper/fp6-backup /backups")
        env = ("SOS_BACKUP_HOME=/mnt/sos-ufs/home SOS_BACKUP_SYSTEM=/mnt/sos-ufs "
               "SOS_BACKUP_SNAPSHOTS=/mnt/sos-ufs/.snapshots SOS_BACKUP_DIR=/backups")
        # Old ones already on the card: September's first and a mid-month one (both > 31 days).
        machine.succeed("mkdir -p /backups/home && btrfs subvolume create /backups/home/2026-09-01_Tue_0300 && btrfs subvolume create /backups/home/2026-09-15_Tue_0300")
        day = machine.succeed("date +%Y-%m-%d_%a").strip()
        n1, n2 = f"{day}_0300", f"{day}_0301"
        out = machine.succeed(f"{env} SOS_BACKUP_NAME={n1} sos-backup")
        assert f"home: {n1}" in out and f"system: {n1}" in out, out
        assert "thinned 2026-09-15_Tue_0300" in out, out
        machine.succeed("test -d /backups/home/2026-09-01_Tue_0300")   # the month's first stays
        machine.fail("test -e /backups/home/2026-09-15_Tue_0300")
        machine.succeed(f"grep -q hello /backups/home/{n1}/izelnakri/notes/a.txt")
        machine.succeed(f"btrfs property get -ts /backups/home/{n1} ro | grep -q true")
        machine.succeed("echo more > /mnt/sos-ufs/home/izelnakri/notes/b.txt")
        out = machine.succeed(f"{env} SOS_BACKUP_NAME={n2} sos-backup")
        assert f"home: {n2} (changes since {n1})" in out, out
        machine.succeed(f"test -e /backups/home/{n2}/izelnakri/notes/b.txt")
        machine.fail(f"test -e /backups/home/{n1}/izelnakri/notes/b.txt")   # the earlier one unchanged
        machine.succeed("test $(ls /mnt/sos-ufs/.snapshots/home | wc -l) = 1")   # locally: the newest only
        machine.succeed(f"test $(readlink /backups/home/latest) = {n2} && test $(readlink /backups/system/latest) = {n2}")
        out = machine.succeed(f"{env} SOS_BACKUP_NAME={n2} sos-backup")
        assert "already there" in out, out
        out = machine.succeed(f"{env} sos-backup --list")
        assert f"  {n2}" in out and "latest" in out and "2026-09-01_Tue_0300" in out, out
        machine.succeed("umount /backups")
        out = machine.succeed(f"{env} sos-backup")
        assert "isn't mounted" in out, out

    with subtest("sos-boot sd: the card system's boot image into the running slot (stand-in partitions)"):
        machine.succeed("mount -o subvol=@ /dev/mapper/fp6-sd /t && mkdir -p /t/boot/fp6 && "
                        "{ printf 'ANDROID!sd-system'; head -c 4000 /dev/zero; } > /t/boot/fp6/boot.img && umount /t && cryptsetup close fp6-sd")
        machine.succeed("mkdir -p /tmp/parts && { printf 'ANDROID!'; head -c 1048568 /dev/zero; } > /tmp/parts/boot_a && cp /tmp/parts/boot_a /tmp/parts/boot_b && cp /tmp/parts/boot_b /tmp/b.orig")
        out = machine.succeed("SOS_FP6_PARTS=/tmp/parts SOS_FP6_ATTRS='a:GUID:48,49,50,52,53 b:GUID:48,49,52,53,54,55' sos-boot sd")
        assert "written to boot_a" in out, out
        machine.succeed("head -c 17 /tmp/parts/boot_a | grep -q 'ANDROID!sd-system'")
        machine.succeed("cmp /tmp/parts/boot_b /tmp/b.orig")
        machine.fail("test -b /dev/mapper/sos-boot-sd")  # closed again
        machine.fail("sos-boot nonsense")

    with subtest("sos-boot reads the running system from /etc/sos-fp6-root, not from how it was built"):
        # (round 13b: the just-installed UFS system's sos-boot took ufs for the running root and
        #  re-flashed the running card image instead of the UFS one)
        machine.succeed("echo sd > /tmp/root && mount --bind /tmp/root /etc/sos-fp6-root && mkdir -p /boot/fp6 && "
                        "{ printf 'ANDROID!running'; head -c 4000 /dev/zero; } > /boot/fp6/boot.img")
        out = machine.succeed("SOS_FP6_PARTS=/tmp/parts SOS_FP6_ATTRS='a:GUID:48,49,50,52,53 b:GUID:48,49,52,53,54,55' sos-boot sd")
        assert "written to boot_a" in out, out
        machine.succeed("head -c 15 /tmp/parts/boot_a | grep -q 'ANDROID!running'")
        assert "the sd system" in machine.succeed("sos-boot"), "sos-boot without arguments names the running root"
        machine.succeed("umount /etc/sos-fp6-root")
  '';
}
