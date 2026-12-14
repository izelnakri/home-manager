# Fast tier (KVM, ~2 min, free: no SIM, no network, no SMS bought): texts reach the phone's
# software as the network delivers them, from abroad too. The real ModemManager takes a modem
# on a real USB serial link (the kernel's: a CDC ACM gadget on dummy_hcd); only the modem is
# emulated (tests/lib/at-modem.py: AT commands, texts in PDU mode, announced with +CMTI).
#
# 2026-12-14: seven texts from a Dutch number never reached the phone while domestic ones did.
# The radio side is the network's; this pins the rest: a text from +31, Turkish letters (UCS-2),
# a two-part text, a company's name as sender, a national number, and a broken PDU next to them
# (skipped, nothing else lost). Each must come out of ModemManager whole, with its sender, as
# Chats reads it (D-Bus: Messaging.List, Sms.Number/Text).
#
#   nix build .#checks.aarch64-linux.fp6-sms-receive -L
{ pkgs }:
pkgs.testers.runNixOSTest {
  imports = [ ./lib/test-defaults.nix ];
  name = "fp6-sms-receive";
  nodes.machine = { ... }: {
    networking.modemmanager.enable = true;
    # The phone's ModemManager takes its modem without being told (QRTR); a USB serial modem is
    # taken under the strict filter only when the port says AT (the gadget's ACM function does:
    # protocol 1, V.250). The rule says it outright, as a udev rule for a real modem would.
    services.udev.extraRules = ''
      SUBSYSTEM=="tty", KERNEL=="ttyACM*", ENV{ID_MM_CANDIDATE}="1", ENV{ID_MM_DEVICE_PROCESS}="1"
    '';
    environment.systemPackages = [ pkgs.modemmanager pkgs.python3 ];
  };

  globalTimeout = 900;
  testScript = ''
    import json
    ${builtins.readFile ./lib/limits.py}
    g = "/sys/kernel/config/usb_gadget/modem"
    machine.wait_for_unit("multi-user.target")
    machine.succeed("systemctl start ModemManager")  # (D-Bus activated: nothing starts it at boot here)
    machine.succeed("mmcli -G DEBUG")

    with subtest("a USB modem plugged in: ModemManager takes it"):
        machine.succeed(
            "modprobe dummy_hcd && modprobe libcomposite && modprobe usb_f_acm && modprobe cdc_acm",
            f"mkdir {g} && cd {g} && echo 0x1d6b > idVendor && echo 0x0104 > idProduct"
            " && mkdir strings/0x409 && echo 'Test modem' > strings/0x409/product"
            " && mkdir configs/c.1 functions/acm.gs0 && ln -s functions/acm.gs0 configs/c.1/"
            " && ls /sys/class/udc > UDC",
        )
        try:
            machine.wait_until_succeeds("test -e /dev/ttyGS0 && test -e /dev/ttyACM0", timeout=30)
        except Exception:
            print(machine.execute("ls -l /dev/ttyGS* /dev/ttyACM* /sys/class/udc; lsmod | grep -iE 'acm|serial|dummy|composite'; dmesg | tail -30")[1])
            raise
        machine.succeed(
            "mkdir -p /run/at-modem && (python3 ${./lib/at-modem.py} /dev/ttyGS0 /run/at-modem"
            " >/run/at-modem.out 2>&1 &)"
        )
        # udev's rules done (ID_MM_CANDIDATE on the port), then the port announced again: a scan that
        # reaches it before udev has tagged it drops it ("not candidate"; the VM is slow).
        try:
            machine.wait_until_succeeds("udevadm settle && udevadm info /dev/ttyACM0 | grep -q ID_MM_CANDIDATE=1", timeout=60)
        except Exception:
            for c in ["ls /etc/udev/rules.d | grep -E 'mm|local|serial'", "systemctl is-active systemd-udevd", "journalctl -u systemd-udevd -o cat --no-pager | tail -15", "udevadm test /sys/class/tty/ttyACM0 2>&1 | tail -40", "udevadm info -q all /sys/class/tty/ttyACM0"]:
                print("### " + c + "\n" + machine.execute(c)[1])
            raise
        machine.succeed("udevadm trigger --action=add --settle /sys/class/tty/ttyACM0 && (mmcli -S || true)")
        try:
            machine.wait_until_succeeds("mmcli -L | grep -q /Modem/", timeout=120)
        except Exception:
            print(machine.execute("udevadm info /dev/ttyACM0 | grep -E 'ID_MM|DEVPATH|ID_USB'; tail -40 /run/at-modem.log; cat /run/at-modem.out; journalctl -u ModemManager -o cat --no-pager | grep -iE 'tty|acm|filter|probe|plugin' | tail -40")[1])
            raise
        machine.succeed("mmcli -m any -e")
        machine.wait_until_succeeds("mmcli -m any | grep -E 'state: .*(registered|enabled)'", timeout=60)
        machine.wait_until_succeeds("mmcli -m any --messaging-status | grep -q 'supported storages'", timeout=60)

    def texts():
        out = machine.succeed("mmcli -m any --messaging-list-sms")
        return [l.split()[0] for l in out.splitlines() if "(received)" in l]

    with subtest("the check of the check: no texts before any arrives"):
        assert texts() == [], texts()

    sent = [
        {"name": "1-nl", "from": "+31612345678", "text": "Your code is 482913 (from the Netherlands)"},
        {"name": "2-ucs2", "from": "+31612345678", "text": "Türkçe: ğüşıöç İĞÜŞ ✈ Madrid", "ucs2": True},
        {"name": "3-long-a", "from": "+31687654321", "text": "Part one of a long message that the network splits in two, ", "concat": [7, 2, 1]},
        {"name": "3-long-b", "from": "+31687654321", "text": "and part two arrives after it.", "concat": [7, 2, 2]},
        {"name": "4-alpha", "from": "Vodafone", "text": "Welcome to Spain: roaming is on"},
        {"name": "5-national", "from": "5321234567", "text": "A national number"},
        {"name": "6-broken", "raw": "0791095224000000" + "04" + "FFFF"},
    ]
    with subtest("texts arrive: from abroad, Unicode, two parts, a company, a national number"):
        for m in sent:
            machine.succeed(f"cat > /run/at-modem/{m['name']}.json <<'EOF'\n{json.dumps(m)}\nEOF")
        # Five whole texts (the two parts make one).
        machine.wait_until_succeeds("test $(mmcli -m any --messaging-list-sms | grep -c '(received)') -ge 5", timeout=90)
        got = {}
        for p in texts():
            k = machine.succeed(f"mmcli -s {p.rsplit('/', 1)[1]} -K")
            f = dict(
                (a.strip(), b.strip())
                for a, b in (l.split(":", 1) for l in k.splitlines() if ":" in l)
            )
            got[f.get("sms.content.number", "")] = got.get(f.get("sms.content.number", ""), []) + [f.get("sms.content.text", "")]
        print(json.dumps(got, ensure_ascii=False, indent=1))
        want = {
            "+31612345678": [sent[0]["text"], sent[1]["text"]],
            "+31687654321": [sent[2]["text"] + sent[3]["text"]],
            "Vodafone": [sent[4]["text"]],
            "5321234567": [sent[5]["text"]],
        }
        for num, msgs in want.items():
            assert num in got, f"nothing from {num}: {got}"
            for t in msgs:
                assert t in got[num], f"{num}: {t!r} not in {got[num]!r}"

    with subtest("the broken one hurt nothing: ModemManager still up, still taking texts"):
        machine.succeed("systemctl is-active ModemManager")
        machine.succeed("""cat > /run/at-modem/7-after.json <<'EOF'
    {"from": "+34600000000", "text": "From Spain, after the broken one"}
    EOF""")
        machine.wait_until_succeeds(
            "for p in $(mmcli -m any --messaging-list-sms | grep -oE '/SMS/[0-9]+'); do"
            " mmcli -s ''${p##*/} -K | grep -q 'From Spain, after the broken one' && exit 0; done; exit 1",
            timeout=60,
        )
  '';
}
