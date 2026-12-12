# NixOS VM test (KVM, ~1 min): bt-access end to end with two emulated Bluetooth controllers.
#
#   nix build .#checks.x86_64-linux.bt-access -L
#
# BlueZ's btvirt emulates two controllers on one virtual radio: hci0 is "the Pi" (bt-access
# takes the first adapter), hci1 plays "the phone". In the window bt-visible opens it pairs
# without a code, gets trusted, opens the serial console over RFCOMM and logs in with the
# password; after a restart (as after boot) it can't pair without a code. Also: the name, the
# SPP + NAP records, pan0 + DHCP.
# And the other way round, the Pi on a phone's internet (sos-tether, NetworkManager's Bluetooth
# network client): hci1 plays a Pi and the Pi's own Bluetooth network (hci0) plays the phone's
# "Bluetooth tethering", the same NAP service.
{ pkgs, inputs }:
let
  # btvirt is built by BlueZ's --enable-testing but never installed.
  btvirt = pkgs.bluez.overrideAttrs (old: {
    pname = "bluez-btvirt";
    configureFlags = (old.configureFlags or [ ]) ++ [ "--enable-testing" ];
    doCheck = false;
    postInstall = (old.postInstall or "") + ''
      install -Dm755 emulator/btvirt $out/bin/btvirt
    '';
  });
  # "The phone" logs in over the serial console: reads until a prompt, answers it.
  # "The phone" logs in over the serial console through an RFCOMM socket, like a terminal app
  # (a /dev/rfcomm tty would echo the Pi's output back to it): reads until a prompt, answers it.
  phone = pkgs.writers.writePython3 "phone-serial-login" { } ''
    import select
    import socket
    import sys
    import time

    phone_addr, pi_addr, channel = sys.argv[1], sys.argv[2], int(sys.argv[3])
    s = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_STREAM,
                      socket.BTPROTO_RFCOMM)
    s.bind((phone_addr, 0))
    s.connect((pi_addr, channel))
    seen = ""


    def expect(needle, timeout=30):
        global seen
        end = time.time() + timeout
        while needle not in seen:
            left = end - time.time()
            if left <= 0:
                sys.exit(f"timed out waiting for {needle!r}; got {seen!r}")
            if select.select([s], [], [], left)[0]:
                chunk = s.recv(4096)
                if not chunk:
                    sys.exit(f"connection closed; got {seen!r}")
                seen += chunk.decode(errors="replace")
        print(seen, flush=True)


    def send(line):
        s.sendall((line + "\r").encode())


    expect("login:")
    send("izelnakri")
    expect("assword:")
    send("testing")
    expect("$")  # the shell prompt: typing earlier is flushed by login
    send("echo LOGGED-IN-AS-$(id -un)")
    expect("LOGGED-IN-AS-izelnakri")
    s.close()
  '';
