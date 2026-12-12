# Monado as the phone and the Pi run it (pkgs/monado-viture, the light build), end to end in a VM
# (round 15): monado-service with its simulated headset and its null compositor (no screen, no
# GPU: Vulkan on llvmpipe), and a real OpenXR app (xrgears, Vulkan) connecting through the
# OpenXR loader, starting a session and submitting frames. Then Stardust XR's server on the same
# runtime. (The glasses themselves: pkgs/monado-viture/test.nix, a virtual VITURE One on USB.)
#
#   nix build .#checks.aarch64-linux.xr-runtime -L      (~3 min on the Pi)
{ pkgs }:
let
  monado = pkgs.callPackage ../pkgs/monado-viture { withHeavyInputs = false; };
  json = "${monado}/share/openxr/1/openxr_monado.json";
in
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ];
  name = "xr-runtime";
  nodes.machine = { ... }: {
    hardware.graphics.enable = true; # (Mesa: llvmpipe's Vulkan, lavapipe)
    environment.systemPackages = [ monado pkgs.xrgears pkgs.vulkan-tools pkgs.stardust-xr-server pkgs.dbus pkgs.cage ];
    virtualisation.memorySize = 2048;
    virtualisation.cores = 4;
  };
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    machine.wait_for_unit("multi-user.target")
    env = ("XDG_RUNTIME_DIR=/run/xr XRT_COMPOSITOR_NULL=1 SIMULATED_ENABLE=1 XRT_LOG=debug XRT_NO_STDIN=1 "
           "XR_RUNTIME_JSON=${json} VK_ICD_FILENAMES=/run/opengl-driver/share/vulkan/icd.d/lvp_icd.${pkgs.stdenv.hostPlatform.uname.processor}.json")
    machine.succeed("mkdir -p /run/xr && chmod 700 /run/xr")

    with subtest("Vulkan (lavapipe) for the compositor and the app"):
        print(machine.execute(f"{env} vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName'")[1])  # (informational: vulkaninfo crashes at exit without a display)

    with subtest("monado-service: the simulated headset, the null compositor"):
        machine.succeed(f"{env} monado-service > /tmp/monado.log 2>&1 &")
        machine.wait_until_succeeds("ls /run/xr/monado_comp_ipc", timeout=60)

    with subtest("an OpenXR app: session, frames"):
        # (xrgears runs until stopped: 25 s, then its own log says how far it got.)
        machine.execute(f"{env} timeout 25 xrgears > /tmp/xrgears.log 2>&1")
        out = machine.succeed("cat /tmp/xrgears.log")
        assert "session has successfully begun" in out, out[-3000:]
        assert "XR_SESSION_STATE_FOCUSED" in out, out[-3000:]

    with subtest("Stardust XR's server on the same runtime"):
        # In a D-Bus session, as in a desktop (without one it panics: "Could not open dbus
        # session"). Still running after 20 s on Monado = up; timeout's 124 says so.
        # And in a Wayland session, as on a desktop: its window's event loop needs one even for XR
        # (without: "Failed to build event loop: XNotSupported"). cage, headless, stands in for it.
        wl = "WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1"
        # (setsid -w: its own session; cage signals its whole process group on the way out, which
        # took the test's shell with it.)
        # (&& ||: the driver runs commands with errexit, so "; echo $?" never ran after timeout's 124.)
        machine.execute(f"{env} {wl} setsid -w timeout 20 dbus-run-session -- cage -- stardust-xr-server > /tmp/stardust.log 2>&1"
                        " && echo 0 > /tmp/stardust.rc || echo $? > /tmp/stardust.rc")
        rc = machine.succeed("cat /tmp/stardust.rc").strip()
        slog = machine.succeed("cat /tmp/stardust.log")  # (not "log": the driver's own)
        assert rc == "124", f"stardust-xr-server exited early ({rc}):\n{slog[-3000:]}"
        assert "xrCreateVulkanInstanceKHR" in slog and "Simulated HMD" in slog, slog[-3000:]  # (on Monado's headset)
        assert "panicked" not in slog, slog[-3000:]
  '';
}
