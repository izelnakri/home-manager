# NixOS VM test (KVM, ~2 min): sos-dashboard as the image runs it (modules/raspberry-pi/mhs-screen.nix),
# drawing on the VM's framebuffer instead of the SPI panel.
#
#   nix build .#checks.x86_64-linux.sos-dashboard -L
#
# A user logs in and types a command in zsh; the dashboard must list them with that command,
# draw on the screen (OCR finds the name), keep its sandbox, and the zsh hook must keep each
# user's command file private and refuse a file someone else planted.
{ pkgs }:
pkgs.testers.runNixOSTest {
  imports = [ ../../tests/lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-dashboard";
  enableOCR = true;

  nodes.machine = { lib, ... }: {
    imports = [ ../../modules/raspberry-pi/mhs-screen.nix ];
    pi4.screen.enable = true;
    programs.zsh.enable = true;
    users.users.alice = { isNormalUser = true; password = "testing"; shell = pkgs.zsh; };
    users.users.mallory = { isNormalUser = true; password = "testing"; shell = pkgs.zsh; };
    # No SPI panel here: draw on the VM's own screen, started at boot instead of by udev.
    systemd.services.sos-dashboard = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = lib.mkForce "${pkgs.callPackage ./. { }}/bin/sos-dashboard --name dashtest --fb /dev/fb0";
    };
    # Big-enough console font isn't needed; keep the kernel console quiet over the dashboard.
    boot.kernelParams = [ "quiet" "vt.global_cursor_default=0" ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ../../tests/lib/limits.py}
    machine.wait_for_unit("sos-dashboard.service")
    machine.wait_until_succeeds("journalctl -u sos-dashboard | grep -q 'framebuffer'", timeout=60)

    with subtest("a login session and its last command reach the dashboard"):
        # A real PAM login (logind session) that stays open.
        machine.succeed("systemd-run --unit alice-session -p PAMName=login -p User=alice sleep 600")
        # What zsh's preexec does when alice types a command interactively.
        machine.succeed("su - alice -c \"zsh -i -c '_sos_dashboard_preexec \\\"cargo build --release\\\"'\"")
        out = machine.succeed("stat -c '%a %U %G' /run/sos-dashboard/last/alice")
        assert out.split() == ["640", "alice", "sos-dashboard-last"], out
        machine.fail("su - mallory -c 'cat /run/sos-dashboard/last/alice'")
        print(machine.wait_until_succeeds(
            "sos-dashboard --print --once | grep -E 'user alice sessions 1 .*last-command \"cargo build --release\"'",
            timeout=30))

    with subtest("a file planted under someone else's name is never written or shown"):
        machine.succeed("su - mallory -c 'echo fake > /run/sos-dashboard/last/bob; chmod 666 /run/sos-dashboard/last/bob'")
        machine.succeed("useradd -m -s ${pkgs.zsh}/bin/zsh bob")
        machine.succeed("su - bob -c \"zsh -i -c '_sos_dashboard_preexec secret-command'\"")
        assert machine.succeed("cat /run/sos-dashboard/last/bob").strip() == "fake"

    with subtest("it draws on the screen"):
        machine.screenshot("dashboard")
        print(machine.get_screen_text())
        machine.wait_for_text("dashtest", timeout=120)  # the title (izels-pi4 also appears in a hint)

    with subtest("sandboxed: no root, read-only system"):
        uid = machine.succeed("systemctl show -p MainPID --value sos-dashboard | xargs -I{} stat -c %u /proc/{}").strip()
        assert uid != "0", uid
        machine.succeed("systemctl show sos-dashboard -p ProtectSystem | grep -q strict")
  '';
}
