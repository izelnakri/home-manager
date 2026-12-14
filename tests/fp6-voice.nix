# sos.fp6.voice = "imsd" (modules/fairphone/voice.nix) in a container, with the real programs: imsd,
# imsd-ofonod, imsd-media, ims-pdn-up.sh, ModemManager. No modem in it, so it checks everything
# around the call:
#  - imsd-media's self-test (RTP payload round trips, the AMR codecs loaded: their rpath);
#  - a call's audio settings: the microphone unboosted (GAIN=1.0: imsd's own 10 clipped every
#    word), the downlink's PLAY_GAIN, by the default devices (no PW_*_TARGET: the echo canceller
#    is a smart filter in front of the phone's, a headset takes a call straight; was: through the
#    echo canceller's nodes by name); the screen-wake
#    user service for incoming calls. (Was: the setuid sudo on imsd's PATH, for imsd-media's
#    `sudo -u`, which it no longer uses.)
#  - imsd-ofonod owns org.ofono on the system bus, and an ordinary user (GNOME Calls) reaches it:
#    oFono's Manager.GetModems answers; an ordinary user can't take the name;
#  - imsd's bring-up (ims-pdn-up.sh, store paths substituted) runs and finds no modem;
#  - imsd registered again when what it registered over changes: restarted with ModemManager, and
#    by its watchdog on a failed re-registration or the ims PDN's address going away (not the
#    internet one's; not within 30 s of its own start: no loop);
#  - the firewall: the IMS protected ports and ESP accepted from qmapmux* only;
#  - GNOME Calls' default: autoload-plugins ['ofono']; polkit's net.catcrafts.IMS1.Voice action;
#  - "modem" (the revert) leaves all of it out.
# Registration and calls with audio need the phone and an operator: MANUAL-TESTS.md.
#
# In systemd-nspawn containers (was VMs): nothing here needs a kernel of its own, and the phone
# has no KVM (its emulated VMs missed the driver's 300 s boot limit). Containers start in seconds,
# on the phone at its own speed (it needs "uid-range": hosts/fairphone-6-plus/configuration.nix).
#
#   nix build .#checks.aarch64-linux.fp6-voice     (the phone or the Pi)
{ pkgs, overlay-unstable }:
let
  stubs = { lib, ... }: {
    # voice.nix's guards, declared by fp6.nix and modem.nix on the phone.
    options.sos.fp6.enable = lib.mkOption { default = true; };
    options.sos.fp6.modem = lib.mkOption { default = true; };
    imports = [ ../modules/fairphone/voice.nix ];
    config = {  # (with options beside it, the settings go under config)
      nixpkgs.overlays = [ overlay-unstable ]; # as nixosConfigurations.fairphone-6-plus: the same imsd
      networking.firewall.enable = true;
      networking.nftables.enable = true;
      networking.modemmanager.enable = true;
      programs.dconf.enable = true;
      users.users.alice = { isNormalUser = true; uid = 1000; };
    };
  };
