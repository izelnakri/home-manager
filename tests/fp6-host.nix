# The Fairphone 6+'s *real* configuration (hosts/fairphone-6-plus/configuration.nix) booted in a
# NixOS test VM, as pi4-host does the Pi's: only the phone's platform is swapped (sos.fp6.hardware:
# its kernel, device tree, firmware, remote processors), so the rest is checked without the phone:
# it boots with no failed unit, Phosh's session comes up, Waydroid's container runs, and SSH over
# the USB cable works end to end: the phone's USB gadget (NCM, 172.16.42.1) on a virtual USB
# controller (dummy_hcd), a "computer" (a network namespace) on its other end gets 172.16.42.2
# from the phone's DHCP and logs in.
#
#   phoneKernel = true (checks.fp6-host-phone-kernel): the phone's own kernel too (its source and
#   config: pkgs/fairphone-fp6), plus QEMU's virtio devices (a separate build: hours the first time
#   on the Pi; the compiler cache makes it mostly hits). What's still the phone's only: its device
#   tree and drivers (the screen, modem, Wi-Fi), checked on the phone itself (INSTALL.md).
#
#   nix build .#checks.aarch64-linux.fp6-host -L     on the Pi (KVM, native aarch64)
{ pkgs, inputs, overlay-unstable, phoneKernel ? false }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = if phoneKernel then "fp6-host-phone-kernel" else "fp6-host";
  node.pkgsReadOnly = false;
  node.specialArgs = { inherit inputs; };

  nodes.phone = { lib, ... }: {
    imports = [ ../hosts/fairphone-6-plus/configuration.nix ];
    nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
    nixpkgs.overlays = [ overlay-unstable ]; # as nixosConfigurations.fairphone-6-plus
    # The phone's platform, not what's tested here; or, with phoneKernel, its kernel and QEMU's devices:
    sos.fp6.hardware = phoneKernel;
    # The phone's zstd -19 is for its bootloader's ramdisk limit; QEMU has none, and -3 keeps a
    # changed initrd from costing the test a minute or two of compressing.
    boot.initrd.compressorArgs = lib.mkForce [ "-3" ];
    sos.fp6.kernelExtraConfig = lib.mkIf phoneKernel ''
      CONFIG_PCI=y
      CONFIG_PCI_HOST_GENERIC=y
      CONFIG_VIRTIO_MENU=y
      CONFIG_VIRTIO_PCI=y
      CONFIG_VIRTIO_MMIO=y
      CONFIG_VIRTIO_BLK=y
      CONFIG_VIRTIO_NET=y
      CONFIG_VIRTIO_CONSOLE=y
      CONFIG_VIRTIO_BALLOON=y
      CONFIG_VIRTIO_INPUT=y
      CONFIG_HW_RANDOM_VIRTIO=y
      CONFIG_SCSI_VIRTIO=y
      CONFIG_NET_9P=y
      CONFIG_NET_9P_VIRTIO=y
      CONFIG_9P_FS=y
      CONFIG_9P_FS_POSIX_ACL=y
      CONFIG_DRM_VIRTIO_GPU=y
      CONFIG_ARM_GIC=y
      CONFIG_RTC_DRV_PL031=y
      CONFIG_USB_DUMMY_HCD=m
    '';
    # (With the phone's kernel: no Qualcomm remote processors in a VM to serve.)
    systemd.services.tqftpserv.enable = lib.mkIf phoneKernel false;
    boot.kernelModules = lib.mkIf phoneKernel (lib.mkForce [ "libcomposite" ]);
    hardware.deviceTree.enable = lib.mkForce false;
    services.tzupdate.enable = lib.mkForce false; # (no internet in a test VM)
    time.timeZone = lib.mkForce "Europe/Istanbul";
    environment.systemPackages = [ pkgs.sshpass ];
    virtualisation.memorySize = 3072;
    virtualisation.cores = 4;
    virtualisation.diskSize = 8192;
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 2400; # the whole test, about twice a passing run
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    phone.wait_for_unit("multi-user.target")
    phone.succeed("systemctl is-system-running --wait || true")

    with subtest("the phone's config boots with no failed unit"):
        print(phone.succeed("uname -a"))
        print(phone.succeed("systemctl --failed --no-pager || true"))
        failed = phone.succeed("systemctl --failed --no-legend --plain | awk '{print $1}'").split()
        for u in failed:  # (why, right here: round 13's Home Manager failure said nothing else)
            print(phone.execute(f"journalctl -b -u {u} --no-pager -o cat | tail -n 40")[1])
        assert failed == [], f"failed units: {failed}"

    with subtest("Phosh: its session for izelnakri on the screen"):
        phone.wait_for_unit("phosh.service")
        # (By path: NixOS wraps both, so their process names are .phosh-wrapped, .phoc-wrapped.)
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phoc( |$)|phoc-wrapped'", timeout=180)
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phosh( |$)|phosh-wrapped'", timeout=180)
        # The on-screen keyboard (Stevia, sm.puri.OSK0): a phone without it can't type at all
        # (the first run logged "Unable to toggle OSK: ... not activatable" while it started).
        phone.wait_until_succeeds("pgrep -u izelnakri -f phosh-osk-stevia", timeout=180)
        phone.wait_until_succeeds(
            "su - izelnakri -c 'DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus busctl --user status sm.puri.OSK0' >/dev/null",
            timeout=60)
        # And it STAYS up (round 13, on the phone: Stevia 0.59 quit at once, "Failed to find all
        # Wayland globals, giving up", and was restarted 48 times; the checks above passed between
        # restarts). The same process 20 s later, its unit never restarted, nothing given up.
        user = "su - izelnakri -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus "
        pid = phone.succeed("pgrep -u izelnakri -of phosh-osk-stevia").strip()
        phone.sleep(20)
        assert phone.succeed("pgrep -u izelnakri -of phosh-osk-stevia").strip() == pid, "the on-screen keyboard restarted"
        restarts = phone.succeed(user + "systemctl --user show -p NRestarts --value mobi.phosh.OSK.service'").strip()
        assert restarts in ("0", ""), f"the on-screen keyboard was restarted {restarts} times"
        phone.fail("journalctl -b -o cat | grep -q 'Failed to find all Wayland globals'")
        phone.screenshot("phosh")

    with subtest("the clipboard: copy and paste in the session (wl-clipboard, as Waydroid's sync)"):
        # (exported: a plain VAR=... before a pipe reaches only its first command)
        wl = "su - izelnakri -c 'export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-0; "
        phone.succeed(wl + "echo -n izels-fp6-plus-clip | timeout 10 wl-copy'")
        assert phone.succeed(wl + "timeout 10 wl-paste --no-newline'") == "izels-fp6-plus-clip"

    with subtest("its name on the LAN: izels-fp6-plus.local (avahi), and Tailscale's daemon"):
        phone.wait_for_unit("avahi-daemon.service")
        phone.wait_until_succeeds("avahi-resolve-host-name -4 izels-fp6-plus.local | grep -q izels-fp6-plus", timeout=60)
        phone.wait_for_unit("tailscaled.service")

    with subtest("sos-session: Hyprland for a dock, then back to Phosh"):
        phone.succeed("touch /var/lib/sos-session/hyprland 2>/dev/null || (mkdir -p /var/lib/sos-session && touch /var/lib/sos-session/hyprland)")
        phone.succeed("systemctl stop phosh.service && systemctl start sos-hyprland.service")
        phone.wait_until_succeeds("pgrep -u izelnakri -f '(^|/)\\.?Hyprland(-wrapped)?( |$)'", timeout=120)
        phone.sleep(5)
        phone.succeed("systemctl is-active sos-hyprland.service")
        phone.screenshot("hyprland")
        phone.succeed("rm /var/lib/sos-session/hyprland && systemctl stop sos-hyprland.service && systemctl start phosh.service")
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phosh( |$)|phosh-wrapped'", timeout=180)

    with subtest("the Pi's goodies on the phone: its home (zsh, nvim, herdr), ~/Sync, the phone link, bt-pair"):
        phone.wait_for_unit("home-manager-izelnakri.service")
        phone.succeed("test -e /home/izelnakri/.zshrc", "test -d /home/izelnakri/.config/nvim",
                      "test -e /home/izelnakri/.config/herdr/config.toml")
        phone.succeed("su - izelnakri -c 'command -v nvim herdr fzf gh direnv >/dev/null'")
        phone.fail("su - izelnakri -c 'systemctl --user cat ironbar.service' >/dev/null 2>&1")  # (Phosh's bar, not ironbar)
        phone.wait_until_succeeds("systemctl is-active syncthing.service || systemctl --user -M izelnakri@ is-active syncthing.service", timeout=120)
        # (xremap: a user service. Was: "command -v xremap || systemctl cat xremap.service", a system lookup.)
        phone.succeed("command -v bt-pair", "test -e /etc/systemd/user/xremap.service")

    with subtest("the phone's modem stack: ModemManager answers, Calls and Chatty are there"):
        # (No modem in a VM: rmtfs belongs to the real phone. ModemManager runs and lists none.)
        phone.wait_for_unit("ModemManager.service")
        phone.succeed("mmcli -L")
        phone.succeed("command -v gnome-calls || command -v calls", "command -v chatty")

    with subtest("Waydroid: its container service runs"):
        phone.wait_for_unit("waydroid-container.service")
        phone.succeed("command -v waydroid")

    with subtest("SSH over the USB cable: gadget, DHCP, login (dummy_hcd)"):
        phone.succeed("modprobe dummy_hcd")
        phone.succeed("systemctl restart sos-fp6-usb-net")
        phone.wait_until_succeeds("ip -4 addr show usb0 | grep -q 172.16.42.1/24", timeout=30)
        # The computer's end: the host side of the same virtual cable (cdc_ncm), in its own
        # network namespace so it's a separate machine to the network stack.
        pc_if = phone.wait_until_succeeds(
            "for d in /sys/class/net/*; do [ \"$(basename $(readlink -f $d/device/driver 2>/dev/null) 2>/dev/null)\" = cdc_ncm ] && basename $d; done | grep .",
            timeout=60).strip()
        phone.succeed("ip netns add pc", f"ip link set {pc_if} netns pc", f"ip -n pc link set {pc_if} up", "ip -n pc link set lo up")
        phone.succeed(f"ip netns exec pc timeout 60 ${pkgs.dhcpcd}/bin/dhcpcd -4 -1 -B --nohook resolv.conf {pc_if} >&2 &")  # (its own: the phone has none)
        phone.wait_until_succeeds(f"ip -n pc -4 addr show {pc_if} | grep -q 172.16.42.2/24", timeout=60)
        out = phone.succeed(
            "ip netns exec pc sshpass -p testing ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
            "-o PubkeyAuthentication=no izelnakri@172.16.42.1 'hostname; id -un'")
        assert out.split() == ["izels-fp6-plus", "izelnakri"], out
  '';
}
