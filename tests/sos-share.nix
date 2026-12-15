# Fast tier (KVM, ~2-3 min): sos-share between two VMs ("pi", "omnibook") on a network standing in
# for the USB-C cable. lan-mouse runs headless (its dummy input backends): pairing over SSH puts
# each machine's key on the other, lan-mouse follows sos-route's address, input on/off is
# remembered. Audio: the Pi's sound goes to the Omnibook over ROC, through the firewall rule
# that only lets the cable's network (and Tailscale) in.
#
#   nix build .#checks.x86_64-linux.sos-share -L      (part of make pi4-test-fast)
{ pkgs, overlay-unstable }:
let
  node = host: peer: side: { lib, ... }: {
    imports = [ ../modules/sos-route.nix ../modules/sos-share.nix ];
    _module.args.inputs = { };
    nixpkgs.overlays = [ overlay-unstable ]; # pkgs.unstable: lan-mouse 0.11 where the channel has 0.10
    networking.hostName = lib.mkForce host;
    networking.interfaces.eth1.ipv4.addresses = [ { address = "10.45.0.${toString (if host == "pi" then 1 else 2)}"; prefixLength = 24; } ];
    sos.route.peers.${peer} = [ { route = "usb"; tier = 1; address = "10.45.0.${toString (if host == "pi" then 2 else 1)}"; } ];
    sos.share = { enable = true; user = "izelnakri"; peers.${peer} = side; };
    services.openssh.enable = true;
    services.pipewire = { enable = true; pulse.enable = true; };
    users.users.izelnakri = { isNormalUser = true; linger = true; uid = 1000; };
    environment.systemPackages = [ pkgs.pulseaudio ];
  };
in
pkgs.testers.runNixOSTest {
  # VMs, not systemd-nspawn containers (tried 2026-12-14, on the phone): there the store belongs to
  # a mapped user, so sudo's PAM check, ssh's config-ownership check and CUPS's all refuse it; past
  # those (setpriv, no systemd ssh proxy), the SSH pairing still never reached the other machine.
  # KVM on the Pi.
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-share";
  node.pkgsReadOnly = false; # the nodes add pkgs.unstable (overlay-unstable)
  nodes.pi = node "pi" "omnibook" "left";
  nodes.omnibook = node "omnibook" "pi" "right";

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    def as_user(m, cmd):
        return m.succeed(f"sudo -u izelnakri XDG_RUNTIME_DIR=/run/user/1000 {cmd}")

    start_all()
    for m in (pi, omnibook):
        m.wait_for_unit("lan-mouse.service", "izelnakri")
        m.wait_until_succeeds("test -s /home/izelnakri/.config/lan-mouse/lan-mouse.pem", timeout=60)
    # sos-share pair goes over SSH: the Pi's user key on the Omnibook (as `ssh-copy-id` would).
    as_user(pi, "sh -c 'ssh-keygen -q -t ed25519 -N \"\" -f ~/.ssh/id_ed25519 && printf \"StrictHostKeyChecking accept-new\\n\" > ~/.ssh/config'")
    key = pi.succeed("cat /home/izelnakri/.ssh/id_ed25519.pub")
    omnibook.succeed(f"install -d -o izelnakri -m 700 /home/izelnakri/.ssh && echo '{key}' > /home/izelnakri/.ssh/authorized_keys && chown izelnakri /home/izelnakri/.ssh/authorized_keys")
    omnibook.wait_for_unit("sshd.service")

    with subtest("pair: each machine's key authorized on the other"):
        print(as_user(pi, "sos-share pair omnibook"))
        pi_key = as_user(pi, "sos-share fingerprint").strip()
        omni_key = as_user(omnibook, "sos-share fingerprint").strip()
        omnibook.succeed(f"grep -q '{pi_key}' /home/izelnakri/.config/lan-mouse/config.toml")
        pi.succeed(f"grep -q '{omni_key}' /home/izelnakri/.config/lan-mouse/config.toml")

    with subtest("lan-mouse follows sos-route: the peer's cable address"):
        pi.wait_until_succeeds("sos-route get omnibook | grep -q '^usb 10.45.0.2$'", timeout=30)
        pi.wait_until_succeeds("sudo -u izelnakri XDG_RUNTIME_DIR=/run/user/1000 lan-mouse cli list | grep -q 10.45.0.2", timeout=30)

    with subtest("input on: active, and remembered in its config"):
        print(as_user(pi, "sos-share input on omnibook"))
        as_user(pi, "lan-mouse cli list | grep 'omnibook' | grep -q 'active: true'")
        pi.succeed("grep -q 'activate_on_startup = true' /home/izelnakri/.config/lan-mouse/config.toml")
        print(as_user(pi, "sos-share status"))

    with subtest("audio to the Omnibook: over the cable, through the firewall"):
        print(as_user(pi, "sos-share audio to omnibook"))
        as_user(pi, "sh -c 'pactl get-default-sink | grep -qx to-omnibook'")
        as_user(omnibook, "sh -c 'pactl list short modules | grep -q module-roc-source'")
        as_user(pi, "sh -c 'timeout 5 pacat --playback < /dev/urandom || true'")
        omnibook.succeed("iptables -nvxL nixos-fw | awk '/10.45.0.0\\/24.*10001:10003/ { exit !($1 > 0) }'")

    with subtest("audio off: back here"):
        as_user(pi, "sos-share audio off")
        as_user(pi, "sh -c '! pactl list short modules | grep -q module-roc-sink'")
  '';
}