in
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ];
  name = "fp6-voice";
  node.pkgsReadOnly = false;

  containers.imsd = { ... }: { imports = [ stubs ]; sos.fp6.voice = "imsd"; };
  containers.modem = { ... }: { imports = [ stubs ]; sos.fp6.voice = "modem"; };
  # Was: nodes.imsd, nodes.modem (VMs).

  testScript = ''
    start_all()  # (was one VM at a time: emulated on the phone, two boots outran the driver)
    imsd.wait_for_unit("multi-user.target")

    with subtest("imsd-media: its self-test, codecs loaded"):
        imsd.succeed("imsd-media --selftest")

    # Was (imsd-media ran its helpers with `sudo -u`; it drops to the user itself now):
    #   with subtest("imsd: a call's audio helpers can run as the seat's user (sudo -u on its PATH)"):
    #       path = imsd.succeed("systemctl show -p Environment imsd | grep -o 'PATH=[^ ]*'").strip()[5:]
    #       imsd.succeed(f"PATH={path} sh -c 'command -v sudo' | grep -x /run/wrappers/bin/sudo")
    #       imsd.succeed(f"PATH={path} sudo -u alice true")
    with subtest("imsd: a call's audio unboosted, by the default devices; the screen wakes"):
        env = imsd.succeed("systemctl show -P Environment imsd").split()
        for want in ["GAIN=1.0", "PLAY_GAIN=1.8"]:
            assert want in env, (want, env)
        # Was: "PW_PLAY_TARGET=sos-echo-cancel-sink", "PW_RECORD_TARGET=sos-echo-cancel-source" wanted
        assert not any(e.startswith("PW_") for e in env), env
        imsd.succeed("test -e /etc/systemd/user/sos-fp6-call-wake.service")

    with subtest("imsd-ofonod owns org.ofono; a user reaches it, can't own it"):
        imsd.wait_for_unit("imsd-ofonod.service")
        imsd.wait_until_succeeds("busctl status org.ofono")
        out = imsd.succeed("su alice -c 'busctl --system call org.ofono / org.ofono.Manager GetModems'")
        assert out.startswith("a(oa{sv})"), out
        imsd.fail("su alice -c 'busctl --system call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus RequestName su org.ofono 0'")

    with subtest("imsd's bring-up runs, finds no modem"):
        imsd.wait_until_succeeds("journalctl -u imsd -b | grep -q 'no modem after 120 s'", timeout=400)
        imsd.succeed("systemctl show -P ExecStartPre imsd | grep -q /nix/store/.*/libexec/ims-pdn-up.sh")

    # imsd registered again when what it registered over changes (voice-scripts.nix): it went
    # stale after ModemManager restarted, and calls rang only on the modem's own line (2026-12-14).
    started = lambda: imsd.succeed("systemctl show -P ActiveEnterTimestampMonotonic imsd").strip()
    def restarted_after(before, what, timeout=40):
        imsd.wait_until_succeeds(f"[ $(systemctl show -P ActiveEnterTimestampMonotonic imsd) != {before} ]", timeout=timeout)
        imsd.log(f"imsd restarted: {what}")
    def settled():  # the watchdog leaves imsd alone within 30 s of its start
        imsd.wait_until_succeeds("[ $(( $(date +%s) - $(systemctl show -P ActiveEnterTimestamp --timestamp=unix imsd | tr -d @) )) -ge 31 ]", timeout=60)

    # imsd's unit with a stand-in process from here (no modem: its bring-up fails and retries, the
    # unit never active): what's checked is what restarts the unit, as on the phone.
    imsd.succeed(
        "mkdir -p /run/systemd/system/imsd.service.d && printf '%s\\n' '[Service]' 'ExecStartPre=' 'ExecStart=' "
        "'ExecStart=/run/current-system/sw/bin/sleep infinity' 'Type=simple' 'Restart=no' > /run/systemd/system/imsd.service.d/test.conf",
        "systemctl daemon-reload", "systemctl restart imsd")
    imsd.wait_for_unit("imsd.service")

    with subtest("imsd restarts with ModemManager"):
        assert "ModemManager.service" in imsd.succeed("systemctl show -P PartOf imsd"), "imsd not PartOf ModemManager"
        t = started()
        imsd.succeed("systemctl restart ModemManager || true")
        restarted_after(t, "ModemManager restarted")

    with subtest("the watchdog: imsd's failed re-registration restarts it"):
        imsd.wait_for_unit("sos-fp6-ims-watch.service")
        settled()
        t = started()
        imsd.succeed("logger -t imsd 'imsd: keepalive re-REGISTER failed: (test)'")
        restarted_after(t, "its registration failed")

    with subtest("the watchdog: no restart loop (within 30 s of a start, events wait)"):
        t = started()
        imsd.succeed("logger -t imsd 'imsd: keepalive re-REGISTER failed: (test, too soon)'")
        imsd.sleep(10)
        assert started() == t, "imsd restarted again within 30 s of its start"

    with subtest("the watchdog: the ims PDN's address gone restarts imsd; the internet one's doesn't"):
        imsd.succeed("for d in qmapmux7 qmapmux8; do ip link add $d type dummy && ip link set $d up; done",
                     "ip addr add 10.99.0.1/32 dev qmapmux7 && ip addr add 10.98.0.1/32 dev qmapmux8",
                     "echo DEV=qmapmux7 > /run/imsd.env")
        settled()
        t = started()
        imsd.succeed("ip addr del 10.98.0.1/32 dev qmapmux8")   # the internet PDN's
        imsd.sleep(8)
        assert started() == t, "imsd restarted for the internet PDN's address"
        imsd.succeed("ip addr del 10.99.0.1/32 dev qmapmux7")
        restarted_after(t, "the ims PDN's address went away")
        imsd.succeed("ip link del qmapmux7; ip link del qmapmux8; rm /run/imsd.env")

    with subtest("firewall: IMS ports and ESP, qmapmux* only"):
        rules = imsd.succeed("nft list ruleset")
        assert 'iifname "qmapmux*" meta l4proto esp accept' in rules, rules
        assert "45061-45062" in rules, rules
        for line in rules.splitlines():
            if "45061-45062" in line or "l4proto esp" in line:
                assert 'qmapmux*' in line or "jump" in line, line

    with subtest("GNOME Calls through oFono; polkit's voice action"):
        imsd.succeed("su alice -c 'dconf read /org/gnome/Calls/autoload-plugins' | grep -qx \"\\['ofono'\\]\"")
        imsd.succeed("pkaction --action-id net.catcrafts.IMS1.Voice")

    with subtest("modem: none of it"):
        modem.wait_for_unit("multi-user.target")
        modem.fail("systemctl cat imsd.service")
        modem.fail("busctl status org.ofono")
        modem.fail("nft list ruleset | grep -q 45061")
  '';
}
