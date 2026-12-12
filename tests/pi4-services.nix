# Fast tier (KVM, ~2 min): the Pi's services and Home Manager on a native x86_64 VM, same
# modules as the image (modules/raspberry-pi/*, home/pi4.nix), minus the Pi hardware.
#
#   nix build .#checks.x86_64-linux.pi4-services -L      (or: make pi4-test-fast)
#
# Catches what used to need a 15 min emulated boot of the image: units that fail at boot
# (e.g. a dependency pulling in NetworkManager-wait-online), tty1 autologin, Home Manager
# activation, the shell + `sd diag`, Tailscale's join staying idle without a key, the
# dashboard idle without a panel, Bluetooth services up. The emulated image boot
# (make run-pi4) is then only needed for the boot chain, kernel, DTB and image layout.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "pi4-services";

  nodes.machine = { lib, ... }: {
    imports = [
      ../modules/raspberry-pi/audio.nix
      ../modules/raspberry-pi/bt-autopair.nix
      ../modules/raspberry-pi/bt-access.nix
      ../modules/raspberry-pi/bt-keepalive.nix
      ../modules/raspberry-pi/desktop-session.nix
      ../modules/raspberry-pi/vnc.nix
      ../modules/raspberry-pi/mhs-screen.nix
      ../modules/raspberry-pi/tailscale-join.nix
      ../modules/raspberry-pi/remote.nix
      inputs.home-manager.nixosModules.home-manager
    ];
    _module.args.inputs = inputs;

    # As in hosts/izels-pi4/configuration.nix:
    networking.hostName = "izels-pi4";
    networking.networkmanager.enable = true; # no network in the VM: like a Pi before Wi-Fi
    programs.zsh.enable = true;
    environment.pathsToLink = [ "/share/zsh" ];
    users.users.izelnakri = {
      isNormalUser = true;
      password = "testing";
      shell = pkgs.zsh;
      extraGroups = [ "wheel" "networkmanager" ];
    };
    sos.bluetooth.autoPair = [ "E6:7A:00:00:2C:8E" ];
    sos.bluetooth.access.enable = true;
    sos.desktop.alwaysOn = true;
    sos.vnc.enable = true;
    pi4.screen.enable = true;
    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      backupFileExtension = "before-home-manager";
      extraSpecialArgs = { inherit inputs; };
      users.izelnakri = import ../home/pi4.nix;
    };
    virtualisation.memorySize = 2048;
    # No network card, like a Pi before Wi-Fi: units that wait for a network must not fail.
    # (The test driver talks to the VM over a virtio console, not the network.)
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    machine.wait_for_unit("multi-user.target")
    # Judge failures only once boot has settled: no jobs left (a unit can still be counting down
    # its timeout at multi-user.target, e.g. NetworkManager-wait-online: 60 s).
    machine.succeed("systemctl is-system-running --wait || true")
    machine.wait_for_unit("home-manager-izelnakri.service")

    with subtest("nothing makes boot wait for a network (fails on slow boots without Wi-Fi)"):
        # Natively NetworkManager settles in seconds, so a wait-online that *would* time out on
        # the Pi (or the emulated VM) still succeeds here: assert it isn't started at all.
        states = machine.succeed(
            "systemctl show -p ActiveState --value NetworkManager-wait-online network-online.target").split()
        wanting = machine.succeed("systemctl list-dependencies --reverse --plain --no-legend network-online.target")
        assert states == ["inactive", "inactive"], f"boot waits for a network: {states}; wanted by:\n{wanting}"

    with subtest("no unit failed at boot"):
        failed = machine.succeed("systemctl --failed --no-legend --plain | awk '{print $1}'").split()
        assert failed == [], f"failed units: {failed}"

    with subtest("tty1 logs in by itself (locked-desktop autologin)"):
        machine.wait_until_succeeds("loginctl list-sessions --no-legend | grep -q tty1", timeout=60)

    with subtest("Home Manager: zsh config, prompt, sd diag"):
        link = machine.succeed("readlink /home/izelnakri/.zshrc")
        assert "home-manager-files" in link, link
        # A real login (su -l: clean environment, like SSH or the console), no controlling tty.
        code, out = machine.execute(
            "setsid -w su -l izelnakri -c \"TERM=dumb zsh -i -c 'sd diag all --quick'\" </dev/null 2>&1")
        print(out)
        assert code == 0, f"sd diag exit {code}"
        for section in ["== system", "== cpu", "== disk", "== network", "== access"]:
            assert section in out, f"{section} missing from sd diag:\n{out}"

    with subtest("Tailscale: no key on the card -> join skipped, not failed"):
        machine.wait_for_unit("tailscaled.service")
        out = machine.succeed("systemctl show tailscale-join -p ConditionResult -p ActiveState")
        assert "ConditionResult=no" in out, out

    with subtest("dashboard idle without a panel; Bluetooth services up"):
        assert "failed" not in machine.execute("systemctl is-failed sos-dashboard")[1]
        machine.succeed("systemctl is-active bt-autopair bt-access")
        machine.succeed("stat -c '%a %G' /run/sos-dashboard/last | grep -qx '3733 sos-dashboard-last'")
  '';
}