in
pkgs.testers.runNixOSTest {
  imports = [ ../../tests/lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "bt-access";

  nodes.machine = { ... }: {
    imports = [ ../../modules/raspberry-pi/bt-access.nix ../../modules/raspberry-pi/remote.nix ../../modules/raspberry-pi/bt-autopair.nix ];
    _module.args.inputs = inputs;
    networking.networkmanager.enable = true; # sos-tether's (remote.nix: sos-tether, sos-netd)
    sos.bluetooth.access.enable = true;
    # The unlock system's setting (hosts/izels-pi4/unlock.nix): the last subtest switches to it.
    specialisation.open-pairing.configuration.sos.bluetooth.access.openPairing = true;
    users.users.izelnakri = {
      isNormalUser = true;
      password = "testing";
    };
    boot.kernelModules = [ "hci_vhci" ];
    environment.systemPackages = [ pkgs.bluez btvirt ];
    # Two linked virtual controllers, before bluetoothd looks for adapters.
    systemd.services.btvirt = {
      wantedBy = [ "bluetooth.service" ];
      before = [ "bluetooth.service" ];
      serviceConfig.ExecStart = "${btvirt}/bin/btvirt -l2";
      # Give the kernel a moment to register both hci devices.
      serviceConfig.ExecStartPost = "${pkgs.coreutils}/bin/sleep 2";
    };
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ../../tests/lib/limits.py}
    import re

    machine.wait_for_unit("bt-access.service")
    # The emulated controllers answer from a user-space program (btvirt): on a busy host the
    # kernel's 2 s reset timeout can run out during boot ("hci0: Opcode 0x0c03 failed: -110"),
    # leaving one controller. Start them again then.
    for attempt in range(3):
        code, _ = machine.execute(
            "timeout 30 sh -c 'until [ \"$(bluetoothctl list | grep -c Controller)\" = 2 ]; do sleep 1; done'")
        if code == 0:
            break
        machine.succeed("systemctl restart btvirt bluetooth bt-access")
    else:
        raise Exception("the two emulated controllers never came up")

    def addr(hci):
        out = machine.succeed(f"btmgmt --index {hci} info")
        m = re.search(r"addr ([0-9A-F:]{17})", out)
        assert m, out
        return m.group(1)

    pi, ph = addr(0), addr(1)
    print(f"pi={pi} phone={ph}")

    with subtest("the Pi is visible as izels-pi4 with a serial console and Bluetooth networking"):
        machine.wait_until_succeeds(f"bluetoothctl show {pi} | grep -q 'Alias: izels-pi4'", timeout=30)
        show = machine.succeed(f"bluetoothctl show {pi}")
        print(show)
        assert "Discoverable: yes" in show and "Pairable: yes" in show, show
        assert "00001101-" in show, "Serial Port Profile not registered"
        assert "00001116-" in show, "NAP not registered"
        machine.succeed("ip -4 addr show pan0 | grep -q 10.44.0.1/24")

    with subtest("bt-visible: the phone pairs without a code and becomes trusted"):
        machine.fail("test -e /run/bt-access/window")  # none after boot (checked at the end)
        machine.succeed("btmgmt --index 1 power on")
        machine.succeed("systemctl kill --signal=USR1 bt-access.service")  # what bt-visible does
        machine.wait_until_succeeds("journalctl -u bt-access | grep -q 'bt-visible: pairing without a code'", timeout=30)
        machine.succeed("test -e /run/bt-access/window")  # what bt-autopair and the dashboard read
        out = machine.succeed(f"btmgmt --index 1 pair -c 3 -t 0 {pi} 2>&1")
        print(out)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=30)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Trusted: yes'", timeout=30)

    with subtest("serial console: login prompt, password, a shell as izelnakri"):
        print(machine.succeed(f"${phone} {ph} {pi} 22"))
        machine.succeed("journalctl -u bt-access | grep -q 'console session for'")

    with subtest("sos-tether: on a phone's internet over Bluetooth, and off again"):
        # hci1's side learns the services of what it paired with (btmgmt pairs without asking).
        dev = "/org/bluez/hci1/dev_" + pi.replace(":", "_")
        machine.execute(f"busctl call org.bluez {dev} org.bluez.Device1 Connect")
        machine.wait_until_succeeds(f"busctl get-property org.bluez {dev} org.bluez.Device1 UUIDs | grep -qi 00001116-", timeout=30)
        machine.wait_until_succeeds(f"nmcli -g BLUETOOTH.CAPABILITIES dev show {pi} | grep -q NAP", timeout=60)
        print(machine.succeed("sos-tether on"))
        machine.wait_until_succeeds("sos-tether status | grep -q '^on'", timeout=30)
        # The address and route came from the "phone's" DHCP (bt-pan's dnsmasq, 10.44.0.10-50):
        out = machine.succeed("nmcli -g IP4.ADDRESS,IP4.GATEWAY dev show " + pi)
        print(out)
        assert "10.44.0." in out and "10.44.0.1" in out, out
        machine.succeed("sos-tether off")
        machine.wait_until_succeeds("sos-tether status | grep -qx off", timeout=30)

    # Last: in these emulated radios (one bluetoothd plays both sides) a serial session after a
    # refused pairing loses its link within seconds; MANUAL-TESTS checks that order on a real phone.
    with subtest("after boot (a restart here) nothing pairs without a code: nobody accepts on the Pi"):
        machine.succeed("systemctl restart bt-access")
        machine.wait_until_succeeds("journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -p InvocationID --value bt-access)"
                                    " | grep -q 'accept on the Pi'", timeout=30)
        machine.fail("test -e /run/bt-access/window")
        # Both sides forget the pairing ("Forget device"; btmgmt's unpair leaves bluetoothd's record).
        for hci, addr in [("hci0", ph), ("hci1", pi)]:
            dev = f"/org/bluez/{hci}/dev_" + addr.replace(":", "_")
            machine.succeed(f"busctl call org.bluez /org/bluez/{hci} org.bluez.Adapter1 RemoveDevice o {dev}")
        machine.wait_until_fails(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=30)
        # The Pi asks a human (bt-pair-prompt) and, unanswered, refuses after 25 s.
        print(machine.execute(f"timeout 60 btmgmt --index 1 pair -c 3 -t 0 {pi} 2>&1")[1])
        machine.fail(f"bluetoothctl info {ph} | grep -q 'Paired: yes'")

    # The unlock system: nobody can accept on a Pi whose disk is locked (round 5: the Fairphone
    # couldn't pair). There any phone pairs and is trusted, no window to open, nobody accepting.
    with subtest("openPairing: any phone pairs, nobody accepting"):
        machine.succeed("/run/booted-system/specialisation/open-pairing/bin/switch-to-configuration test")
        machine.wait_until_succeeds("test -e /run/bt-access/window", timeout=60)
        machine.succeed("systemctl is-active bt-access")
        # (The refused try above left the phone side half-paired: "Already Paired". Forget it.)
        for hci, addr in [("hci0", ph), ("hci1", pi)]:
            dev = f"/org/bluez/{hci}/dev_" + addr.replace(":", "_")
            machine.execute(f"busctl call org.bluez /org/bluez/{hci} org.bluez.Adapter1 RemoveDevice o {dev}")
        machine.execute(f"btmgmt --index 1 unpair {pi}; btmgmt --index 0 unpair {ph}")
        print(machine.execute(f"timeout 60 btmgmt --index 1 pair -c 3 -t 0 {pi} 2>&1")[1])
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=30)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Trusted: yes'", timeout=30)

    # Any keyboard in pairing mode, on a machine that lists none (sos.bluetooth.autoPair = [ ]):
    # bt-autopair runs with open pairing and pairs it by itself. hci1 plays the keyboard now.
    with subtest("openPairing: a keyboard in pairing mode is paired by itself, none listed"):
        machine.succeed("systemctl is-active bt-autopair")
        for hci, addr in [("hci0", ph), ("hci1", pi)]:
            dev = f"/org/bluez/{hci}/dev_" + addr.replace(":", "_")
            machine.execute(f"busctl call org.bluez /org/bluez/{hci} org.bluez.Adapter1 RemoveDevice o {dev}")
        machine.execute(f"btmgmt --index 1 unpair {pi}; btmgmt --index 0 unpair {ph}")
        machine.wait_until_fails(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=30)
        # Peripheral/keyboard (class 0x0540), findable and bondable: "pairing mode".
        machine.succeed("btmgmt --index 1 class 5 64", "btmgmt --index 1 connectable on",
                        "btmgmt --index 1 bondable on", "btmgmt --index 1 discov on")
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=120)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Trusted: yes'", timeout=30)
        # (logged once bluetoothctl's pair returns: up to its 30 s timeout)
        machine.wait_until_succeeds(f"journalctl -u bt-autopair | grep -q 'paired {ph}'", timeout=90)
  '';
}
