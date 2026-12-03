# NixOS VM test (KVM, ~1 min): bt-access end to end with two emulated Bluetooth controllers.
#
#   nix build .#checks.x86_64-linux.bt-access -L
#
# BlueZ's btvirt emulates two controllers on one virtual radio: hci0 is "the Pi" (bt-access
# takes the first adapter), hci1 plays "the phone". The phone pairs during the window (no
# code), gets trusted, opens the serial console over RFCOMM and logs in with the password.
# Also: the name, the SPP + NAP records, pan0 + DHCP, and bt-visible reopening the window.
{ pkgs }:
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
  name = "bt-access";

  nodes.machine = { ... }: {
    imports = [ ../../modules/raspberry-pi/bt-access.nix ];
    pi4.bluetooth.access.enable = true;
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

  testScript = ''
    import re

    machine.wait_for_unit("bt-access.service")
    machine.wait_until_succeeds("bluetoothctl list | grep -c Controller | grep -q 2", timeout=60)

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

    with subtest("the phone pairs without a code during the window and becomes trusted"):
        machine.succeed("btmgmt --index 1 power on")
        out = machine.succeed(f"btmgmt --index 1 pair -c 3 -t 0 {pi} 2>&1")
        print(out)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Paired: yes'", timeout=30)
        machine.wait_until_succeeds(f"bluetoothctl info {ph} | grep -q 'Trusted: yes'", timeout=30)

    with subtest("serial console: login prompt, password, a shell as izelnakri"):
        print(machine.succeed(f"${phone} {ph} {pi} 22"))
        machine.succeed("journalctl -u bt-access | grep -q 'console session for'")

    with subtest("bt-visible reopens the window"):
        machine.succeed("systemctl kill --signal=USR1 bt-access.service")
        machine.wait_until_succeeds("journalctl -u bt-access | grep -q 'pairing without a code again'", timeout=30)
        machine.succeed("test -e /run/bt-access/window")  # what bt-autopair and the dashboard read
  '';
}
