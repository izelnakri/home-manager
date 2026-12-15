# A GSM modem as ModemManager sees one over a serial port: AT commands (3GPP TS 27.005/27.007),
# texts in PDU mode (TS 23.040). Only the peer is emulated: the USB serial link is the kernel's
# (a gadget on dummy_hcd), ModemManager is the real one. Used by tests/fp6-sms-receive.nix.
#
#   at-modem.py /dev/ttyGS0 /run/at-modem   (texts to deliver: JSON files dropped in that folder)
#
# A text arrives the way a network delivers one: stored, then announced (+CMTI) once ModemManager
# has asked for announcements (AT+CNMI); ModemManager reads it with AT+CMGR.
import json, os, sys, termios, time, tty

GSM7 = ("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\x1bÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?"
        "¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà")


def septets(text):
    return [GSM7.index(c) for c in text]


def pack7(sept, fill=0):
    # GSM 7-bit packing; `fill` bits of padding first (after a user data header).
    bits, n, out = 0, fill, bytearray()
    for s in sept:
        bits |= s << n
        n += 7
        while n >= 8:
            out.append(bits & 0xFF)
            bits >>= 8
            n -= 8
    if n:
        out.append(bits & 0xFF)
    return bytes(out)


def bcd(digits):
    d = digits + ("F" if len(digits) % 2 else "")
    return bytes(int(d[i + 1] + d[i], 16) for i in range(0, len(d), 2))


def address(sender):
    if sender.startswith("+"):
        return bytes([len(sender) - 1, 0x91]) + bcd(sender[1:])  # international
    if sender.isdigit():
        return bytes([len(sender), 0xA1]) + bcd(sender)  # national
    packed = pack7(septets(sender))  # alphanumeric (a company's name)
    return bytes([len(packed) * 2, 0xD0]) + packed


def deliver_pdu(sender, text, ucs2=False, concat=None, smsc="+905429000000"):
    """An SMS-DELIVER as the modem stores it, SMSC first. concat: (ref, total, seq)."""
    sca = bytes([len(bcd(smsc[1:])) + 1, 0x91]) + bcd(smsc[1:])
    first = 0x04 | (0x40 if concat else 0x00)  # deliver, no more messages; UDHI
    scts = bcd("261214204300") + bytes([0x21])  # 2026-12-14 20:43:00, UTC+3 (12 quarters, BCD-swapped)
    udh = bytes([5, 0x00, 3, concat[0], concat[1], concat[2]]) if concat else b""
    if ucs2:
        body = udh + text.encode("utf-16-be")
        dcs, udl = 0x08, len(body)
    else:
        sept = septets(text)
        fill = (7 - (len(udh) * 8) % 7) % 7 if udh else 0
        body = udh + pack7(sept, fill)
        dcs, udl = 0x00, (len(udh) * 8 + fill) // 7 + len(sept)
    tpdu = bytes([first]) + address(sender) + bytes([0x00, dcs]) + scts + bytes([udl]) + body
    return sca.hex().upper() + tpdu.hex().upper(), len(tpdu)


