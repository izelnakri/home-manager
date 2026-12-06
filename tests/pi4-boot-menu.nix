# The boot menu (modules/raspberry-pi/boot-menu.nix) on a VM's screen, with a stand-in U-Boot
# menu file: it shows the generations (OCR), starts the running one by itself after the count,
# reboots into a GNOME entry for one boot only, and into an older generation for good; same
# from the command line (pi4-boot).
#
#   nix build .#checks.<system>.pi4-boot-menu -L
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "pi4-boot-menu";
  enableOCR = true;
  # Four boots and an OCR pass: past the default hour on a busy Pi.
  globalTimeout = 1800; # about twice a passing run (round 11; was 2 h: a hang ran 75 min)

  nodes.machine = { pkgs, ... }: {
    imports = [ ../modules/raspberry-pi/boot-menu.nix ];
    pi4.bootMenu.enable = true;
    pi4.bootMenu.extlinuxConf = "/var/lib/boot/extlinux/extlinux.conf";
    pi4.bootMenu.fontSize = 22; # big for OCR
    pi4.bootMenu.timeout = 30; # OCR in a VM takes seconds per look
    fonts.packages = [ pkgs.dejavu_fonts ]; # as nixpkgs' cage test (all default fonts: minutes of font scanning)
    virtualisation.memorySize = 1536;
    # Another disk to start (pi4-boot disk): a FIRMWARE FAT with a U-Boot menu, as sos.disk lays it out.
    virtualisation.emptyDiskImages = [ 256 ];
  };

  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    import shlex
    import time

    def conf_with(default):
        # What NixOS's extlinux builder writes: generation 3 is this VM (also nixos-default),
        # 3-gnome and 2 are other systems (their paths are never booted here).
        booted = machine.succeed("readlink -f /run/booted-system").strip()
        entries = [("nixos-default", "NixOS - Default", booted),
                   ("nixos-3-default", "NixOS - Configuration 3-default (2026-12-04 10:12 - 26.05)", booted),
                   ("nixos-3-gnome", "NixOS - Configuration 3-gnome (2026-12-04 10:12 - 26.05)", "/nix/store/gnome-3"),
                   ("nixos-2-default", "NixOS - Configuration 2-default (2026-12-02 18:40 - 26.05)", "/nix/store/system-2")]
        text = f"DEFAULT {default}\n\nTIMEOUT 50\n"
        for label, menu, path in entries:
            text += f"\nLABEL {label}\n  MENU LABEL {menu}\n  LINUX ../nixos/k\n  APPEND init={path}/init quiet\n"
        machine.succeed(f"mkdir -p /var/lib/boot/extlinux && printf %s {shlex.quote(text)} > /var/lib/boot/extlinux/extlinux.conf")

    def default():
        return machine.succeed("sed -n 's/^DEFAULT //p' /var/lib/boot/extlinux/extlinux.conf").strip()

    def menu_start():
        # (at boot it comes before getty, which holds tty1 otherwise)
        machine.succeed("systemctl stop getty@tty1 && systemctl start --no-block pi4-boot-menu")
        # The menu's first frame is up (it writes /run/pi4-boot-menu/drawn; the directory is new
        # each start), then a moment for foot's window to have the keyboard. (Was: foot's first
        # warning, then 2 s: on a slow VM the keys came before foot had the keyboard, and were lost.)
        machine.wait_until_succeeds("test -e /run/pi4-boot-menu/drawn", timeout=180)
        machine.sleep(2)

    def restarts(why, within=300):
        # The menu's pick restarts the VM (its reboot: QEMU ends). Bounded: wait_for_shutdown()
        # alone waited forever when a pick didn't take (round 11: 75 min, until stopped by hand).
        for _ in range(within):
            if machine.process is None or machine.process.poll() is not None:
                break
            time.sleep(1)
        else:
            print(machine.execute("journalctl -b -u pi4-boot-menu --no-pager | tail -40")[1])
            raise Exception(f"{why}: no restart within {within} s (the menu didn't take the pick?)")
        machine.wait_for_shutdown()

    def menu_seen():
        # OCR is slow in this VM (up to a minute, as long as the menu waits), so it only checks that
        # the menu is on the screen; the keys are tried on a fresh start of it.
        text = machine.get_screen_text()
        if "what to boot" not in text:
            print("OCR read:", text)
            print(machine.execute("journalctl -b -u pi4-boot-menu --no-pager | tail -40")[1])
            machine.screenshot("/build/menu-missing.png")  # kept with --keep-failed
            raise Exception("the boot menu never showed on the screen")
        machine.screenshot("menu")
        machine.wait_until_succeeds("systemctl show -p ActiveState --value pi4-boot-menu | grep -qx inactive", timeout=180)

    machine.start()
    # First boot has no stand-in menu file yet: the menu has nothing to show and lets the boot go on.
    machine.wait_for_unit("multi-user.target")
    conf_with("nixos-default")

    with subtest("pi4-boot lists the entries, the running one and the next one"):
        out = machine.succeed("pi4-boot")
        print(out)
        assert "Hyprland" in out and "GNOME" in out and "running, next" in out, out

    with subtest("untouched, the menu starts the running one after the count"):
        menu_start()
        machine.wait_until_succeeds("systemctl show -p ActiveState --value pi4-boot-menu | grep -qx inactive", timeout=90)
        assert default() == "nixos-default", default()
        machine.fail("journalctl -u pi4-boot-menu | grep -q Rebooting")

    with subtest("on the screen; Down + Enter: GNOME, this boot only"):
        menu_start()
        menu_seen()
        menu_start()
        machine.send_key("down")
        machine.sleep(1)
        machine.send_key("ret")
        restarts("Down + Enter: GNOME")
        machine.start()
        machine.wait_for_unit("multi-user.target")
        # This boot was GNOME's (in a real boot); the next is Hyprland again.
        machine.succeed("journalctl -b -1 -u pi4-boot-menu | grep -q 'Rebooting into nixos-3-gnome'")
        assert default() == "nixos-default", default()

    with subtest("an older generation stays the default (a rollback)"):
        menu_start()
        machine.send_key("down")
        machine.send_key("down")
        machine.sleep(1)
        machine.send_key("ret")
        restarts("Down, Down, Enter: the older one")
        machine.start()
        machine.wait_for_unit("multi-user.target")
        assert default() == "nixos-2-default", default()

    with subtest("from SSH: pi4-boot use 3 goes back to the newest"):
        machine.execute("pi4-boot use 3 >&2 &")
        restarts("pi4-boot use 3")
        machine.start()
        machine.wait_for_unit("multi-user.target")
        assert default() == "nixos-default", default()

    with subtest("someone in `pi4-boot menu` over SSH: the screen's count waits; their pick ends it"):
        menu_start()
        # (pi4-boot menu locks it while it runs; a stand-in that holds the lock, as its own unit: a
        #  background job of the test shell doesn't outlive the command)
        machine.succeed("touch /run/pi4-boot-menu/hold && chmod 644 /run/pi4-boot-menu/hold")
        machine.succeed("systemd-run --unit=ssh-menu flock /run/pi4-boot-menu/hold ${pkgs.coreutils}/bin/sleep 600")
        machine.sleep(45)  # past the 30 s count
        if machine.succeed("systemctl show -p ActiveState --value pi4-boot-menu").strip() != "activating":  # (a oneshot, running)
            print(machine.execute("ls -la /run/pi4-boot-menu; systemctl status ssh-menu; journalctl -b -u pi4-boot-menu --no-pager | tail -30")[1])
            raise Exception("the screen's menu didn't wait for the one over SSH")
        machine.succeed("touch /run/pi4-boot-menu/done")  # Enter on the running one, over SSH
        machine.wait_until_succeeds("systemctl show -p ActiveState --value pi4-boot-menu | grep -qx inactive", timeout=30)
        machine.succeed("systemctl stop ssh-menu")
        assert default() == "nixos-default", default()

    with subtest("another disk: listed, and started right away (kexec, here with PSCI CPUs)"):
        # Its U-Boot menu starts this same system, with a mark to see it came from there.
        machine.succeed("${pkgs.dosfstools}/bin/mkfs.vfat -n FIRMWARE_T /dev/vdb && mkdir -p /mnt && mount /dev/vdb /mnt")
        machine.succeed("mkdir -p /mnt/extlinux /mnt/nixos && cp /run/booted-system/kernel /mnt/nixos/k && cp /run/booted-system/initrd /mnt/nixos/i")
        machine.succeed("printf 'DEFAULT t\\n\\nLABEL t\\n  LINUX ../nixos/k\\n  INITRD ../nixos/i\\n  APPEND %s sos.test=kexec\\n' \"$(cat /proc/cmdline)\" > /mnt/extlinux/extlinux.conf && umount /mnt")
        out = machine.succeed("pi4-boot")
        print(out)
        assert "vdb" in out and "pi4-boot disk /dev/vdb" in out, out
        machine.execute("pi4-boot disk /dev/vdb >&2 &")
        machine.connected = False  # (as nixpkgs' kexec test: the same VM, a new kernel)
        machine.connect()
        machine.wait_for_unit("multi-user.target")
        machine.succeed("grep -q sos.test=kexec /proc/cmdline")
  '';
}
