# A DisplayLink dock as the phone's USB host sees it (round 15, tests/fp6-host.nix): the one
# interface DisplayLink's udev rule starts its manager for (vendor class ff, protocol 03), one
# bulk endpoint, through FunctionFS. The external peer only: udev, the manager and its sandbox
# are the phone's own. Usage: fake-displaylink.py /dev/usb-ffs/dock  (stays running; kill it)
import os, struct, sys, time

ffs = sys.argv[1]

def iface():
    # bLength, bDescriptorType=INTERFACE, number, alt, endpoints, class, subclass, protocol, iInterface
    return struct.pack("<BBBBBBBBB", 9, 4, 0, 0, 1, 0xFF, 0x00, 0x03, 1)

def ep(maxpacket):
    # bLength, ENDPOINT, address (IN 1), bulk, wMaxPacketSize, interval
    return struct.pack("<BBBBHB", 7, 5, 0x81, 0x02, maxpacket, 0)

fs = iface() + ep(64)
hs = iface() + ep(512)
body = struct.pack("<II", 2, 2) + fs + hs  # (fs_count, hs_count: 2 descriptors each)
flags = 1 | 2  # FUNCTIONFS_HAS_FS_DESC | FUNCTIONFS_HAS_HS_DESC
desc = struct.pack("<III", 3, 12 + len(body), flags) + body  # FUNCTIONFS_DESCRIPTORS_MAGIC_V2
name = b"DisplayLink (emulated)\0"
strings = struct.pack("<IIII", 2, 16 + 2 + len(name), 1, 1) + struct.pack("<H", 0x0409) + name

fd = os.open(os.path.join(ffs, "ep0"), os.O_RDWR)
os.write(fd, desc)
os.write(fd, strings)
print("ready", flush=True)
while True:  # (the function exists as long as ep0 stays open)
    time.sleep(3600)
