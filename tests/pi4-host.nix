# Fast tier (KVM, ~2 min once its closure is built): the Pi's *real* host configuration
# (hosts/izels-pi4/configuration.nix + Home Manager + what the flashed full image adds: the
# flake's pi4Modules + pi4FullModule) booted natively. Only the Pi's platform is swapped:
# the test VM's disk and kernel boot instead of the SD
# card, U-Boot and device tree. So a change to the host config (a Bluetooth address, a service,
# a script) is checked here in seconds, and the emulated image boot (make pi4-verify, ~15 min)
# is only needed when the boot chain changes (see scripts/pi4-boot-fingerprint.sh).
#
#   nix build .#checks.aarch64-linux.pi4-host -L     on the Pi itself (KVM, native aarch64)
#   nix build .#checks.x86_64-linux.pi4-host -L      on an x86 machine
{ pkgs, inputs, pi4Modules, pi4FullModule, overlay-unstable }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "pi4-host";
  # The host config sets its own nixpkgs overlays (Hyprland, ...): let the node build its pkgs.
  node.pkgsReadOnly = false;
  node.specialArgs = { inherit inputs; };

  nodes.machine = { lib, ... }: {
    imports = pi4Modules ++ [ pi4FullModule ];
    nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; # x86_64, or aarch64 on the Pi itself
    nixpkgs.overlays = [ overlay-unstable ]; # as nixosConfigurations.izels-pi4
    # The Pi's platform, not part of what's tested here (the emulated image boot covers it):
    hardware.deviceTree.enable = lib.mkForce false; # Pi DTBs + overlays (static DTB checks too)
    boot.loader.generic-extlinux-compatible.enable = lib.mkForce false; # U-Boot's extlinux.conf
    hardware.raspberry-pi.firmware.enable = lib.mkForce false; # firmware + U-Boot onto /boot
    boot.kernelParams = lib.mkOverride 10 [ "console=ttyS0" ]; # the Pi's are for its UARTs
    services.timesyncd.enable = lib.mkForce false; # (the host enables it; test VMs keep the host clock)
    environment.systemPackages = [ pkgs.evtest pkgs.tmux ]; # (test only) read xremap's virtual keyboard; a terminal for zsh
    # (test only) Hyprland needs OpenGL ES; this VM's GPU has no 3D (virtio-gpu without virgl), so
    # Mesa's software renderer (llvmpipe) draws instead, and the desktop runs here as on the Pi.
    # Round 13: without it Hyprland exited at once and the tty1 login restarted it forever.
    environment.variables.LIBGL_ALWAYS_SOFTWARE = "1";
    virtualisation.memorySize = 4096;
    virtualisation.cores = 4;
    virtualisation.diskSize = 8192;
    # No network card, like the Pi before Wi-Fi.
    virtualisation.qemu.networkingOptions = lib.mkForce [ ];
  };

  globalTimeout = 2400; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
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

    # Hyprland up on tty1 and STAYING up (the same process 15 s later), behind its lock screen.
    # (Was only: a tty1 session exists; that passed with no desktop at all.)
    # (By command line: NixOS wraps both, their process names are .Hyprland-wrapp, .hyprlock-wrapp.)
    # The compositor itself: start-hyprland runs it with --watchdog-fd (round 13: the short
    # `Hyprland --version-json` probe it runs first matched too, and was gone 15 s later).
    hypr = "pgrep -u izelnakri -of '(^|/)\\.?Hyprland(-wrapped)? --watchdog-fd'"
    def desktop_up(when):
        machine.wait_until_succeeds("loginctl list-sessions --no-legend | grep -q tty1", timeout=180)
        # The tty1 login starts Hyprland (start-hyprland, its watchdog) with the real config, and
        # Hyprland's own validator accepts that config (a config error: no desktop on the Pi).
        machine.wait_until_succeeds("pgrep -u izelnakri -f start-hyprland", timeout=240)
        out = machine.succeed("su - izelnakri -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) Hyprland --verify-config --config /etc/hypr/hyprland.lua' 2>&1 | tail -n 5")
        assert "config ok" in out, f"Hyprland's config ({when}): {out}"
        # Up and STAYING up: the same process 15 s later (the software renderer above, in the VM).
        machine.wait_until_succeeds(hypr, timeout=240)
        pid = machine.succeed(hypr).strip()
        before = machine.succeed("ps -eo pid,ppid,lstart,args | grep -iE 'hypr|login|agetty' | grep -v grep")
        machine.sleep(15)
        if machine.execute(hypr)[1].strip() != pid:  # (gone, or another one: both a failure)
            print("== before\n" + before + "\n== after\n" + machine.succeed("ps -eo pid,ppid,lstart,args | grep -iE 'hypr|login|agetty' | grep -v grep; loginctl list-sessions --no-pager; for f in /run/user/1000/hypr/*/hyprland.log; do echo \"== $f\"; tail -n 25 $f; done; echo == ~/.hyprland.log; tail -n 30 ~izelnakri/.hyprland.log; journalctl -b --no-pager -o cat | grep -iE 'hyprland|aquamarine|tty1|drm' | tail -25"))
            # Why: Hyprland's own log (the tty1 login writes it), crashes, who waits for it.
            print(machine.execute("tail -n 60 ~izelnakri/.hyprland.log; for f in /run/user/1000/hypr/*/hyprland.log; do echo \"== $f\"; grep -iE \"err|crit|fail|egl|gles|render|backend|drm|abort\" $f | tail -n 40; done; ls -la ~izelnakri/.cache/hyprland 2>&1 | tail -3; "
                                  "tail -n 40 ~izelnakri/.cache/hyprland/hyprlandCrashReport*.txt 2>/dev/null; coredumpctl list --no-pager 2>&1 | tail -5; "
                                  "journalctl -b --no-pager -o cat | grep -B2 -A2 'waiting for Hyprland' | tail -12")[1])
            raise AssertionError(f"Hyprland restarted ({when})")
        machine.wait_until_succeeds("pgrep -u izelnakri -f '(^|/)\\.?hyprlock(-wrapped)?( |$)'", timeout=120)

    with subtest("tty1 autologin into the locked desktop; Home Manager activated"):
        desktop_up("cold boot")
        machine.wait_for_unit("home-manager-izelnakri.service")

    # Early (round 13, fail fast): the riskiest check of a new generation, before the long tail.
    with subtest("started as the unlock system starts it (soft-reboot): the desktop comes back"):
        # Round 13: generation 10 hung after the unlock system's "Starting ...", on the Pi only;
        # this test had only ever booted it cold. The same hand-over here: soft-reboot into this
        # very system with the unlock system's markers (modules/raspberry-pi/encryption.nix).
        machine.succeed("mkdir -p /run/sos-unlock && touch /run/sos-unlock/handed-over /run/sos-unlock/devices /run/sos-unlock-started")
        machine.execute("systemctl soft-reboot >/dev/null 2>&1 &")
        machine.connected = False  # (the same VM and kernel, a new userspace: reconnect)
        machine.connect()
        machine.wait_for_unit("multi-user.target", timeout=300)
        assert machine.succeed("systemctl show -P SoftRebootsCount").strip() == "1"
        failed = machine.succeed("systemctl --failed --no-legend --plain | awk '{print $1}'").split()
        assert failed == [], f"failed after the soft-reboot: {failed}"
        desktop_up("after a soft-reboot")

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
        # The Pi's config = the omnibook's + the Pi's status bar/layout (home/pi4.nix herdrToml):
        # the omnibook's keys must be in it.
        herdr_cfg = machine.succeed("cat /home/izelnakri/.config/herdr/config.toml")
        assert 'prefix = "ctrl+a"' in herdr_cfg, herdr_cfg
        alac = machine.succeed("cat /home/izelnakri/.config/alacritty/alacritty.toml")
        assert "herdr" in alac and "tmux" not in alac, alac
        # All in one login shell (each login ~13 s here). (Was: one `su -l` per tool.)
        tools = ["lazygit", "systemctl-tui", "bluetui", "wifui", "alacritty"]
        machine.succeed("su -l izelnakri -c '" + "; ".join(f"command -v {t} >/dev/null || {{ echo missing: {t}; exit 1; }}" for t in tools) + "'")

    with subtest("zsh: vim's keys (zsh-vi-mode), each new line in insert mode"):
        # The user's own zsh (their .zshrc) in a terminal (tmux: test only), keys typed one by one.
        # Round 11: after a command run from normal mode, the next prompt was in normal mode too
        # (the plugin's default), so `echo` typed there became e + ch: the line began "o".
        import time
        # The session from a real login (its zsh gets the user's login environment); the rest
        # through the same tmux socket without a login each time (each `su -l` took ~13 s here:
        # the zsh polls below were minutes). (Was: tm = "su -l izelnakri -c '... tmux -L t {}'")
        machine.succeed("su -l izelnakri -c 'TERM=xterm-256color tmux -L t new-session -d -s z -x 120 -y 20 zsh -i'")
        tm = "runuser -u izelnakri -- env TERM=xterm-256color TMUX_TMPDIR=/tmp tmux -L t {}"
        # Its prompt (user@host); if it never comes, what the terminal shows instead.
        for _ in range(120):
            if "izelnakri@" in machine.succeed(tm.format("capture-pane -p -t z")):
                break
            time.sleep(1)
        else:
            print(machine.succeed(tm.format("capture-pane -p -t z") + "; " + tm.format("list-panes -t z -F '#{pane_current_command} #{pane_dead}'") + "; ps -u izelnakri -o pid,etime,args | head -20"))
            raise Exception("no zsh prompt within 2 min")
        def keys(*ks):
            for k in ks:
                machine.succeed(tm.format(f"send-keys -t z {k}"))
                time.sleep(0.3)
        def edit(steps, want):
            machine.succeed(tm.format("send-keys -t z C-c")); time.sleep(0.5)
            machine.succeed(tm.format('send-keys -t z -l "echo alpha beta gamma"')); time.sleep(0.3)
            keys(*steps, "Enter"); machine.sleep(1)
            screen = machine.succeed(tm.format("capture-pane -p -t z"))
            lines = [l.rstrip() for l in screen.splitlines() if l.strip() and "izelnakri@" not in l]
            assert lines and lines[-1] == want, (steps, want, screen)
        for steps, want in [
            (["Escape", "b", "d", "w"], "alpha beta"),             # back a word, delete it
            (["Escape", "0", "w", "c", "i", "w", "X"], "X beta gamma"),  # change inner word
            (["Escape", "b", "b", "d", "a", "w"], "alpha gamma"),  # delete a word (text object)
            (["Escape", "2", "b", "i", "Z"], "alpha Zbeta gamma"),  # a count, insert
            (["Escape", "h", "h", "x"], "alpha beta gama"),        # move, delete a char
            (["Escape", "B", "D"], "alpha beta"),                  # to line end
        ]:
            edit(steps, want)  # (each one right after the last, run from normal mode: insert again)
        machine.succeed(tm.format("kill-server"))

    with subtest("web: the start page, dashboard, desktop and shell under *.izels-pi4"):
        machine.wait_for_unit("caddy.service")
        machine.wait_for_unit("ttyd.service")
        machine.wait_for_unit("sos-dashboard-web.service")
        # (to files first: grep -q stops reading early and curl then fails with "write error")
        machine.succeed("curl -sf -o /tmp/start http://izels-pi4/ && grep -q dashboard.izels-pi4 /tmp/start")
        machine.wait_until_succeeds("curl -sf -o /tmp/dash.png http://dashboard.izels-pi4/landscape.png", timeout=60)
        machine.succeed("curl -sf -o /tmp/term http://shell.izels-pi4/ && grep -qi ttyd /tmp/term")
        loc = machine.succeed("curl -s -o /dev/null -w '%{redirect_url}' http://desktop.izels-pi4/")
        assert "vnc.html?autoconnect=true" in loc, loc

    with subtest("a phone on the Pi's Bluetooth network gets an address and the internet through it"):
        # BlueZ adds each phone's bnep link to the pan0 bridge; a veth into pan0 is that link, with
        # "the phone" in its own network namespace. "The internet" is another namespace behind an
        # uplink with no route back to the phone's subnet: replies only come through the Pi's NAT.
        machine.wait_for_unit("bt-pan.service")
        machine.succeed(
            "ip netns add internet && ip link add up0 type veth peer name inet0 netns internet",
            "nmcli device set up0 managed no",  # the uplink is ours, not NetworkManager's
            "ip addr add 192.0.2.2/24 dev up0 && ip link set up0 up && ip route add default via 192.0.2.1",
            "ip -n internet addr add 192.0.2.1/24 dev inet0 && ip -n internet link set inet0 up",
            "ip netns add phone && ip link add bnep9 type veth peer name ph0 netns phone",
            "ip link set bnep9 master pan0 && ip link set bnep9 up && ip -n phone link set ph0 up",
        )
        machine.succeed("ip netns exec internet ${pkgs.socat}/bin/socat TCP-LISTEN:8080,fork,reuseaddr SYSTEM:'echo hello-from-the-internet' >/dev/null 2>&1 &")
        lease = machine.succeed(
            "ip netns exec phone ${pkgs.busybox}/bin/udhcpc -i ph0 -n -q -t 10 -s ${pkgs.busybox}/default.script 2>&1")
        print(lease)
        machine.succeed("ip -n phone -4 addr show ph0 | grep -q 'inet 10.44.0.'")
        assert "10.44.0.1" in machine.succeed("ip -n phone route show default"), "gateway: the Pi"
        # `mosh izels-pi4` from the phone: the Pi (its DNS server, from the lease) answers its name.
        out = machine.succeed("ip netns exec phone ${pkgs.busybox}/bin/nslookup -type=a izels-pi4 10.44.0.1")
        addrs = [l.split()[-1] for l in out.split("izels-pi4", 1)[1].splitlines() if l.startswith("Address")]
        assert addrs == ["10.44.0.1"], out  # only it (not the Pi's /etc/hosts: 127.0.0.2)
        machine.succeed("ip netns exec phone ping -c 2 -W 3 192.0.2.1")
        out = machine.succeed("ip netns exec phone ${pkgs.socat}/bin/socat -u -T 10 TCP:192.0.2.1:8080 STDOUT")
        assert "hello-from-the-internet" in out, out
        machine.succeed("ip route del default via 192.0.2.1")  # the next subtest has its own uplink

    with subtest("a phone's USB tethering: the Pi goes online by itself"):
        # A phone with USB tethering on is a USB network adapter (RNDIS or CDC NCM) with a DHCP
        # server behind it. Here: its drivers exist, and a new Ethernet link with the phone's DHCP
        # behind it (a veth; QEMU's emulated USB adapter never got DHCP through) goes online.
        machine.succeed("modinfo rndis_host cdc_ncm cdc_ether >/dev/null")
        machine.succeed(
            "ip netns add usbphone && ip link add usb0 type veth peer name phone0 netns usbphone",
            "ip -n usbphone addr add 192.168.42.129/24 dev phone0 && ip -n usbphone link set phone0 up",
            "ip netns exec usbphone ${pkgs.dnsmasq}/bin/dnsmasq --conf-file=/dev/null --interface=phone0"
            " --bind-interfaces --port=0 --dhcp-range=192.168.42.10,192.168.42.50,1h"
            " --dhcp-option=option:router,192.168.42.129 --pid-file=/run/usbphone-dnsmasq.pid",
            # NetworkManager leaves veths alone by default (containers); a phone's adapter is a
            # real Ethernet device, which it manages.
            "ip link set usb0 up && nmcli device set usb0 managed yes",
        )
        machine.wait_until_succeeds("ip -4 route show default | grep -q 'via 192.168.42.129 dev usb0'", timeout=90)
        # sos-uplink sees it: the phone's link, online (its "internet": a web server on the phone's
        # side), then not online once that's gone; and the one line the unlock prompt shows.
        machine.succeed(
            "mkdir -p /tmp/www && echo ok > /tmp/www/ok",
            "ip netns exec usbphone ${pkgs.busybox}/bin/httpd -f -p 8080 -h /tmp/www >/dev/null 2>&1 & echo $! > /tmp/httpd.pid",
        )
        up = "SOS_UPLINK_URL=http://192.168.42.129:8080/ok sos-uplink"
        machine.wait_until_succeeds(f"{up} > /tmp/up; grep -E 'usb0.*online' /tmp/up", timeout=30)
        assert machine.succeed(f"{up} --line").startswith("Online"), machine.succeed(f"{up} --line")
        machine.succeed("kill $(cat /tmp/httpd.pid)")
        out = machine.succeed(up)
        assert "NO internet" in out, out
        assert machine.succeed(f"{up} --line").startswith("Not online"), out

    with subtest("a phone on USB: its tools run on this CPU, its tethering after Wi-Fi, SSH from it"):
        # Round 13: gnirehtet's nixpkgs wrapper called an x86_64 adb: on the Pi every install
        # failed and no phone ever got the Pi's internet (sos-unlock's phone is an adb stand-in,
        # so only the real tools, run here on the real CPU, catch that).
        machine.succeed("adb version")
        gn = machine.succeed("systemctl show -p ExecStart --value sos-phone-internet | grep -o '/nix/store/[^ ;]*/bin/gnirehtet' | head -1").strip()
        machine.succeed(f"adb=$(sed -n \"s/^export ADB='\\(.*\\)'$/\\1/p\" {gn}); [ -n \"$adb\" ] && $adb version")
        # The phone's own tethering ranks after Wi-Fi (700 > 600), and NetworkManager checks links
        # for internet, so a phone without any never takes the Pi's (round 13: metric 100 did).
        conf = machine.succeed("NetworkManager --print-config")
        assert "match-device=driver:rndis_host,driver:ipheth" in conf and "ipv4.route-metric=700" in conf, conf
        assert "uri=http://nmcheck.gnome.org/check_network_status.txt" in conf, conf
        # SSH with a password from the phone's network while its link is up (Android numbers it
        # anew each time): the dispatcher's file for usb0 (the "phone" above), sshd's answer.
        script = machine.succeed("grep -l sos-phone-tether -r /etc/NetworkManager/dispatcher.d/ | head -1").strip()
        sshd_t = "sshd -T -C addr={},user=izelnakri,host=phone,laddr=192.168.42.10,lport=22 | grep -i '^passwordauthentication'"
        assert machine.succeed(sshd_t.format("192.168.42.129")).split()[1] == "no"
        machine.succeed(f"SOS_TETHER_DRIVER=rndis_host {script} usb0 up")
        machine.succeed("grep -q 'Match Address 192.168.42.0/24' /run/sos-phone-tether/usb0.conf")
        assert machine.succeed(sshd_t.format("192.168.42.129")).split()[1] == "yes"
        assert machine.succeed(sshd_t.format("192.0.2.9")).split()[1] == "no"
        machine.succeed(f"SOS_TETHER_DRIVER=rndis_host {script} usb0 down")
        assert machine.succeed(sshd_t.format("192.168.42.129")).split()[1] == "no"
        machine.succeed(f"SOS_TETHER_DRIVER=veth {script} usb0 up")  # another driver: untouched
        machine.fail("test -e /run/sos-phone-tether/usb0.conf")
        machine.succeed("systemctl is-active sshd")

    with subtest("host commands are installed and run"):
        # Installed and answering: the VM has no Wi-Fi/Bluetooth hardware, so a command may say so
        # and exit non-zero (sos-hotspot: "no Wi-Fi device"); it must not be missing or crash.
        # All in one login shell (each login ~13 s here), each one's first lines after a marker.
        # (Was: one `su -l izelnakri -c '<cmd>'` per command.)
        cmds = ["sos-hotspot status", "sos-links", "sos-wifi </dev/null", "mosh-server --help",
                "sos-headset status", "bt-pair --help", "sos-tether status", "scrcpy --version", "adb version"]
        import shlex
        script = "; ".join(f"echo '@@ {c}'; ({c}) 2>&1 | head -3" for c in cmds)
        _, all_out = machine.execute("su -l izelnakri -c " + shlex.quote(script))
        for part in all_out.split("@@ ")[1:]:
            cmd, _, out = part.partition("\n")
            print(cmd, "->", out.strip())
            assert out.strip() and "not found" not in out and "No such file" not in out, f"{cmd}: {out}"
        assert all_out.count("@@ ") == len(cmds), all_out

    with subtest("the browser desktop asks for a login over an encrypted connection"):
        machine.wait_until_succeeds("ss -ltn | grep -q 127.0.0.1:5901", timeout=120)
        # Listening comes a moment before it answers (it waits for the desktop): ask until it does.
        for _ in range(20):
            out = machine.succeed("(printf 'RFB 003.008\\n'; sleep 2) | timeout 6 ${pkgs.websocat}/bin/websocat -b --protocol binary ws://127.0.0.1:5901/ | od -An -tu1")
            nums = [int(n) for n in out.split()]
            if len(nums) > 13:
                break
            machine.sleep(3)
        else:
            raise Exception(f"wayvnc-web never offered its security types: {nums}")
        offered = nums[13:13 + nums[12]]  # after "RFB 003.008\n": a count, then the security types
        assert 5 in offered and 1 not in offered and 2 not in offered, f"RSA-AES only, not None/VNC: {offered}"

    with subtest("the Wi-Fi country follows the time zone (tzupdate's, or one set by hand)"):
        for zone, country in [("Europe/Istanbul", "TR"), ("Europe/Madrid", "ES")]:
            machine.succeed(f"timedatectl set-timezone {zone}")
            machine.wait_until_succeeds(f"${pkgs.iw}/bin/iw reg get | grep -q 'country {country}:'", timeout=30)

    # Its login screen itself is a manual check (MANUAL-TESTS "Boot menu and GNOME"): here
    # Hyprland already holds the screen, so switching to GNOME would never show GDM.
    with subtest("GNOME, the second boot entry, boots into GDM"):
        units = machine.succeed("readlink -f /run/current-system/specialisation/gnome").strip() + "/etc/systemd/system"
        target = machine.succeed(f"readlink {units}/default.target").strip()
        assert target == "graphical.target", target
        # (graphical.target itself wants display-manager.service: systemd's own unit)
        machine.succeed(f"grep -q gdm {units}/display-manager.service")
  '';
}
