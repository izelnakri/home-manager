# sos.fp6.voice = "imsd" (modules/fairphone/voice.nix) in a VM, with the real programs: imsd,
# imsd-ofonod, imsd-media, ims-pdn-up.sh, ModemManager. No modem in a VM, so it checks everything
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
#  - the firewall: the IMS protected ports and ESP accepted from qmapmux* only;
#  - GNOME Calls' default: autoload-plugins ['ofono']; polkit's net.catcrafts.IMS1.Voice action;
#  - "modem" (the revert) leaves all of it out.
# Registration and calls with audio need the phone and an operator: MANUAL-TESTS.md.
#
#   make pi4-test T=fp6-voice     (no KVM on the phone: there the driver emulates, slower)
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

  nodes.imsd = { ... }: { imports = [ stubs ]; sos.fp6.voice = "imsd"; };
  nodes.modem = { ... }: { imports = [ stubs ]; sos.fp6.voice = "modem"; };

  testScript = ''
    # One machine at a time (was start_all()): on the phone the driver emulates (no KVM), and two
    # boots at once outran the driver's fixed 300 s wait for the shell.
    imsd.start()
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
        imsd.shutdown()
        modem.start()
        modem.wait_for_unit("multi-user.target")
        modem.fail("systemctl cat imsd.service")
        modem.fail("busctl status org.ofono")
        modem.fail("nft list ruleset | grep -q 45061")
  '';
}
