# Fast tier (KVM, ~3 min): the encrypted disk (modules/disk.nix + encryption.nix) on a second
# virtual disk. disko lays it out as declared (GPT names, the hybrid MBR the Pi firmware reads,
# LUKS2 label, btrfs subvolumes); then the unlock system's side: wrong passwords are refused, the
# right one opens the disk and picks the generation (only one built for its kernel), a generation that failed twice is rolled
# back to the last good one, SSH asks on port 2222 only, a phone on USB gets its forward (adb,
# faked); last, the real hand-over: soft-reboot into the main system installed on the encrypted
# disk, which comes up on it with the disk still open and the unlock system's leftovers in RAM removed.
#
#   nix build .#checks.aarch64-linux.sos-unlock -L      (part of make pi4-test-fast)
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-unlock";
  node.specialArgs = { inherit inputs; };
  # What both systems share: the layout on the VM's second disk (smaller), and what the Pi's
  # other modules declare (rootfs.nix, boot-menu.nix).
  defaults = { lib, ... }: {
    imports = [ ../modules/disk.nix ../modules/raspberry-pi/encryption.nix ];
    options.pi4 = {
      diskLabels = lib.mkOption {
        default = { firmware = "FIRMWARE_T"; root = "NIXOS_T"; crypt = "CRYPT_T"; unlock = "UNLOCK_T"; };
      };
      bootMenu.extlinuxConf = lib.mkOption { default = "/boot/extlinux/extlinux.conf"; };
    };
    config.sos.disk = { device = "/dev/vdb"; firmware.size = lib.mkForce "64M"; unlock.size = lib.mkForce "256M"; };
    # A device that starts a service when it's added, like DisplayLink's dock (dlm.service), the
    # MHS screen's dashboard, printers: here a USB keyboard plugged in at the prompt (QEMU's, 0627).
    config.services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="0627", GROUP="sos-test-dev", MODE="0660", TAG+="systemd", ENV{SYSTEMD_WANTS}+="sos-test-device.service sos-test-port@.service"
    '';
    config.systemd.services.sos-test-device.serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
    };
    # A template: systemd names its instance after the device (as with printers' configure-printer@).
    config.systemd.services."sos-test-port@".serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
    };
  };

  # The main system, never started by itself: the unlock VM below soft-reboots into it, as on
  # the Pi. Its root is the encrypted disk, its store copied there (as installed on the Pi).
  nodes.main = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/phone-ssh.nix ];
    pi4.encryption = { enable = true; role = "main"; };
    users.groups.sos-test-dev.gid = 902; # (the unlock system: 901; system groups, as udev wants; the Pi's displaylink: 989 vs 983)
    sos.usb.phoneSsh.enable = true;
    virtualisation.useDefaultFilesystems = false; # (with them, NixOS drops LUKS devices in VMs)
    virtualisation.fileSystems."/" = { device = "/dev/mapper/sos-root"; fsType = "btrfs"; };
  };

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/raspberry-pi/phone-ssh.nix ];
    config = {
      pi4.encryption = { enable = true; role = "unlock"; };
      users.groups.sos-test-dev.gid = 901;
      sos.usb.phoneSsh.enable = true;
      # The layout on a second disk (the main system's store goes on it); the VM itself boots as
      # usual (its own disks).
      virtualisation.emptyDiskImages = [ 6144 64 64 ]; # (64 MiB: an "SD card" and a "USB drive", sos-boot-disk)
      virtualisation.qemu.options = [ "-device qemu-xhci,id=xhci" ]; # a USB bus to plug into
      disko.enableConfig = false;
      # A quick key derivation (the VM's memory, test speed); the real one: cryptsetup's defaults.
      disko.devices.disk.sos.content.partitions.root.content.extraFormatArgs =
        lib.mkForce [ "--type" "luks2" "--label" "CRYPT_T" "--pbkdf-memory" "65536" ];
      services.openssh.enable = true;
      environment.systemPackages = [ pkgs.cryptsetup pkgs.btrfs-progs pkgs.util-linux pkgs.dosfstools (pkgs.callPackage ../modules/raspberry-pi/sos-boot-disk.nix { }) ];
    };
  };

  globalTimeout = 2700; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = { nodes, ... }: ''
    ${builtins.readFile ./lib/limits.py}
    machine.wait_for_unit("multi-user.target")
    machine.send_monitor_command("device_add usb-kbd,bus=xhci.0,id=kbd")  # (plugged in while the prompt runs)
    machine.wait_until_succeeds("grep -qx 0627 /sys/bus/usb/devices/*/idVendor", timeout=30)
    machine.wait_until_succeeds("systemctl is-active sos-test-device", timeout=30)
    # The instance systemd itself named (for the hand-over's to match below).
    machine.wait_until_succeeds("systemctl list-units --plain --no-legend --state=active 'sos-test-port@*' | grep -q .", timeout=30)
    port_units = machine.succeed("systemctl list-units --plain --no-legend --state=active 'sos-test-port@*' | awk '{print $1}'").split()  # (QEMU's tablet too)
    assert port_units and all(u.startswith("sos-test-port@sys-devices-") for u in port_units), port_units
    # Their device files' group, by this system's number (udev's rule).
    usb_gids = ("for d in /sys/bus/usb/devices/*; do [ \"$(cat $d/idVendor 2>/dev/null)\" = 0627 ] || continue;"
                " stat -c %g /dev/bus/usb/$(printf %03d $(cat $d/busnum))/$(printf %03d $(cat $d/devnum)); done | sort -u")
    # (Once udev is done with the keyboard just plugged in: until then root's.)
    machine.wait_until_succeeds(f"udevadm settle; [ \"$({usb_gids})\" = 901 ]", timeout=30)
    machine.fail("grep -qw nr_cpus=1 /proc/cmdline")  # all CPUs: the main system runs on this kernel
    env = "SOS_UNLOCK_CONF=/boot/main/extlinux/extlinux.conf SOS_UNLOCK_SELF_CONF=/tmp/self.conf SOS_UNLOCK_DRY=1"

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
        # Open to all, as on any NixOS (btrfs makes a new subvolume root-only: round 4's dead start)
        out = machine.succeed(
            "printf right | cryptsetup open --key-file=- /dev/disk/by-partlabel/CRYPT_T t && mount /dev/mapper/t /mnt",
            "stat -c '%n %a' /mnt/nix /mnt/home; umount /mnt; cryptsetup close t",
        )
        assert "/mnt/nix 755" in out and "/mnt/home 755" in out, out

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
    # The two generations on the disk, as far as sos-unlock looks (installed, this kernel).
    state("for s in new old; do mkdir -p /mnt/nix/store/$s-system && touch /mnt/nix/store/$s-system/prepare-root"
          " && chmod +x /mnt/nix/store/$s-system/prepare-root"
          " && ln -s $(readlink /run/booted-system/kernel) /mnt/nix/store/$s-system/kernel; done")

    with subtest("wrong passwords are refused, the right one opens the disk and picks the system"):
        out = machine.succeed(f"printf 'wrong\\nalso-wrong\\nright\\n' | {env} sos-unlock 2>&1")
        assert out.count("Wrong password") == 2, out
        assert "Starting new-system" in out and "another kernel" not in out, out
        machine.fail("test -e /dev/mapper/sos-root")  # (a dry run: closed again)
        machine.fail("mountpoint -q /run/nextroot")

    with subtest("only a generation built for this kernel starts: the newest such, else none; a missing one is said so"):
        state("rm /mnt/nix/store/new-system/kernel && ln -s /nix/store/other-linux/Image /mnt/nix/store/new-system/kernel")
        out = machine.succeed(f"printf 'right\\n' | {env} sos-unlock 2>&1")
        assert "built for another kernel" in out and "Starting old-system" in out, out
        state("rm /mnt/nix/store/old-system/kernel && ln -s /nix/store/other-linux/Image /mnt/nix/store/old-system/kernel")
        out = machine.fail(f"printf 'right\\n' | {env} sos-unlock 2>&1")
        assert "not starting any" in out and "Starting" not in out, out
        machine.fail("test -e /dev/mapper/sos-root")
        state("for s in new old; do ln -sfn $(readlink /run/booted-system/kernel) /mnt/nix/store/$s-system/kernel; done")
        state("mv /mnt/nix/store/new-system /mnt/nix/store/new-system.away")
        out = machine.fail(f"printf 'right\\n' | {env} sos-unlock 2>&1")
        assert "is not on the disk" in out, out
        machine.fail("test -e /dev/mapper/sos-root")
        state("mv /mnt/nix/store/new-system.away /mnt/nix/store/new-system; rm -f /mnt/var/lib/sos-boot/tries")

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

    # (Was: "safe mode (one CPU) after a start that never came up", for the kexec hand-over.)
    state("rm -rf /mnt/var/lib/sos-boot")
    conf("nixos-default")

    # In a terminal (the screen's, an SSH session's: here a pty from `script`), the right password
    # brings up the menu: nixos-default (new-system, marked) and nixos-old (old-system).
    with subtest("the boot menu after the password: arrows, a number, a tap; the marked one by itself"):
        def menu(keys, timeout=5, hold="", extra=""):
            # The keys once the menu is up, as typed (typed ahead, the terminal would have turned
            # Enter's CR into a line feed: Ctrl+J, down, in the menu). The input stays open until
            # the menu's end (its own end would arrive as Ctrl+D: half a page down); hold: longer.
            # Three minutes at most: a menu that never ends fails here, with what it drew. (A minute
            # was too tight: what follows the menu, the unlock, took 63 s on a loaded build machine.)
            machine.succeed("rm -f /tmp/menu.out")
            wait = "until grep -q 'start which one' /tmp/menu.out 2>/dev/null; do sleep 0.2; done; sleep 0.5;"
            until_end = ("for i in $(seq 1 100); do grep -qE 'Starting|Restarting|Powering off|not starting|No generation|is not on the disk|which kernel' /tmp/menu.out"
                         " 2>/dev/null && break; sleep 0.3; done; sleep 2")
            rc, out = machine.execute(
                f"( printf 'right\\n'; {wait} printf '{keys}'; {hold or until_end} )"
                f" | SOS_UNLOCK_MENU_TIMEOUT={timeout} timeout 180 script -qfec '{extra} {env} sos-unlock' /tmp/menu.out 2>&1")
            assert rc == 0, f"exit {rc}: {out[-3000:]}"
            return out
        # Where each was made (sos-places-record, next to the menu): its city in its details and
        # in what starts.
        machine.succeed("printf '/nix/store/new-system\\tEurope/Istanbul\\n/nix/store/old-system\\tAmerica/New_York\\n' > /boot/main/sos-places")
        out = menu("")
        assert "start which one?" in out and "new-system" in out and "old-system" in out, out
        assert "Istanbul" in out and "New York" in out, out
        assert "Starting new-system · Istanbul" in out, out  # untouched: the marked one, after the count
        state("grep -x '/nix/store/new-system 1' /mnt/var/lib/sos-boot/tries; rm -f /mnt/var/lib/sos-boot/tries")
        for keys, how in [("\\e[B\\r", "Down, Enter"), ("2", "its number"), ("\\e[<0;5;10M", "a tap on its row (row 10: each item a 5-row button: padding, it, its details, padding, a spare row; row 3 the list window's \"▲ more\" row since the buttons show on every screen, round 13; was row 9)"), ("\\e[<0;5;9M", "a tap on its top padding"), ("\\e[<0;5;11M", "a tap on its details"), ("\\e[<0;5;12M", "a tap on its bottom padding"), ("\\e[<65;5;3M\\r", "the wheel down, Enter"), ("\\e[H\\e[B\\x20", "Home, Down, Space")]:
            out = menu(keys)
            assert "Starting old-system" in out, (how, out)
            # A pick for this start only: not counted against the default (rollback), nor made it.
            state("test ! -e /mnt/var/lib/sos-boot/tries")
            machine.succeed("grep -x 'DEFAULT nixos-default' /boot/main/extlinux/extlinux.conf")
        # A small screen (a phone): 7 rows, 30 columns. Lines cut to its width (never wrapped: a
        # tap lands on what it shows), no spare lines, a window with where it is (1/3) when the
        # items don't all fit.
        n = 3 + len(machine.succeed("sos-boot-disk list").splitlines())  # 2 generations, the disks, Power off
        out = machine.succeed("printf 'right\\n\\e[<0;5;4M' | SOS_UNLOCK_MENU_TIMEOUT=5"
                              f" script -qec 'stty rows 7 cols 30; {env} sos-unlock' /dev/null 2>&1")
        assert "Starting old-system" in out and "or tap it." not in out, out
        assert n < 3 or f"1/{n}" in out, out
        state("rm -f /mnt/var/lib/sos-boot/tries")
        out = menu("jk\\r")  # j: down, k: up, Enter
        assert "Starting new-system" in out, out
        state("rm -f /mnt/var/lib/sos-boot/tries")
        # Ctrl+C (once the menu is up): to Power off, which Enter confirms. (The test's dry run
        # says so instead of powering off.)
        # (Sent once the menu is drawn: earlier, Ctrl+C cancels the password prompt itself.)
        machine.succeed("rm -f /tmp/menu.out")
        rc, out = machine.execute(
            "( printf 'right\\n'; until grep -q 'start which one' /tmp/menu.out 2>/dev/null; do sleep 0.5; done;"
            " printf '\\003'; sleep 1; printf '\\r'; sleep 3 )"
            f" | SOS_UNLOCK_MENU_TIMEOUT=30 timeout 90 script -qfec '{env} sos-unlock' /tmp/menu.out 2>&1")
        assert rc == 0, f"exit {rc}: {out[-3000:]}"
        assert "Enter: power off" in out and "Powering off." in out and "Starting" not in out, out
        state("rm -f /mnt/var/lib/sos-boot/tries")
        out = menu("", timeout=2, hold="sleep 6")
        assert "starts in 2s" in out and "Starting new-system" in out, out
        state("rm -f /mnt/var/lib/sos-boot/tries")
        # One built for another kernel (other-linux): now on this kernel, with this kernel's
        # drivers from the disk (the unlock system's module tree is in the main system's store),
        # or a restart with its own kernel (this unlock system's entry with it: the defaults).
        # (Was: shown, not picked: "can't start here: built for another kernel".)
        state("rm /mnt/nix/store/old-system/kernel && ln -s /nix/store/other-linux/Image /mnt/nix/store/old-system/kernel"
              " && mkdir -p /mnt$(readlink -f /run/booted-system/kernel-modules)/lib/modules/$(uname -r)")
        machine.succeed("printf 'DEFAULT nixos-default\\nLABEL nixos-default\\n  LINUX ../nixos/%s-Image\\nLABEL nixos-2-default\\n  LINUX ../nixos/other-linux-Image\\n'"
                        " \"$(basename $(dirname $(readlink /run/booted-system/kernel)))\" > /tmp/self.conf")
        out = menu("21")  # 2: old-system, 1: on this kernel
        assert "(other-linux: another kernel)" in out and "built for other-linux" in out, out
        assert "on this kernel" in out and "its drivers from /nix/store/" in out and "Starting old-system" in out, out
        state("test ! -e /mnt/var/lib/sos-boot/tries")
        out = menu("22")  # 2: old-system, 2: a restart with its own kernel
        assert "Restarting with other-linux: old-system from now on" in out and "Starting" not in out, out
        machine.succeed("grep -x 'DEFAULT nixos-2-default' /tmp/self.conf")
        machine.succeed("grep -x 'DEFAULT nixos-old' /boot/main/extlinux/extlinux.conf")
        conf("nixos-default")
        # No unlock system with that kernel left: said, not picked; then on this kernel.
        machine.succeed("sed -i '/nixos-2-default/,$d' /tmp/self.conf")
        out = menu("221")
        assert "No unlock system with other-linux is left" in out and "Starting old-system" in out, out
        # No drivers for this kernel on the disk: as without the menu, the newest built for it.
        state("rm -rf /mnt$(readlink -f /run/booted-system/kernel-modules)")
        out = menu("21")
        assert "No drivers for this kernel on the disk" in out and "Starting new-system" in out, out
        state("ln -sfn $(readlink /run/booted-system/kernel) /mnt/nix/store/old-system/kernel; rm -rf /mnt/var/lib/sos-boot")
        machine.succeed("rm /tmp/self.conf")
        # Not a terminal (a pipe, as all the subtests above): no menu.
        out = machine.succeed(f"printf 'right\\n' | {env} sos-unlock 2>&1")
        assert "start which one?" not in out and "Starting new-system" in out, out
        state("rm -rf /mnt/var/lib/sos-boot")

    # Which disk starts is the firmware's choice (the Pi 4's: the SD card first), so another one
    # is "the next start from it, once": a request on the SD card that its U-Boot reads and
    # empties (U-Boot's part, for real: checks.sos-uboot-once). Two small disks stand in for the
    # SD card and a USB drive, each with a FIRMWARE partition.
    with subtest("another disk: the next start from it, once (sos-boot-disk; in the menu too)"):
        sd, usb = machine.succeed("lsblk -dnpo NAME,SIZE | awk '$2 == \"64M\" { print $1 }'").split()
        for d in [sd, usb]:
            machine.succeed(f"echo 'start=2048, type=c' | sfdisk -q {d} && udevadm settle && mkfs.vfat -n FIRMWARE {d}1 && udevadm settle")
        e = f"SOS_BOOT_DISK_SD={sd} SOS_BOOT_DISK_USB={usb}"
        def on_sd(cmd):
            return machine.succeed(f"mkdir -p /tmp/sdm && mount {sd}1 /tmp/sdm && {{ {cmd}; }}; r=$?; umount /tmp/sdm; exit $r")
        # An SD card whose U-Boot doesn't read requests (older): said, with how instead.
        on_sd("echo 'an older u-boot' > /tmp/sdm/u-boot.bin")
        out = machine.succeed(f"{e} sos-boot-disk list")
        assert f"{sd}\tSD card\tok" in out, out
        assert f"{usb}\tUSB drive\tthe SD card's U-Boot can't start another disk once" in out, out
        machine.fail(f"{e} sos-boot-disk next {usb}")
        on_sd("printf 'u-boot ... sos-next.txt ...' > /tmp/sdm/u-boot.bin")
        assert f"{usb}\tUSB drive\tok" in machine.succeed(f"{e} sos-boot-disk list")
        machine.succeed(f"{e} sos-boot-disk next {usb}")
        on_sd("grep -x sos_next=usb /tmp/sdm/sos-next.txt")
        machine.succeed(f"{e} sos-boot-disk next {sd}")  # the SD card starts first: no request
        on_sd("test ! -e /tmp/sdm/sos-next.txt")
        machine.fail(f"{e} sos-boot-disk next /dev/vda")  # not another disk with a system
        # In the menu, after the generations; picked: the request, then a restart (not the main system).
        disks = [l.split("\t")[0] for l in machine.succeed(f"{e} sos-boot-disk list").splitlines()]
        # (A 40-row screen, the DisplayLink one's size: six entries as buttons all shown. On the
        # script's 24 rows the list scrolls, and the pick by number works but isn't drawn.)
        out = menu(str(3 + disks.index(usb)), extra=f"stty rows 40 cols 100; {e}")
        assert "USB drive" in out and "restart from it" in out and "Restarting..." in out and "Starting" not in out, out
        machine.fail("test -e /dev/mapper/sos-root")
        on_sd("grep -x sos_next=usb /tmp/sdm/sos-next.txt")
        machine.succeed(f"{e} sos-boot-disk clear")  # (every start)
        # The other disk's own generations (its menu on its FIRMWARE partition, not encrypted):
        # listed under it in the menu; one picked: its default there, then the restart from it.
        def on_usb(cmd):
            return machine.succeed(f"mkdir -p /tmp/um && mount {usb}1 /tmp/um && {{ {cmd}; }}; r=$?; umount /tmp/um; exit $r")
        on_usb("mkdir -p /tmp/um/main/extlinux && printf '"
               "DEFAULT nixos-default\\nLABEL nixos-default\\n  MENU LABEL NixOS - Default\\n  APPEND init=/nix/store/usb-new/init\\n"
               "LABEL nixos-7-default\\n  MENU LABEL NixOS - Configuration 7 (2026-12-08 05:00 - 26.11)\\n  APPEND init=/nix/store/usb-new/init\\n"
               "LABEL nixos-6-default\\n  MENU LABEL NixOS - Configuration 6 (2026-12-07 05:00 - 26.11)\\n  APPEND init=/nix/store/usb-old/init\\n"
               "' > /tmp/um/main/extlinux/extlinux.conf"
               " && printf '/nix/store/usb-old\\tEurope/Berlin\\n' > /tmp/um/main/sos-places")
        out = machine.succeed(f"{e} sos-boot-disk gens {usb}")
        assert out.splitlines() == ["nixos-7-default\t7 (2026-12-08 05:00)\t/nix/store/usb-new\t",
                                    "nixos-6-default\t6 (2026-12-07 05:00)\t/nix/store/usb-old\tBerlin"], out
        # Rows: this disk's 2, the test's own disk (vdb, dim), the SD card's (no menu on it:
        # one "restart from it"), the USB drive's 2, Power off. Its second (6) is item 6.
        out = menu("6", extra=f"stty rows 50 cols 100; {e}")
        assert "6 (2026-12-07 05:00)" in out and "USB drive (" in out and "this disk (this one)" in out, out
        assert "Next: 6 (2026-12-07 05:00) · Berlin, on the USB drive" in out, out
        assert "Restarting..." in out and "Starting" not in out, out
        default = on_usb("grep '^DEFAULT' /tmp/um/main/extlinux/extlinux.conf").strip()
        assert default == "DEFAULT nixos-6-default", (default, out)
        on_sd("grep -x sos_next=usb /tmp/sdm/sos-next.txt")
        machine.succeed(f"{e} sos-boot-disk clear")
        # The filter (f, Tab, a tap on the title): all disks, then this one only, then each other.
        out = menu("f\\r", extra=f"stty rows 50 cols 100; {e}")
        assert "[all disks: f]" in out and "[this disk only: f]" in out, out
        assert "Starting new-system" in out, out  # (Enter: the marked one)
        state("rm -f /mnt/var/lib/sos-boot/tries")
        on_sd("test ! -e /tmp/sdm/sos-next.txt")
        state("rm -rf /mnt/var/lib/sos-boot")

    with subtest("SSH: port 2222 only, user unlock gets the prompt (no shell)"):
        machine.wait_for_open_port(2222)
        machine.succeed("ss -tln > /tmp/ss; ! grep ':22 ' /tmp/ss")
        machine.succeed("grep -q 'ForceCommand .*sos-unlock-shell' /etc/ssh/sshd_config")
        machine.succeed("getent passwd unlock | grep -q sos-unlock-shell")
        # mosh asked for (its client runs `mosh-server new ...` over SSH): a mosh-server with the
        # prompt in it, on the address SSH came in on (it outlives a link that drops for seconds).
        out = machine.succeed(
            "runuser -u unlock -- env SSH_ORIGINAL_COMMAND='mosh-server new -s -c 256' "
            "SSH_CONNECTION='127.0.0.1 40000 127.0.0.1 2222' $(getent passwd unlock | cut -d: -f7) 2>&1 </dev/null")
        assert "MOSH CONNECT" in out, out
        machine.succeed("pgrep -u unlock mosh-server > /tmp/mosh.pid && kill $(cat /tmp/mosh.pid)")
        # Anyone else: a key only (the disk password is typed here; login passwords may be public)
        machine.succeed("sshd -T -C user=root,addr=10.42.4.5,host=phone | grep -ix 'authenticationmethods publickey'")
        machine.succeed("sshd -T -C user=unlock,addr=10.42.4.5,host=phone | grep -ix 'authenticationmethods any'")
        # The phone's ssh config (Termux): `-p 2222 unlock@izels-pi4` goes to whichever of the
        # Pi's own links answers (here localhost:2222, as the USB cable's forward), with the
        # prompt's own host key alias; nothing answering: the name, as the phone resolves it.
        out = machine.succeed("ssh -F ${../hosts/izels-pi4/termux-ssh-config} -G -p 2222 unlock@izels-pi4 </dev/null")
        assert "hostname 127.0.0.1" in out and "hostkeyalias izels-pi4-unlock" in out, out
        machine.succeed("systemctl stop sshd.service")
        machine.wait_until_fails("bash -c 'exec 3<>/dev/tcp/127.0.0.1/2222'")
        out = machine.succeed("ssh -F ${../hosts/izels-pi4/termux-ssh-config} -G -p 2222 unlock@izels-pi4 </dev/null")
        assert "hostname izels-pi4" in out, out
        machine.succeed("systemctl start sshd.service")
        machine.wait_for_open_port(2222)

    with subtest("a phone on USB: asked to tap Allow, then its localhost:2222 forwarded to SSH, once"):
        machine.wait_for_unit("sos-phone-ssh.service")  # (the real one: adb, no phone)
        machine.succeed("test -d /run/sos-phone-ssh")   # the unlock system's adb key: RAM only
        # Its adb server (which can drive an allowed phone): root only, no other account.
        machine.wait_until_succeeds("bash -c 'exec 3<>/dev/tcp/127.0.0.1/5037'")
        machine.fail("runuser -u nobody -- bash -c 'exec 3<>/dev/tcp/127.0.0.1/5037'")
        # The phone: its end of adb emulated (tests/lib/adb-phone.py, over TCP); the Pi's adb and
        # gnirehtet are the real ones, as installed (round 13: the shell-script adb and gnirehtet
        # that stood in here hid that gnirehtet ran an x86_64 adb on the Pi). The service is
        # driven by hand below (its output read), so stopped meanwhile.
        machine.succeed("systemctl stop sos-phone-ssh.service")
        machine.succeed(
            "mkdir -p /tmp/ph && touch /tmp/ph/unauthorized",
            "(${pkgs.python3.interpreter} -I ${./lib/adb-phone.py} 15555 /tmp/ph > /tmp/ph/out 2>&1 &)",
        )
        machine.wait_for_open_port(15555)
        # Not allowed yet ("Allow USB debugging?" not tapped): told so once, nothing forwarded.
        machine.succeed("adb connect 127.0.0.1:15555 || true")
        machine.wait_until_succeeds("adb devices | grep -q '^127.0.0.1:15555.unauthorized'", timeout=30)
        out = machine.succeed("timeout 5 sos-phone-ssh 2>&1 || true")
        assert "tap Allow" in out and out.count("tap Allow") == 1, out
        machine.fail("grep -q '^reverse:' /tmp/ph/calls")
        # Allowed: its localhost:2222 forwarded to this system's SSH (once, kept), and its internet
        # through the Pi: gnirehtet's app installed (the APK's bytes over adb), its VPN started.
        machine.succeed("rm /tmp/ph/unauthorized", "adb disconnect 127.0.0.1:15555", "adb connect 127.0.0.1:15555")
        machine.wait_until_succeeds("adb devices | grep -q '^127.0.0.1:15555.device'", timeout=30)
        out = machine.succeed("INTERNET=1 timeout 15 sos-phone-ssh 2>&1 || true")
        assert "ssh -p 2222" in out and "online through the Pi" in out, out
        calls = machine.succeed("cat /tmp/ph/calls")
        print(calls)
        assert "installed com.genymobile.gnirehtet" in calls, calls
        assert "reverse:forward:localabstract:gnirehtet;tcp:31416" in calls, calls
        assert calls.count("shell:am start -a com.genymobile.gnirehtet.START") == 1, calls  # once while plugged in
        # Its DNS: the Pi's relay DNS (round 14: gnirehtet's 8.8.8.8 knew nothing of izels-pi4), which
        # answers the Pi's name with an address of its own that's always up (the SSH prompt behind it).
        assert "dnsServers 10.47.0.1" in calls, calls
        machine.wait_for_unit("sos-relay-dns.service")
        # (The host's own name: izels-pi4 on the Pi, "machine" here. Was "izels-pi4" here too: that
        # went upstream, and the test's sandbox has no internet: a timeout, not an answer.)
        ans = machine.succeed("${pkgs.dnsutils}/bin/dig +short +time=3 +tries=2 @10.47.0.1 ${nodes.machine.networking.hostName}").strip()
        assert ans == "10.47.0.1", ans
        machine.succeed("${pkgs.netcat}/bin/nc -z -w 3 10.47.0.1 2222")
        assert calls.count("reverse:forward:tcp:2222;tcp:2222") == 1, calls  # → the prompt's sshd; kept, not redone
        machine.succeed("adb -s 127.0.0.1:15555 reverse --list | grep -x 'UsbFfs tcp:2222 tcp:2222'")
        machine.succeed("adb disconnect 127.0.0.1:15555", "systemctl start sos-phone-ssh.service")
        # What the Pi's USB sees, below adb (the real adb: no phone now; a fake /sys/bus/usb/devices tree): each device once, the
        # phone's USB debugging; and when no phone shows up at all, that the cable is the suspect.
        machine.succeed(
          "mkdir -p /tmp/fs/1-1 /tmp/fs/1-1.3/1-1.3:1.0 /tmp/fs/1-1.4/1-1.4:1.0",
          "cd /tmp/fs/1-1 && echo 2109 > idVendor && echo 3431 > idProduct && echo 09 > bDeviceClass",
          "cd /tmp/fs/1-1.4 && echo 046d > idVendor && echo c077 > idProduct && echo 00 > bDeviceClass && echo Logitech > manufacturer && echo Mouse > product",
          "cd /tmp/fs/1-1.4/1-1.4:1.0 && echo 03 > bInterfaceClass && echo 01 > bInterfaceSubClass && echo 02 > bInterfaceProtocol",
        )
        out = machine.succeed("SYS_USB=/tmp/fs QUIET_AFTER=0 timeout 5 sos-phone-ssh 2>&1 || true")
        assert "USB 1-1.4: Logitech Mouse (046d:c077)" in out and "USB 1-1:" not in out, out
        assert out.count("Logitech") == 1 and "carries no data" in out, out
        machine.succeed(
          "cd /tmp/fs/1-1.3 && echo 04e8 > idVendor && echo 6860 > idProduct && echo 00 > bDeviceClass && echo SAMSUNG > manufacturer && echo SAMSUNG_Android > product",
          "cd /tmp/fs/1-1.3/1-1.3:1.0 && echo ff > bInterfaceClass && echo 42 > bInterfaceSubClass && echo 01 > bInterfaceProtocol",
        )
        out = machine.succeed("SYS_USB=/tmp/fs QUIET_AFTER=0 timeout 5 sos-phone-ssh 2>&1 || true")
        assert "USB 1-1.3: SAMSUNG SAMSUNG_Android (04e8:6860), USB debugging on" in out, out
        assert "carries no data" not in out, out

    # Last: it replaces this VM's system. The main system installed on the encrypted disk (its
    # closure copied there, as pi4-encrypt-update does), its generation the boot menu's default.
    with subtest("the right password starts the main system from the encrypted disk (soft-reboot)"):
        main = "${nodes.main.system.build.toplevel}"
        closure = "${pkgs.closureInfo { rootPaths = [ nodes.main.system.build.toplevel ]; }}"
        state(f"rm -rf /mnt/nix/store/new-system /mnt/nix/store/old-system /mnt/var/lib/sos-boot; xargs -a {closure}/store-paths cp -a -t /mnt/nix/store")
        machine.succeed(f"printf 'DEFAULT nixos-default\\nLABEL nixos-default\\n  LINUX ../nixos/kernel\\n  INITRD ../nixos/initrd\\n  APPEND init={main}/init quiet\\n' > /boot/main/extlinux/extlinux.conf")
        # What a non-root account of the unlock system could leave in RAM (and root's own state).
        machine.succeed(
          "runuser -u nobody -- sh -c 'echo x > /dev/shm/planted'",
          "install -d -o nobody /run/planted && runuser -u nobody -- touch /run/planted/f",
          "touch /run/root-state",
        )
        # A keyboard paired at the prompt (this start) and a phone paired in an earlier one.
        machine.succeed(
          "test -e /run/sos-unlock-started",
          "mkdir -p /var/lib/bluetooth/B8:27:EB:00:00:01/E6:7A:00:00:2C:8E /var/lib/bluetooth/B8:27:EB:00:00:01/CC:F8:26:83:7B:AC",
          "printf '[General]\\nName=Test Keyboard\\n\\n[LinkKey]\\nKey=00112233445566778899AABBCCDDEEFF\\n' > /var/lib/bluetooth/B8:27:EB:00:00:01/E6:7A:00:00:2C:8E/info",
          "printf '[General]\\nName=Old Phone\\n\\n[LinkKey]\\nKey=FFEEDDCCBBAA99887766554433221100\\n' > /var/lib/bluetooth/B8:27:EB:00:00:01/CC:F8:26:83:7B:AC/info",
          "touch -d '2000-01-01' /var/lib/bluetooth/B8:27:EB:00:00:01/CC:F8:26:83:7B:AC/info",
        )
        # A disk made before that fix: /nix root-only (the Pi's USB drive in round 4).
        state("chmod 0700 /mnt/nix")
        # From a terminal, as on the screen, with something holding off shutdowns: systemctl then
        # checks inhibitors and refused the soft-reboot (exit 1), and the hand-over stopped half done
        # (round 13b: the Fairphone's screen; generation 10's hang on the Pi). Piped, without a
        # terminal, it never checks: this test passed while the screen hung.
        # (Was: printf 'right\\n' | SOS_UNLOCK_CONF=... sos-unlock '...' > /tmp/xchg/unlock.log 2>&1 &)
        # A phone online through the relay at the hand-over: its VPN stopped first, not left on for a
        # relay that's going (round 14). (Its calls in /tmp/xchg: they outlive the soft-reboot.)
        machine.succeed(
          "(${pkgs.python3.interpreter} -I ${./lib/adb-phone.py} 15556 /tmp/xchg/ph2 > /tmp/xchg/ph2.out 2>&1 &)",
        )
        machine.wait_for_open_port(15556)
        machine.succeed("adb connect 127.0.0.1:15556")
        machine.wait_until_succeeds("adb devices | grep -q '^127.0.0.1:15556.device'", timeout=30)
        machine.succeed("systemd-run --unit=sos-test-inhibit systemd-inhibit --what=shutdown --who=test --why='a session holding off shutdown' /run/current-system/sw/bin/sleep infinity")
        machine.wait_until_succeeds("systemd-inhibit --list --no-legend | grep -q test")
        machine.execute("(sleep 3; printf 'right\\r') | SOS_UNLOCK_MENU_TIMEOUT=2 SOS_UNLOCK_CONF=/boot/main/extlinux/extlinux.conf script -qfec \"sos-unlock '10.42.4.184 44130 10.42.4.1 2222'\" /dev/null > /tmp/xchg/unlock.log 2>&1 &")
        machine.connected = False  # (the same VM and kernel, a new system: reconnect)
        machine.connect()
        machine.wait_for_unit("multi-user.target", timeout=300)
        handover = machine.succeed("cat /tmp/xchg/unlock.log")
        assert "Starting " in handover and "another kernel" not in handover, handover
        assert "ssh izelnakri@10.42.4.1" in handover, handover  # (as from a phone on the hotspot)
        stops = machine.succeed("cat /tmp/xchg/ph2/calls")
        assert "shell:am start -a com.genymobile.gnirehtet.STOP" in stops, stops
        assert machine.succeed("readlink -f /run/booted-system").strip() == main, "not the main system"
        assert machine.succeed("systemctl show -P SoftRebootsCount").strip() == "1"
        assert machine.succeed("findmnt -no SOURCE /").strip() == "/dev/mapper/sos-root"
        machine.succeed("cryptsetup status sos-root | grep -q 'is active'")
        # The unlock system's log of this start, kept on the disk (round 13: a hand-over that hung
        # left no log anywhere).
        machine.succeed("ls /var/log/sos-unlock/*.log && grep -q 'Starting ' /var/log/sos-unlock/*.log")
        machine.succeed("test -d /var/lib/sos-phone-ssh && systemctl is-active sos-phone-ssh")  # its key: on the disk
        # Gone before the main system started; root's own state kept.
        machine.succeed("systemctl is-active sos-unlock-leftovers")
        machine.fail("test -e /dev/shm/planted || test -e /run/planted || test -e /run/sos-unlock/handed-over")
        machine.succeed("test -e /run/root-state")
        # Not only root runs: a normal account, and every service with a user of its own
        # (round 4: all of them "Permission denied", no desktop, no logins).
        assert machine.succeed("stat -c %a /nix").strip() == "755"
        machine.succeed("runuser -u nobody -- /run/current-system/sw/bin/true")
        machine.succeed("systemd-run --wait -p DynamicUser=yes /run/current-system/sw/bin/true")
        machine.fail("journalctl -b --no-pager | grep -q 'Failed at step EXEC'")
        # Services that devices start (the device was there before the hand-over: no add event
        # this time). Round 5: DisplayLink's never started, nothing on the external screen.
        machine.succeed("grep -qx 0627 /sys/bus/usb/devices/*/idVendor")  # (still plugged in)
        machine.wait_until_succeeds("systemctl is-active sos-test-device", timeout=60)
        # The devices by this system's group numbers, as at a cold boot (round 6: the dock still
        # had the unlock system's displaylink group, so DisplayLink's manager couldn't open it).
        machine.wait_until_succeeds(f"udevadm settle; [ \"$({usb_gids})\" = 902 ]", timeout=30)
        machine.succeed("journalctl -b -u sos-unlock-devices | grep -q 'devices added again'")
        for u in port_units:  # the same instances
            machine.wait_until_succeeds(f"systemctl is-active '{u}'", timeout=60)
        machine.succeed("systemctl is-active sos-unlock-devices && test ! -e /run/sos-unlock/devices")
        # The keyboard paired at the prompt works here too (its key), the older pairing isn't touched.
        assert "Test Keyboard handed over" in handover, handover
        machine.succeed("grep -q 00112233445566778899AABBCCDDEEFF /var/lib/bluetooth/B8:27:EB:00:00:01/E6:7A:00:00:2C:8E/info")
        machine.fail("test -e /var/lib/bluetooth/B8:27:EB:00:00:01/CC:F8:26:83:7B:AC")
        assert machine.succeed("stat -c %a /var/lib/bluetooth/B8:27:EB:00:00:01").strip() == "700"
  '';
}
