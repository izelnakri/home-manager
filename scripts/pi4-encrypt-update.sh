#!/usr/bin/env bash
# An encrypted disk (made by pi4-encrypt.sh) brought up to this config, keeping everything on it:
#
#   sudo make pi4-encrypt-update DEV=/dev/sda               the USB drive, from the SD-card system
#   sudo make pi4-encrypt-update DEV=/dev/mmcblk0 DISK=sd   the card, from the USB-drive system
#
# Installs the main system (izels-pi4-<disk>-encrypted, into LUKS) and the unlock system
# (izels-pi4-<disk>-unlock) as new generations, like a `nixos-rebuild boot` on each; their older
# generations stay in the boot menus. /home, the identity and the keys are not touched; the
# Bluetooth bonds are copied again (the unlock system's keyboards). Asks for the disk password once.
# (Booted from that disk itself, `sudo nixos-rebuild boot --flake .#izels-pi4-<disk>-encrypted`
# updates both: the main system installs the unlock system built with it, encryption.nix.)
set -euo pipefail
usage="usage: pi4-encrypt-update.sh /dev/X usb|sd MAIN-SYSTEM UNLOCK-SYSTEM MAIN-MOUNT-SCRIPT UNLOCK-MOUNT-SCRIPT"
dev=${1:?$usage}
disk=${2:?$usage}
main=${3:?$usage}
unlock=${4:?$usage}
mountMain=${5:?$usage}   # the main system's system.build.mountScript: LUKS open, its root at /mnt
mountUnlock=${6:?$usage} # the unlock system's: its root at /mnt
case $disk in usb) label=USB ;; sd) label=SD ;; *) echo "DISK is usb or sd" >&2; exit 1 ;; esac
mnt=/mnt
link=/dev/sos-disk            # sos.disk.device
pwfile=/run/sos-disk/password # sos.disk.passwordFile (the mount scripts open LUKS with it)
crypt=/dev/disk/by-partlabel/CRYPT_$label

[ "$(id -u)" = 0 ] || { echo "run as root: sudo make pi4-encrypt-update DEV=$dev" >&2; exit 1; }
[ -b "$dev" ] || { echo "$dev is not a disk" >&2; exit 1; }
[ -b "$crypt" ] && [ "$(lsblk -no PKNAME "$(readlink -f "$crypt")")" = "$(basename "$(readlink -f "$dev")")" ] \
  || { echo "$dev has no CRYPT_$label partition: not made by pi4-encrypt (DISK=$disk)" >&2; exit 1; }
src=$(findmnt -nvo SOURCE /)
case $src in /dev/mapper/*) src=$(cryptsetup status "$src" | awk '$1 == "device:" { print $2 }') ;; esac
[ "/dev/$(lsblk -no PKNAME "$src" | head -1)" != "$(readlink -f "$dev")" ] || { echo "$dev is the disk this system runs from: use nixos-rebuild there" >&2; exit 1; }
! lsblk -no MOUNTPOINTS "$dev" | grep -q . || { echo "$dev has mounted partitions, refusing" >&2; exit 1; }
! findmnt "$mnt" >/dev/null || { echo "$mnt is in use, refusing" >&2; exit 1; }
# (Was: refusing when sos-root is open. From an encrypted disk it always is: this system's own
#  root. The other disk's LUKS gets its own name instead, the mount scripts run as copies with
#  it, as in pi4-encrypt.sh.)
# [ ! -e /dev/mapper/sos-root ] || { echo "sos-root is already open, refusing" >&2; exit 1; }
map=sos-root
[ ! -e /dev/mapper/sos-root ] || map=sos-new
[ ! -e "/dev/mapper/$map" ] || { echo "$map is already open, refusing" >&2; exit 1; }
[ -x "$main/init" ] && [ -x "$unlock/init" ] || { echo "not NixOS systems: $main $unlock" >&2; exit 1; }
export PATH="$PATH:$main/sw/bin" # cryptsetup, nixos-install: the new system's own

cleanup() {
  umount -R "$mnt" 2>/dev/null || true
  cryptsetup close "$map" 2>/dev/null || true # (never this system's own root: $map is sos-new then)
  rm -f "$pwfile" "$link" "${pwfile%/*}/mount-main" "${pwfile%/*}/mount-unlock"
}
trap cleanup EXIT
(umask 077; mkdir -p "${pwfile%/*}")
as_map() { sed "s|sos-root|$map|g" "$1" > "$2"; chmod 700 "$2"; }
as_map "$mountMain" "${pwfile%/*}/mount-main"
as_map "$mountUnlock" "${pwfile%/*}/mount-unlock"
for try in 1 2 3; do
  if [ -t 0 ]; then read -rsp "Disk password: " pw; echo; else IFS= read -r pw; fi
  printf '%s' "$pw" > "$pwfile"
  cryptsetup open --test-passphrase --key-file="$pwfile" "$crypt" && break
  echo "Wrong password ($try)."
  [ "$try" -lt 3 ] || exit 1
done
pw=""
ln -sfn "$(readlink -f "$dev")" "$link"

echo "1/2 the main system ($(basename "$main"))"
"${pwfile%/*}/mount-main"
chmod go+rx "$mnt/nix" # (open to all: disks made before disk.nix's fix have it root-only)
nixos-install --root "$mnt" --system "$main" --no-root-passwd --no-channel-copy
umount -R "$mnt"
# The disk closed, waiting for whatever looks at it right after the unmount (udev, blkid: round
# 7's update failed on "still in use"). (Was: cryptsetup close sos-root, once.)
udevadm settle 2>/dev/null || true
for try in $(seq 1 20); do cryptsetup close "$map" 2>/dev/null && break; [ "$try" -lt 20 ] || { echo "$map still in use:"; fuser -vm "/dev/mapper/$map" 2>&1 || true; exit 1; }; sleep 1; done

echo "2/2 the unlock system ($(basename "$unlock"))"
"${pwfile%/*}/mount-unlock"
cryptsetup close "$map" 2>/dev/null || true # (its mount script opens LUKS too; not needed here)
# Room first (the partition is small): its older generations but one, then their store (two after
# the install, as encryption.nix's sos-unlock-install keeps). (Was +2: three after.)
nixos-enter --root "$mnt" -c 'nix-env -p /nix/var/nix/profiles/system --delete-generations +1 >/dev/null; nix-store --gc >/dev/null' 2>&1 | tail -2 || true
nixos-install --root "$mnt" --system "$unlock" --no-root-passwd --no-channel-copy
mkdir -p "$mnt/var/lib"
cp -a /var/lib/bluetooth "$mnt/var/lib/"
# The saved Wi-Fi networks too (clients only, not the hotspot's): online before the disk is open
# from its first start (round 10: a fresh card's unlock phase had none until its main system had
# run once; sos-unlock-wifi keeps them up to date from then on).
wifi=$mnt/etc/NetworkManager/system-connections
mkdir -p "$wifi"; chmod 700 "$wifi"
for c in /etc/NetworkManager/system-connections/*.nmconnection; do
  [ -e "$c" ] && grep -qx 'type=wifi' "$c" && ! grep -qx 'mode=ap' "$c" && install -m 600 "$c" "$wifi/"
done
echo "  Wi-Fi networks for the unlock system: $(find "$wifi" -name '*.nmconnection' | wc -l)"
df -h "$mnt" | awk 'NR == 2 { print "  unlock partition: " $3 " of " $2 " used" }'
sync
echo "Done: $dev runs this config (both systems; older generations still in its menus)."
