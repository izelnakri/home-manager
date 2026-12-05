#!/usr/bin/env bash
# The USB copy of the Pi: a drive that boots the same system, with your files, when the SD card
# is out (lost, broken, or locked). On the Pi, as root:
#
#   make pi4-image-usb && sudo make pi4-usb-backup DEV=/dev/sda
#
#   1. writes the USB image (izels-pi4-image-usb: labels NIXOS_USB / FIRMWAREUSB, so with both
#      plugged in nothing mounts the other's partitions)
#   2. the Pi's identity from the running system: Bluetooth bonds, Tailscale node, SSH host key,
#      Wi-Fi networks (scripts/pi4-identity.sh)
#   3. /home: a fresh read-only snapshot, sent over whole (btrfs send/receive), becomes its /home
#
# Run it again to refresh the copy (the drive is rewritten). Booting it: power off, take the SD
# card out, power on (the Pi's firmware tries USB when there's no card).
set -euo pipefail
img=${1:?usage: pi4-usb-backup.sh IMAGE /dev/sdX}
dev=${2:?usage: pi4-usb-backup.sh IMAGE /dev/sdX}
here=$(dirname "$0")
mnt=/mnt/pi4-usb-backup

[ "$(id -u)" = 0 ] || { echo "run as root: sudo make pi4-usb-backup DEV=$dev" >&2; exit 1; }
[ -b "$dev" ] || { echo "$dev is not a disk" >&2; exit 1; }
boot=/dev/$(lsblk -no PKNAME "$(findmnt -nvo SOURCE /)")
[ "$dev" != "$boot" ] || { echo "$dev is the disk this system runs from, refusing" >&2; exit 1; }
[ "$(lsblk -dno RM "$dev")" = 1 ] || [ "$(lsblk -dno TRAN "$dev")" = usb ] || { echo "$dev is not a USB/removable disk, refusing" >&2; exit 1; }
! lsblk -no MOUNTPOINTS "$dev" | grep -q . || { echo "$dev has mounted partitions, refusing" >&2; exit 1; }
lsblk -o NAME,SIZE,MODEL,TRAN,LABEL "$dev"

echo "1/3 writing $img to $dev"
dd if="$img" of="$dev" bs=4M conv=fsync oflag=direct status=progress
blockdev --rereadpt "$dev"
udevadm settle
root=$(lsblk -lnpo NAME,LABEL "$dev" | awk '$2 == "NIXOS_USB" { print $1; exit }')
[ -n "$root" ] || { echo "no NIXOS_USB partition on $dev after writing (not the USB image?)" >&2; exit 1; }

echo "2/3 the Pi's identity"
PI4_ROOT_DIR=/ bash "$here/pi4-identity.sh" save
PI4_ROOT_LABEL=NIXOS_USB bash "$here/pi4-identity.sh" restore "$dev"

echo "3/3 /home"
# The image's file system is only as big as its contents: grow it over the whole drive first.
echo ",+," | sfdisk -N2 --no-reread "$dev" >/dev/null
# --no-reread also skips sfdisk's flush: get the new table onto the drive (as rootfs.nix does).
sync
blockdev --flushbufs "$dev"
blockdev --rereadpt "$dev"
udevadm settle
[ "$(blockdev --getsize64 "$root")" -gt "$(stat -c %s "$img")" ] || { echo "$root did not grow over the drive" >&2; exit 1; }
mkdir -p "$mnt"
mount -o compress=zstd "$root" "$mnt"
trap 'umount "$mnt" 2>/dev/null || true' EXIT
btrfs filesystem resize max "$mnt" >/dev/null
snap=/.snapshots/home-usb-$(date +%Y-%m-%d_%H%M%S)
btrfs subvolume snapshot -r /home "$snap"
mkdir -p "$mnt/.snapshots"
btrfs send "$snap" | btrfs receive "$mnt/.snapshots"
btrfs subvolume delete "$snap" >/dev/null
# The received snapshot is read-only: its writable copy becomes /home (sharing the same data).
btrfs subvolume delete "$mnt/home" >/dev/null
btrfs subvolume snapshot "$mnt/.snapshots/${snap##*/}" "$mnt/home" >/dev/null
sync
echo "Done: $dev boots this system with your files. Use it: power off, SD card out, power on."
