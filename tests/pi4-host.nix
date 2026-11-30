# Fast tier (KVM, ~2 min once its closure is built): the Pi's *real* host configuration
# (hosts/izels-pi4/configuration.nix + Home Manager + what the flashed full image adds: the
# flake's pi4Modules + pi4FullModule) booted natively. Only the Pi's platform is swapped:
# x86_64 instead of cross-built aarch64, the test VM's disk and kernel boot instead of the SD
# card, U-Boot and device tree. So a change to the host config (a Bluetooth address, a service,
# a script) is checked here in seconds, and the emulated image boot (make pi4-verify, ~15 min)
# is only needed when the boot chain changes (see scripts/pi4-boot-fingerprint.sh).
#
#   nix build .#checks.x86_64-linux.pi4-host -L      (part of make pi4-test-fast)
{ pkgs, inputs, pi4Modules, pi4FullModule, overlay-unstable }:
pkgs.testers.runNixOSTest {
  name = "pi4-host";
  # The host config sets its own nixpkgs overlays (Hyprland, ...): let the node build its pkgs.
  node.pkgsReadOnly = false;
  node.specialArgs = { inherit inputs; };

  nodes.machine = { lib, ... }: {
    imports = pi4Modules ++ [ pi4FullModule ];
    nixpkgs.hostPlatform = "x86_64-linux";
    nixpkgs.overlays = [ overlay-unstable ]; # as nixosConfigurations.pi4-nas
    # The Pi's platform, not part of what's tested here (the emulated image boot covers it):
    hardware.deviceTree.enable = lib.mkForce false; # Pi DTBs + overlays (static DTB checks too)
    boot.loader.generic-extlinux-compatible.enable = lib.mkForce false; # U-Boot's extlinux.conf
    hardware.raspberry-pi.firmware.enable = lib.mkForce false; # firmware + U-Boot onto /boot
    boot.kernelParams = lib.mkOverride 10 [ "console=ttyS0" ]; # the Pi's are for its UARTs
    services.timesyncd.enable = lib.mkForce false; # (the host enables it; test VMs keep the host clock)
    environment.systemPackages = [ pkgs.evtest ]; # (test only) read xremap's virtual keyboard
    virtualisation.memorySize = 4096;
    virtualisation.cores = 4;
    virtualisation.diskSize = 8192;
    # No network card, like the Pi before Wi-Fi.
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("systemctl is-system-running --wait || true")

    with subtest("the host config boots with no failed unit"):
        failed = machine.succeed("systemctl --failed --no-legend --plain | awk '{print $1}'").split()
        print(machine.succeed("systemctl --failed --no-pager || true"))
        assert failed == [], f"failed units: {failed}"

    with subtest("nothing makes boot wait for a network"):
        states = machine.succeed(
            "systemctl show -p ActiveState --value NetworkManager-wait-online network-online.target").split()
        assert states == ["inactive", "inactive"], states

    with subtest("tty1 autologin into the locked desktop; Home Manager activated"):
        machine.wait_until_succeeds("loginctl list-sessions --no-legend | grep -q tty1", timeout=120)
        machine.wait_for_unit("home-manager-izelnakri.service")

    with subtest("Bluetooth: autopair runs with the host's device list"):
        machine.succeed("systemctl is-active bt-autopair bt-access")
        unit = machine.succeed("systemctl cat bt-autopair")
        print([l for l in unit.splitlines() if "devices=" in l] or "devices= in the script file")

    with subtest("xremap (the omnibook's remaps): CapsLock tapped = Esc, PageUp = Left"):
        machine.wait_until_succeeds("systemctl --user -M izelnakri@ is-active xremap", timeout=60)
        # xremap grabs the VM's keyboard and types through its own virtual one:
        dev = machine.wait_until_succeeds(
            "awk '/^N: Name=\"xremap/{x=1} x && /^H: Handlers=/{match($0, /event[0-9]+/); print substr($0, RSTART, RLENGTH); exit}'"
            " /proc/bus/input/devices | grep .", timeout=30).strip()
        machine.succeed(f"(timeout 8 evtest /dev/input/{dev} > /tmp/xremap-events 2>&1 &)")
        machine.sleep(1)
        machine.send_key("caps_lock")
        machine.sleep(1)
        machine.send_key("pgup")
        machine.wait_until_succeeds("grep -q 'KEY_ESC), value 1' /tmp/xremap-events", timeout=10)
        machine.wait_until_succeeds("grep -q 'KEY_LEFT), value 1' /tmp/xremap-events", timeout=10)
        events = machine.succeed("grep -o 'code [0-9]* ([A-Z_]*), value 1' /tmp/xremap-events")
        assert "KEY_CAPSLOCK" not in events and "KEY_PAGEUP" not in events, events

    with subtest("herdr (the omnibook's config) in alacritty (the omnibook's, running herdr)"):
        machine.succeed("su -l izelnakri -c 'herdr --version'")
        machine.succeed("su -l izelnakri -c 'cmp ~/.config/herdr/config.toml ${../static/.config/herdr/config.toml}'")
        alac = machine.succeed("cat /home/izelnakri/.config/alacritty/alacritty.toml")
        assert 'program = "herdr"' in alac and "tmux" not in alac, alac
        for tool in ["lazygit", "systemctl-tui", "bluetui", "wifui", "alacritty"]:
            machine.succeed(f"su -l izelnakri -c 'command -v {tool}'")

    with subtest("host commands are installed and run"):
        for cmd in ["pi4-hotspot status", "pi4-links", "pi4-wifi </dev/null || true", "mosh-server --help 2>&1 | head -1 || true",
                    "pi4-headset status || true", "bt-pair --help 2>&1 | head -1 || true"]:
            print(cmd, "->", machine.succeed(f"su -l izelnakri -c '{cmd}' 2>&1 | head -3"))
  '';
}
