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
    # The test VM forces videoDrivers to [ "modesetting" ] (qemu-vm.nix, mkVMOverride), which took
    # DisplayLink out with it: no evdi, a dlm.service with no program (round 15). The phone's own
    # list, at a higher priority still, so the dock subtest checks the real thing.
    services.xserver.videoDrivers = lib.mkOverride 9 [ "displaylink" "modesetting" ];
    # The test network's interface has its address from the test framework; NetworkManager tried
    # DHCP on it (none there), gave up after ~4 min and took that address away, and avahi had
    # nothing left to answer on (round 15: .local failed whenever the run got there late).
    networking.networkmanager.unmanaged = [ "interface-name:eth1" ];
    virtualisation.memorySize = 3072;
    # On the hot Pi (throttled to 600 MHz-1.3 GHz) this VM took >6 min to boot, and systemd gave up on
    # the test console after its 90 s device timeout ("Timed out waiting for device /dev/hvc0"):
    # no backdoor, no test. Devices may take as long as the boot does.
    systemd.settings.Manager.DefaultDeviceTimeoutSec = lib.mkForce "20min"; # (the test framework sets its own)
    # Open (2026-12-13, five diagnostic runs on the Pi): the backdoor never starts because udevd
    # never gets to /dev/hvc0's event. udevd isn't stuck: every 3 s its rules check says "Udev rules
    # need reloading" (12-17 reloads in 11-20 min) and each reload re-reads all 115 rule files
    # through the store's virtiofs at 0.3-2.5 s a file (kernel stack: fuse request_wait_answer
    # under ovl_flush/fuse_file_ioctl). Not the cause: an event storm (0 events in 5 s), a frozen
    # cgroup, a lock, the writable store overlay (off: the same), 4 vs 2 vCPUs (the same). Next: why
    # the rule files' stat changes between checks here (the /etc overlay over the virtiofs store?
    # its st_ino/st_dev/mount id); the phone itself, without virtiofs, doesn't do it.
    virtualisation.cores = 4;
    virtualisation.diskSize = 8192;
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 2400; # the whole test, about twice a passing run
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    # The driver gives the VM's shell 300 s (10 x 30) to appear; this VM on the throttled Pi (no
    # heatsink, 80 °C trip) took longer ("Shell did not start in time"). Its own boot line first
    # (with DefaultDeviceTimeoutSec above, so the console device can't time out first):
    phone.start()
    phone.wait_for_console_text("Started backdoor.service", timeout=1200)
    phone.wait_for_unit("multi-user.target")
    # Bounded: on the Pi (no KVM speed to spare, throttled when hot) the boot's last jobs can take
    # longer than the command's own 600 s (2026-12-13); each part is waited for below anyway.
    # Was: phone.succeed("systemctl is-system-running --wait || true")
    phone.succeed("timeout 120 systemctl is-system-running --wait || true")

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
        # (300 s: a loaded Pi gives the VM 30-50 % steal time; Phosh came up in 4-5 min then.)
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phoc( |$)|phoc-wrapped'", timeout=300)
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phosh( |$)|phosh-wrapped'", timeout=300)
        # The on-screen keyboard (Stevia, sm.puri.OSK0): a phone without it can't type at all
        # (the first run logged "Unable to toggle OSK: ... not activatable" while it started).
        phone.wait_until_succeeds("pgrep -u izelnakri -f phosh-osk-stevia", timeout=300)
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
        # Screen modes under Phosh (round 15, modules/sos-display.nix): its user service, through
        # phoc's output protocol (wlr-randr), and a mode set on the VM's screen ("other" budget).
        phone.wait_until_succeeds(user + "systemctl --user is-active sos-display-modes.service'", timeout=60)
        phone.wait_until_succeeds("journalctl -b -o cat | grep -q 'sos-display-modes: wlr'", timeout=60)
        phone.wait_until_succeeds("journalctl -b -o cat | grep -qE '^[A-Za-z0-9-]+: [0-9]+x[0-9]+@[0-9.]+ \\(other, wlr\\)'", timeout=60)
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
        # The Pi's config (round 15: the dock's desktop), not Hyprland's own; no config errors.
        phone.succeed("journalctl -b --no-pager | grep -q 'Hyprland on .* with /etc/hypr/hyprland.lua'")  # (its login session owns its output, not the unit)
        phone.succeed("test \"$(readlink -f /etc/hypr/hyprland.lua)\" = \"$(readlink -f ${../hosts/izels-pi4/files/hyprland.lua})\"")
        # (user: the session's runtime dir and bus, as the Phosh checks; a bare `su -` has neither.)
        phone.wait_until_succeeds(user + "systemctl --user is-active ironbar.service'", timeout=90)
        # Screen modes under Hyprland: hyprland.lua starts it (its output goes nowhere the journal
        # sees, so: the process, following Hyprland's events).
        phone.wait_until_succeeds("pgrep -u izelnakri -f 'bin/sos-display-modes'", timeout=60)
        phone.screenshot("hyprland")
        phone.succeed("rm /var/lib/sos-session/hyprland && systemctl stop sos-hyprland.service && systemctl start phosh.service")
        phone.wait_until_succeeds("pgrep -u izelnakri -f '/phosh( |$)|phosh-wrapped'", timeout=180)

    with subtest("the Pi's goodies on the phone: its home (zsh, nvim, herdr), ~/Sync, the phone link, bt-pair"):
        phone.wait_for_unit("home-manager-izelnakri.service")
        phone.succeed("test -e /home/izelnakri/.zshrc", "test -d /home/izelnakri/.config/nvim",
                      "test -e /home/izelnakri/.config/herdr/config.toml")
        phone.succeed("su - izelnakri -c 'command -v nvim herdr fzf gh direnv >/dev/null'")
        # ironbar: there for Hyprland on a dock, never running under Phosh (it would draw over its bar).
        # (Was: phone.fail("su - izelnakri -c 'systemctl --user cat ironbar.service' ..."): no unit at all.)
        phone.fail("su - izelnakri -c 'systemctl --user is-active ironbar.service'")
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

    with subtest("speed: the Wi-Fi country of the time zone, compressed swap (round 15)"):
        phone.succeed("timedatectl set-timezone Europe/Istanbul")
        phone.wait_until_succeeds("iw reg get | grep -q '^country TR'", timeout=60)  # (wifi-country.path: /etc changed)
        phone.succeed("timedatectl set-timezone Europe/Berlin")
        phone.wait_until_succeeds("iw reg get | grep -q '^country DE'", timeout=60)
        phone.succeed("swapon --noheadings --show=NAME | grep -q zram")

    with subtest("the dock: evdi's screen, DisplayLinkManager sandboxed, awake while a dock is in (round 15)"):
        phone.succeed("lsmod | grep -q '^evdi'")
        phone.wait_until_succeeds("ls -d /sys/class/drm/card*-DVI-I-*", timeout=60)  # (initial_device_count=1)
        # The dock (the one thing emulated, tests/lib/fake-displaylink.py): DisplayLink's interface
        # on the virtual controller, where the cable's gadget was. Then all of it is the phone's
        # own: udev gives the device to DisplayLink's group and starts the manager, and the phone
        # holds off sleep until it's unplugged.
        phone.succeed("echo > /sys/kernel/config/usb_gadget/sos/UDC || true")
        phone.succeed(
            "g=/sys/kernel/config/usb_gadget/dock; mkdir -p $g/strings/0x409 $g/configs/c.1 $g/functions/ffs.dock"
            " && echo 0x17e9 > $g/idVendor && echo 0x6006 > $g/idProduct && echo 'DisplayLink (emulated)' > $g/strings/0x409/product"
            " && ln -s $g/functions/ffs.dock $g/configs/c.1/ && mkdir -p /dev/usb-ffs/dock && mount -t functionfs dock /dev/usb-ffs/dock")
        phone.succeed("${pkgs.python3}/bin/python3 ${./lib/fake-displaylink.py} /dev/usb-ffs/dock > /tmp/dock.log 2>&1 &")
        phone.wait_until_succeeds("grep -q ready /tmp/dock.log", timeout=30)
        phone.succeed("ls /sys/class/udc | head -1 > /sys/kernel/config/usb_gadget/dock/UDC")
        # (grep -l, not a loop ending in a failed test: the driver's shell has pipefail.)
        dev = phone.wait_until_succeeds(
            "d=$(dirname \"$(grep -lx 17e9 /sys/bus/usb/devices/*/idVendor | head -1)\") && [ \"$d\" != . ]"
            " && printf '/dev/bus/usb/%03d/%03d' $(cat $d/busnum) $(cat $d/devnum)",
            timeout=30).strip()
        # (Waited for: the node is root's until udev has run its rules on it.)
        phone.wait_until_succeeds(f"udevadm settle; [ \"$(stat -c %G {dev})\" = displaylink ]", timeout=30)
        phone.wait_until_succeeds("systemd-inhibit --list --no-pager | grep -q sos-dock", timeout=30)
        # DisplayLinkManager, started by udev: its own user, no capabilities, no homes, no IP. Read
        # off the running process in one go (it may restart: this dock never answers it).
        phone.wait_until_succeeds(
            "p=$(systemctl show -p MainPID --value dlm.service); [ \"$p\" != 0 ]"
            " && [ \"$(stat -c %U /proc/$p)\" != root ]"
            " && grep -Eq '^CapEff:[[:space:]]+0+$' /proc/$p/status"
            " && ! nsenter -t $p -m ls /home/izelnakri >/dev/null 2>&1", timeout=60)
        assert phone.succeed("systemctl show -p IPAddressDeny --value dlm.service").strip() != ""
        phone.succeed("echo > /sys/kernel/config/usb_gadget/dock/UDC")
        phone.wait_until_fails("systemd-inhibit --list --no-pager | grep -q sos-dock", timeout=30)
  '';
}
