# NixOS VM test (KVM, ~1 min): Monado's VITURE driver end to end, no glasses needed.
#
#   nix build .#checks.x86_64-linux.monado-viture -L
#
# A virtual USB device with a VITURE One's ids (dummy_hcd + the g_zero gadget, 35ca:1011) makes
# Monado's real USB prober see "glasses"; the mock SDK (viture-sdk-mock) stands in for VITURE's
# closed libglasses.so and reports a head turning left. Checks: the VITURE builder claims the
# head, the device opens with the right name/display, the SDK lifecycle runs in order (3D on
# open, back to 2D on close), and without the SDK Monado still starts and ignores the glasses.
{ pkgs, monado-viture }:
let
  mock = "${monado-viture.viture-core}/lib/libglasses_mock.so";
in
pkgs.testers.runNixOSTest {
  name = "monado-viture";

  nodes.machine = { ... }: {
    environment.systemPackages = [ monado-viture pkgs.usbutils ];
    virtualisation.memorySize = 1024;
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    with subtest("a VITURE One appears on USB"):
        machine.succeed("modprobe dummy_hcd")
        machine.succeed("modprobe g_zero idVendor=0x35ca idProduct=0x1011")
        machine.wait_until_succeeds("lsusb | grep -q '35ca:1011'", timeout=30)

    with subtest("Monado's VITURE builder opens it"):
        out = machine.succeed(
            "VITURE_SDK_PATH=${mock} VITURE_MOCK_LOG=/tmp/sdk.log VITURE_LOG=debug "
            "XRT_LOG=debug monado-cli test 2>&1"
        )
        print(out)
        assert "VITURE One" in out, "device not created"
        assert "viture" in out, "VITURE builder not used"

    with subtest("SDK lifecycle: open -> 3D -> close -> 2D"):
        sdk_log = machine.succeed("cat /tmp/sdk.log")
        print(sdk_log)
        lines = sdk_log.strip().splitlines()
        assert lines[0] == "create 0x1011", lines
        assert "open_imu 1 3" in lines, lines  # pose mode, 240 Hz (best the model offers)
        assert lines.index("switch_dimension 1") < lines.index("switch_dimension 0"), lines
        assert lines[-1] == "destroy", lines

    with subtest("without the SDK, Monado runs and ignores the glasses"):
        out = machine.succeed("VITURE_SDK_PATH=/nonexistent monado-cli test 2>&1")
        print(out)
        assert "SDK unavailable" in out
        assert "VITURE One" not in out

    with subtest("a non-VITURE device is not claimed"):
        machine.succeed("rmmod g_zero && modprobe g_zero idVendor=0x1234 idProduct=0x1011")
        machine.wait_until_succeeds("lsusb | grep -q '1234:1011'", timeout=30)
        out = machine.succeed("VITURE_SDK_PATH=${mock} VITURE_MOCK_LOG=/tmp/sdk2.log monado-cli test 2>&1")
        assert "VITURE One" not in out
        machine.fail("test -s /tmp/sdk2.log")  # the SDK was never asked to open anything
  '';
}
