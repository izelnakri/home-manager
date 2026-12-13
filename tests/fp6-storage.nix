# The Fairphone's storage scripts (modules/fairphone/storage.nix) on virtual disks, the real
# binaries: sos-fp6-storage (formats, keys, copy), sos-backup (snapshots, incremental sends,
# names, thinning) and sos-boot (the other root's boot image through sos-fp6-install's checks).
# (Booting from the encrypted root with unl0kr is the phone's own manual test: nixpkgs' unl0kr VM
# test is broken on aarch64, its virtual GPU.)
#
#   vdb  "the phone's UFS": one GPT partition named userdata
#   vdd  boot_a/boot_b with the phone's real A/B attribute bits (sos-fp6-mark-good)
#   vdc  "the microSD": sd-format makes FP6BOOT, CRYPT_FP6_SD, CRYPT_FP6_DATA, CRYPT_FP6_BACKUP
{ pkgs, overlay-unstable ? null }:
pkgs.testers.runNixOSTest {
  name = "fp6-storage";
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs)
  nodes.machine = { config, pkgs, lib, ... }: {
    imports = [ ../modules/fairphone/storage.nix ../modules/fairphone/unlock.nix
      { options.sos.fp6.flashOnRebuild = lib.mkOption { type = lib.types.bool; default = false; }; } ];
    # (unlock.nix sets fp6.nix's option in its main role: declared here, as fp6.nix isn't imported)
    sos.fp6.storage.root = "image"; # (the scripts; this VM's own root is the test framework's)
    virtualisation.emptyDiskImages = [ 1024 2048 64 ]; # (vdd: boot_a/boot_b, for sos-fp6-mark-good)
    virtualisation.memorySize = 1536;
    boot.supportedFilesystems = [ "btrfs" ];
    environment.systemPackages = with pkgs; [ gptfdisk parted cryptsetup btrfs-progs ] ++ [ config.system.build.sosFp6Unlock (import ../pkgs/fairphone-fp6/tools.nix { inherit pkgs; flash = false; }).sos-fp6-mark-good ];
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
        # Waydroid's state, its images mounted on rootfs/ as while it runs (round 14: the card's copy
        # lost the empty rootfs/ and its Waydroid said "not initialized").
        machine.succeed("mkdir -p /var/lib/waydroid/images /var/lib/waydroid/rootfs /tmp/wimg && echo cfg > /var/lib/waydroid/waydroid.cfg"
                        " && echo img > /var/lib/waydroid/images/system.img && echo mounted > /tmp/wimg/inside && mount --bind /tmp/wimg /var/lib/waydroid/rootfs")
        machine.succeed("sos-fp6-storage copy ufs")
        machine.succeed("umount /var/lib/waydroid/rootfs")
        machine.succeed("test -d /mnt/sos-ufs/var/lib/waydroid/rootfs && test -z \"$(ls -A /mnt/sos-ufs/var/lib/waydroid/rootfs)\"")
        machine.succeed("grep -q img /mnt/sos-ufs/var/lib/waydroid/images/system.img && test -s /mnt/sos-ufs/var/lib/waydroid/waydroid.cfg")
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
        # An unfinished receive on the card (2026-12-13: "crc32c mismatch in command" at 03:00 left
        # a writable copy without a received UUID; every run after sent against it and failed with
        # "cannot find parent subvolume"): removed, never the parent; the run goes on from n2.
        n3, n4 = f"{day}_0302", f"{day}_0303"
        machine.succeed(f"btrfs subvolume snapshot -r /mnt/sos-ufs/home /mnt/sos-ufs/.snapshots/home/{n3} && btrfs subvolume create /backups/home/{n3}")
        machine.succeed("echo after > /mnt/sos-ufs/home/izelnakri/notes/c.txt")
        out = machine.succeed(f"{env} SOS_BACKUP_NAME={n4} sos-backup")
        assert f"home: removed {n3} (unfinished)" in out, out
        assert f"home: {n4} (changes since {n2})" in out, out
        machine.fail(f"test -e /backups/home/{n3}")
        machine.succeed(f"test -e /backups/home/{n4}/izelnakri/notes/c.txt && btrfs property get -ts /backups/home/{n4} ro | grep -q true")
        n2 = n4  # (the newest, for the --list check below)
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

    with subtest("the unlock system's prompt (sos-fp6-unlock, up to the hand-over): password, default, rollback"):
        machine.succeed("for m in /mnt/sos-ufs /mnt/sos-sd /storage /backups; do umount -R $m 2>/dev/null || true; done; "
                        "for m in fp6-ufs fp6-sd fp6-data fp6-backup; do cryptsetup close $m 2>/dev/null || true; done")
        # Two generations on the UFS root: stand-ins with this VM's kernel, 2 the default.
        key = "cryptsetup open --key-file /etc/sos/fp6-sd.key /dev/disk/by-partlabel/userdata fp6-ufs && "
        machine.succeed(
            key + "mount -o subvol=@nix /dev/mapper/fp6-ufs /t && mkdir -p /t/var/nix/profiles && "
            "for g in 1 2; do n=0000000000000000000000000000000$g-nixos-system-fake-$g; d=/t/store/$n; mkdir -p $d && "
            "  printf '#!/bin/sh\\n' > $d/prepare-root && chmod +x $d/prepare-root && "
            "  ln -sfn $(readlink /run/booted-system/kernel) $d/kernel && "
            "  ln -sfn /nix/store/$n /t/var/nix/profiles/system-$g-link; done && "
            "ln -sfn system-2-link /t/var/nix/profiles/system && umount /t && cryptsetup close fp6-ufs")
        g1 = "/nix/store/00000000000000000000000000000001-nixos-system-fake-1"
        g2 = "/nix/store/00000000000000000000000000000002-nixos-system-fake-2"
        run = "SOS_UNLOCK_DRY=1 SOS_UNLOCK_SD=/dev/null sos-fp6-unlock"
        out = machine.fail(f"printf 'wrong\\n' | {run} 2>&1")
        assert "Wrong password (1 of 6)" in out, out
        out = machine.succeed(f"echo '{pw}' | {run} 2>&1")
        assert "Starting 00000000000000000000000000000002-nixos-system-fake-2 · UFS (internal)" in out, out
        machine.fail("test -e /dev/mapper/fp6-ufs")  # (closed again: a dry run)
        at = key + "mount -o subvol=@ /dev/mapper/fp6-ufs /t && "
        done = "; r=$?; umount /t; cryptsetup close fp6-ufs; exit $r"
        machine.succeed(at + f"grep -qx '{g2} 1' /t/var/lib/sos-boot/tries" + done)  # a start counted
        # 2 failed twice, 1 was good: 1 starts, and is the default again.
        machine.succeed(at + f"echo {g1} > /t/var/lib/sos-boot/good && echo '{g2} 2' > /t/var/lib/sos-boot/tries" + done)
        out = machine.succeed(f"echo '{pw}' | {run} 2>&1")
        assert "failed to start twice" in out and "Starting 00000000000000000000000000000001-nixos-system-fake-1" in out, out
        machine.succeed(key + "mount -o subvol=@nix /dev/mapper/fp6-ufs /t && test $(readlink /t/var/nix/profiles/system) = system-1-link" + done)
        machine.succeed(at + f"grep -qx {g2} /t/var/lib/sos-boot/rolled-back" + done)
        # After a factory image userdata holds no LUKS (Android's data): the password is checked
        # against the card's, whose system starts (here the same disk stands in for the card; the
        # VM's own root disk, not encrypted, for the wiped userdata).
        out = machine.succeed(f"echo '{pw}' | SOS_UNLOCK_DRY=1 SOS_UNLOCK_UFS=/dev/vda SOS_UNLOCK_SD=/dev/disk/by-partlabel/userdata sos-fp6-unlock 2>&1")
        assert "microSD card" in out and "Wrong password" not in out, out
        out = machine.fail(f"printf 'wrong\\n' | SOS_UNLOCK_DRY=1 SOS_UNLOCK_UFS=/dev/vda SOS_UNLOCK_SD=/dev/disk/by-partlabel/userdata sos-fp6-unlock 2>&1")
        assert "Wrong password (1 of 6)" in out, out

    with subtest("sos-fp6-mark-good: only the active slot's 'successful' bit, nothing else"):
        # The phone's own bits (round 13): boot_a active, priority 3, retries 6, not successful;
        # boot_b successful + unbootable.
        machine.succeed("sgdisk -n1:0:+8M -c1:boot_a -n2:0:+8M -c2:boot_b /dev/vdd && partprobe /dev/vdd && udevadm settle")
        machine.succeed("sfdisk --part-attrs /dev/vdd 1 GUID:48,49,50,52,53 && sfdisk --part-attrs /dev/vdd 2 GUID:48,49,52,53,54,55 && udevadm settle")
        out = machine.succeed("sos-fp6-mark-good")
        assert "boot_a marked successful" in out, out
        a = machine.succeed("sfdisk --part-attrs /dev/vdd 1").strip()
        b = machine.succeed("sfdisk --part-attrs /dev/vdd 2").strip()
        assert a == "GUID:48,49,50,52,53,54", a
        assert b == "GUID:48,49,52,53,54,55", b
        assert "already" in machine.succeed("sos-fp6-mark-good")
        # an unbootable mark on the running slot is cleared with it
        machine.succeed("sfdisk --part-attrs /dev/vdd 1 GUID:48,49,50,55")
        machine.succeed("sos-fp6-mark-good")
        a = machine.succeed("sfdisk --part-attrs /dev/vdd 1").strip()
        assert a == "GUID:48,49,50,54", a
        # two active slots (or none): unclear, the GPT is left alone
        machine.succeed("sfdisk --part-attrs /dev/vdd 2 GUID:48,50")
        machine.fail("sos-fp6-mark-good")
        b = machine.succeed("sfdisk --part-attrs /dev/vdd 2").strip()
        assert b == "GUID:48,50", b
  '';
}
