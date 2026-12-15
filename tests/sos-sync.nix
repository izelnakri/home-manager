# Fast tier (KVM, ~2 min): sos.sync between two VMs. `sos-sync pair` over SSH makes each trust the
# other and share ~/Sync; a file written on one shows up on the other, both ways; paused, nothing
# moves until it resumes. No relays.
#
#   nix build .#checks.x86_64-linux.sos-sync -L      (part of make pi4-test-fast)
{ pkgs }:
let
  node = name: { lib, ... }: {
    imports = [ ../modules/sync.nix ];
    networking.hostName = lib.mkForce name;
    sos.sync.enable = true;
    services.openssh.enable = true;
    users.users.izelnakri = { isNormalUser = true; uid = 1000; };
  };
in
pkgs.testers.runNixOSTest {
  # VMs, not systemd-nspawn containers (tried 2026-12-14, on the phone): there the store belongs to
  # a mapped user, so sudo's PAM check, ssh's config-ownership check and CUPS's all refuse it; past
  # those (setpriv, no systemd ssh proxy), the SSH pairing still never reached the other machine.
  # KVM on the Pi.
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-sync";
  nodes.pi = node "pi";
  nodes.omnibook = node "omnibook";

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    def user(m, cmd):
        return m.succeed(f"sudo -u izelnakri {cmd}")

    start_all()
    for m in (pi, omnibook):
        m.wait_for_unit("syncthing.service")
        m.wait_until_succeeds("test -d /home/izelnakri/Sync", timeout=60)  # sos-sync init made it
    user(pi, "sh -c 'ssh-keygen -q -t ed25519 -N \"\" -f ~/.ssh/id_ed25519 && printf \"StrictHostKeyChecking accept-new\\n\" > ~/.ssh/config'")
    key = pi.succeed("cat /home/izelnakri/.ssh/id_ed25519.pub")
    omnibook.succeed(f"install -d -o izelnakri -m 700 /home/izelnakri/.ssh && echo '{key}' > /home/izelnakri/.ssh/authorized_keys && chown izelnakri /home/izelnakri/.ssh/authorized_keys")
    omnibook.wait_for_unit("sshd.service")

    with subtest("pair over SSH: each trusts the other, ~/Sync shared"):
        print(user(pi, "sos-sync pair omnibook"))
        pi.wait_until_succeeds("sudo -u izelnakri sos-sync | grep -q 'omnibook: connected'", timeout=120)
        print(user(pi, "sos-sync"))

    with subtest("a file on the Pi shows up on the Omnibook, and back"):
        user(pi, "sh -c 'echo from-pi > ~/Sync/a.txt'")
        omnibook.wait_until_succeeds("grep -q from-pi /home/izelnakri/Sync/a.txt", timeout=120)
        user(omnibook, "sh -c 'echo from-omnibook > ~/Sync/b.txt'")
        pi.wait_until_succeeds("grep -q from-omnibook /home/izelnakri/Sync/b.txt", timeout=120)

    with subtest("paused: nothing moves; resumed: it catches up"):
        user(pi, "sos-sync pause")
        user(pi, "sh -c 'echo while-paused > ~/Sync/c.txt'")
        omnibook.sleep(20)
        omnibook.fail("test -e /home/izelnakri/Sync/c.txt")
        user(pi, "sos-sync resume")
        omnibook.wait_until_succeeds("grep -q while-paused /home/izelnakri/Sync/c.txt", timeout=120)

    with subtest("no relays, the web page on localhost only"):
        pi.succeed("grep -q '<relaysEnabled>false</relaysEnabled>' /home/izelnakri/.config/syncthing/config.xml")
        pi.succeed("ss -ltn | grep -q '127.0.0.1:8384'")
  '';
}