class Modem:
    def __init__(self, port, inbox):
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY)
        tty.setraw(self.fd)
        attrs = termios.tcgetattr(self.fd)
        attrs[3] &= ~termios.ECHO
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        self.inbox, self.store, self.cnmi, self.next = inbox, {}, False, 1
        self.log = open("/run/at-modem.log", "a", buffering=1)

    def send(self, s):
        os.write(self.fd, s.encode())

    def reply(self, *lines, ok=True):
        for line in lines:
            self.send(f"\r\n{line}\r\n")
        self.send("\r\nOK\r\n" if ok else "\r\nERROR\r\n")

    def deliver_new(self):
        if not self.cnmi:
            return
        for name in sorted(os.listdir(self.inbox)):
            if not name.endswith(".json"):
                continue
            path = os.path.join(self.inbox, name)
            m = json.load(open(path))
            os.rename(path, path + ".done")
            if "raw" in m:  # a broken PDU as some networks send them: must not break anything
                pdu, n = m["raw"], (len(m["raw"]) // 2) - 1
            else:
                pdu, n = deliver_pdu(m["from"], m["text"], m.get("ucs2", False), tuple(m["concat"]) if m.get("concat") else None)
            i = self.next
            self.next += 1
            self.store[i] = (pdu, n)
            self.log.write(f"stored {name} at {i}\n")
            self.send(f'\r\n+CMTI: "ME",{i}\r\n')

    def handle(self, cmd):
        self.log.write(f"> {cmd}\n")
        c = cmd.upper()
        imei = "0" * 15  # (no real identity in here)
        if c in ("AT", "ATZ", "ATE0", "ATE0V1", "AT&F", "ATV1", "ATQ0") or c.startswith("ATE0") or c.startswith("AT&F"):
            return self.reply()
        table = {
            "ATI": ["Emulated GSM modem (tests/lib/at-modem.py)"],
            "AT+GCAP": ["+GCAP: +CGSM"],
            "AT+CGMI": ["sos-test"], "AT+GMI": ["sos-test"],
            "AT+CGMM": ["at-modem"], "AT+GMM": ["at-modem"],
            "AT+CGMR": ["1.0"], "AT+GMR": ["1.0"],
            "AT+CGSN": [imei], "AT+GSN": [imei],
            "AT+CPIN?": ["+CPIN: READY"],
            "AT+CFUN?": ["+CFUN: 1"],
            "AT+CREG?": ["+CREG: 2,1"], "AT+CGREG?": ["+CGREG: 2,1"], "AT+CEREG?": ["+CEREG: 2,1"],
            "AT+COPS?": ['+COPS: 0,0,"Test Network",7'],
            "AT+CSQ": ["+CSQ: 20,99"],
            "AT+CIMI": ["286" + "0" * 12],
            "AT+CNUM": [],
            "AT+CMGF=?": ["+CMGF: (0)"],
            "AT+CMGF?": ["+CMGF: 0"],
            "AT+CPMS=?": ['+CPMS: ("ME","SM"),("ME","SM"),("ME","SM")'],
            "AT+CPMS?": [f'+CPMS: "ME",{len(self.store)},50,"ME",{len(self.store)},50,"ME",{len(self.store)},50'],
            "AT+CNMI=?": ["+CNMI: (0-2),(0-3),(0,2),(0-2),(0,1)"],
            "AT+CMEE?": ["+CMEE: 1"],
            "AT+CGDCONT?": [], "AT+CGDCONT=?": ['+CGDCONT: (1-16),"IP",,,(0),(0)'],
            "AT+WS46=?": ["+WS46: (12,22,28)"], "AT+WS46?": ["+WS46: 28"],
            "AT+CLCK=?": ['+CLCK: ("SC")'],
            "AT+CSCS=?": ['+CSCS: ("IRA","GSM","UCS2")'],
        }
        if c in table:
            return self.reply(*table[c])
        if c.startswith("AT+CNMI="):
            self.cnmi = True
            self.reply()
            return self.deliver_new()
        if c.startswith("AT+CPMS="):
            n = len(self.store)
            return self.reply(f"+CPMS: {n},50,{n},50,{n},50")
        if c.startswith("AT+CMGR="):
            i = int(c.split("=")[1])
            if i not in self.store:
                return self.send("\r\n+CMS ERROR: 321\r\n")
            pdu, n = self.store[i]
            return self.reply(f"+CMGR: 0,,{n}", pdu)
        if c.startswith("AT+CMGL"):
            lines = []
            for i, (pdu, n) in sorted(self.store.items()):
                lines += [f"+CMGL: {i},0,,{n}", pdu]
            return self.reply(*lines)
        if c.startswith("AT+CMGD="):
            i = int(c.split("=")[1].split(",")[0])
            self.store.pop(i, None)
            return self.reply()
        if c.startswith("AT+CSCA?"):
            return self.reply('+CSCA: "+905429000000",145')
        if "=" in c and "?" not in c:  # settings: accepted
            return self.reply()
        return self.reply(ok=False)

    def run(self):
        buf = b""
        while True:
            self.deliver_new()
            try:
                import select
                r, _, _ = select.select([self.fd], [], [], 0.5)
                if not r:
                    continue
                buf += os.read(self.fd, 4096)
            except OSError:
                time.sleep(0.5)  # the host side not open yet
                continue
            while b"\r" in buf:
                line, buf = buf.split(b"\r", 1)
                cmd = line.strip(b"\n ").decode(errors="replace")
                if cmd:
                    self.handle(cmd)


if __name__ == "__main__":
    os.makedirs(sys.argv[2], exist_ok=True)
    Modem(sys.argv[1], sys.argv[2]).run()
