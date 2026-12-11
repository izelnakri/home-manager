"""An Android phone's end of adb (adbd), over TCP, for tests: the Pi's *real* adb and gnirehtet
talk to it (`adb connect 127.0.0.1:PORT`), so their binaries and the way sos-phone-ssh drives them
are what's tested; only the phone is emulated (round 13: a shell-script adb hid that nixpkgs'
gnirehtet ran an x86_64 adb on the Pi).

  python3 adb-phone.py PORT LOGDIR     every service asked for: LOGDIR/calls, one per line

LOGDIR/unauthorized present: the phone hasn't allowed this computer yet ("Allow USB debugging?"
not tapped): it asks for a signature (AUTH) and accepts none, so adb lists it "unauthorized".
Removed: the next connection is allowed (adb connect again).

What it does: shell (pm, dumpsys, am: enough for gnirehtet), streamed install (the APK's bytes
counted, "Success"), reverse forward/list/remove (kept, listed back). Protocol: adb's v1 messages
(CNXN/OPEN/OKAY/WRTE/CLSE), no auth, no shell_v2 (raw shell), one WRTE in flight.
"""
import os
import socket
import struct
import sys
import threading

A_CNXN, A_OPEN, A_OKAY, A_CLSE, A_WRTE, A_AUTH = (struct.unpack("<I", c)[0] for c in (b"CNXN", b"OPEN", b"OKAY", b"CLSE", b"WRTE", b"AUTH"))
VERSION, MAXDATA = 0x01000001, 256 * 1024
BANNER = b"device::ro.product.name=FP6;ro.product.model=Fairphone_6;ro.product.device=FP6;features=cmd"
PKG = "com.genymobile.gnirehtet"

port, logdir = int(sys.argv[1]), sys.argv[2]
os.makedirs(logdir, exist_ok=True)
installed = set()
reverses = []  # "tcp:2222 tcp:22"
lock = threading.Lock()


def log(line):
    with lock, open(os.path.join(logdir, "calls"), "a") as f:
        f.write(line + "\n")


def send(conn, cmd, a0, a1, data=b""):
    conn.sendall(struct.pack("<6I", cmd, a0, a1, len(data), sum(data) & 0xFFFFFFFF, cmd ^ 0xFFFFFFFF) + data)


def recv_exact(conn, n):
    b = b""
    while len(b) < n:
        c = conn.recv(n - len(b))
        if not c:
            raise EOFError
        b += c
    return b


def recv(conn):
    cmd, a0, a1, n, _crc, _magic = struct.unpack("<6I", recv_exact(conn, 24))
    return cmd, a0, a1, recv_exact(conn, n) if n else b""


def shell(cmd):
    """What the phone's shell answers (only what the Pi asks of a phone)."""
    if cmd.startswith("pm list packages"):
        return "".join(f"package:{p}\n" for p in installed if p.startswith(cmd.split()[-1]) or cmd.strip() == "pm list packages")
    if cmd.startswith("dumpsys package"):
        return "    versionCode=10 minSdk=21 targetSdk=33\n    versionName=2.5.1\n" if PKG in installed else ""
    if cmd.startswith("am start") or cmd.startswith("am broadcast") or cmd.startswith("am startservice"):
        return "Starting: Intent { ... }\n"
    if cmd.startswith("getprop"):
        return "Fairphone_6\n"
    return ""


def serve(conn):
    out = {}  # local id -> [remote id, pending bytes, waiting for OKAY, close after]
    next_id = [1]
    streams = {}  # local id -> service state (install: bytes left)

    def write(lid, data, close=False):
        st = out[lid]
        st[1] += data
        st[3] = st[3] or close
        pump(lid)

    def pump(lid):
        st = out.get(lid)
        if not st or st[2]:
            return
        if st[1]:
            chunk, st[1] = st[1][:MAXDATA], st[1][MAXDATA:]
            st[2] = True
            send(conn, A_WRTE, lid, st[0], chunk)
        elif st[3]:
            send(conn, A_CLSE, lid, st[0])
            out.pop(lid, None)

    while True:
        cmd, a0, a1, data = recv(conn)
        if cmd == A_CNXN or cmd == A_AUTH:
            if os.path.exists(os.path.join(logdir, "unauthorized")):
                # A token to sign (AUTH TOKEN = 1); every signature and key offered: not allowed.
                if cmd == A_CNXN:
                    log("auth: asked")
                send(conn, A_AUTH, 1, 0, os.urandom(20))
            else:
                send(conn, A_CNXN, VERSION, MAXDATA, BANNER)
        elif cmd == A_OPEN:
            svc = data.rstrip(b"\0").decode()
            log(svc)
            lid = next_id[0]; next_id[0] += 1
            out[lid] = [a0, b"", False, False]
            send(conn, A_OKAY, lid, a0)
            if svc.startswith("shell:"):
                write(lid, shell(svc[6:]).encode(), close=True)
            elif svc.startswith("exec:cmd package") and "install" in svc and " -S " in svc:  # (adb quotes it: 'install')
                size = int(svc.split("-S")[1].split()[0].strip("'\""))
                streams[lid] = ["install", size]
                if size == 0:
                    installed.add(PKG); write(lid, b"Success\n", close=True)
            elif svc.startswith("exec:cmd package") or svc.startswith("exec:"):
                write(lid, shell(svc.split(":", 1)[1].replace("cmd package", "pm")).encode(), close=True)
            elif svc.startswith("reverse:forward:"):
                spec = svc[len("reverse:forward:"):]
                spec = spec.removeprefix("norebind:")
                local, remote = spec.split(";")
                with lock:
                    reverses[:] = [r for r in reverses if not r.startswith(local + " ")] + [f"{local} {remote}"]
                write(lid, b"OKAY" + (b"OKAY" if not local.endswith(":0") else b""), close=True)
            elif svc == "reverse:list-forward":
                body = "".join(f"UsbFfs {r}\n" for r in reverses).encode()
                write(lid, b"%04x" % len(body) + body, close=True)
            elif svc.startswith("reverse:killforward:"):
                local = svc.split(":", 2)[2]
                with lock:
                    reverses[:] = [r for r in reverses if not r.startswith(local + " ")]
                write(lid, b"OKAY", close=True)
            else:
                write(lid, b"", close=True)
        elif cmd == A_OKAY:
            if a1 in out:
                out[a1][2] = False
                pump(a1)
        elif cmd == A_WRTE:
            send(conn, A_OKAY, a1, a0)
            st = streams.get(a1)
            if st and st[0] == "install":
                st[1] -= len(data)
                if st[1] <= 0:
                    installed.add(PKG)
                    log(f"installed {PKG}")
                    streams.pop(a1)
                    write(a1, b"Success\n", close=True)
        elif cmd == A_CLSE:
            if a1 in out:
                send(conn, A_CLSE, a1, a0)
                out.pop(a1, None)


def serve_quietly(c):
    try:
        serve(c)
    except (EOFError, OSError):
        pass  # (adb disconnected)
    finally:
        c.close()


srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", port))
srv.listen(4)
print(f"adb-phone: listening on 127.0.0.1:{port}", flush=True)
while True:
    c, _ = srv.accept()
    threading.Thread(target=lambda c=c: serve_quietly(c), daemon=True).start()
