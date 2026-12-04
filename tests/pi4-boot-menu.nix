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
  globalTimeout = 2 * 3600;

  nodes.machine = { pkgs, ... }: {
    imports = [ ../modules/raspberry-pi/boot-menu.nix ];
    pi4.bootMenu.enable = true;
    pi4.bootMenu.extlinuxConf = "/var/lib/boot/extlinux/extlinux.conf";
    pi4.bootMenu.fontSize = 22; # big for OCR
    pi4.bootMenu.timeout = 30; # OCR in a VM takes seconds per look
    fonts.packages = [ pkgs.dejavu_fonts ]; # as nixpkgs' cage test (all default fonts: minutes of font scanning)
    virtualisation.memorySize = 1536;
  };

  testScript = ''
    import shlex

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
        t = machine.succeed("date +%s").strip()
        machine.succeed("systemctl stop getty@tty1 && systemctl start --no-block pi4-boot-menu")
        # foot's first words once its window is up (it warns about what cage doesn't offer):
        machine.wait_until_succeeds(f"journalctl -b --since=@{t} | grep -q 'compositor does not implement'", timeout=120)
        machine.sleep(2)  # its first frame

    def menu_seen():
        # OCR is slow in this VM (up to a minute, as long as the menu waits), so it only checks that
        # the menu is on the screen; the keys are tried on a fresh start of it.
        if "what to boot" not in machine.get_screen_text():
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
        machine.wait_for_shutdown()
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
        machine.wait_for_shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        assert default() == "nixos-2-default", default()

    with subtest("from SSH: pi4-boot use 3 goes back to the newest"):
        machine.execute("pi4-boot use 3 >&2 &")
        machine.wait_for_shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        assert default() == "nixos-default", default()
  '';
}
