#!/usr/bin/env bash
# The encrypted layout (modules/raspberry-pi/encryption.nix) on a disk, from the running Pi:
#
#   sudo make pi4-encrypt DEV=/dev/sda                the USB drive
#   sudo make pi4-encrypt DEV=/dev/mmcblk0 DISK=sd    the SD card (with the Pi booted off the USB drive)
#
#   1. erases DEV (asks first) and lays it out as declared in sos.disk (modules/disk.nix, disko):
#      firmware FAT, the unlock system (ext4), LUKS2 → btrfs for everything else
#   2. the disk password (twice) + a recovery key, printed at the end: write it down
#   3. the main system (izels-pi4-<disk>-encrypted) into LUKS: its packages, the Pi's identity
#      (Bluetooth bonds, Tailscale node, SSH host key, Wi-Fi networks), and /home as it is now
#   4. the unlock system (izels-pi4-<disk>-unlock), with the Bluetooth bonds (keyboards type the
#      password; the only secret outside LUKS)
#
# Booting it: power off, (USB: SD card out,) power on. The password prompt is on the screen, the
# serial consoles and `ssh -p 2222 unlock@izels-pi4`.
set -euo pipefail
usage="usage: pi4-encrypt.sh /dev/X usb|sd MAIN-SYSTEM UNLOCK-SYSTEM MAIN-DISKO-SCRIPT UNLOCK-MOUNT-SCRIPT"
dev=${1:?$usage}
disk=${2:?$usage}
main=${3:?$usage}
unlock=${4:?$usage}
disko=${5:?$usage}       # the main system's system.build.diskoScript: wipe, format, mount at /mnt
mountUnlock=${6:?$usage} # the unlock system's system.build.mountScript: its root at /mnt
here=$(dirname "$0")
case $disk in usb | sd) ;; *) echo "DISK is usb or sd" >&2; exit 1 ;; esac
mnt=/mnt
link=/dev/sos-disk            # sos.disk.device: the disk being written
pwfile=/run/sos-disk/password # sos.disk.passwordFile

[ "$(id -u)" = 0 ] || { echo "run as root: sudo make pi4-encrypt DEV=$dev" >&2; exit 1; }
[ -b "$dev" ] || { echo "$dev is not a disk" >&2; exit 1; }
src=$(findmnt -nvo SOURCE /)
case $src in /dev/mapper/*) src=$(cryptsetup status "$src" | awk '$1 == "device:" { print $2 }') ;; esac
running=/dev/$(lsblk -no PKNAME "$src" | head -1)
[ "$(readlink -f "$dev")" != "$(readlink -f "$running")" ] || { echo "$dev is the disk this system runs from, refusing" >&2; exit 1; }
! lsblk -no MOUNTPOINTS "$dev" | grep -q . || { echo "$dev has mounted partitions, refusing" >&2; exit 1; }
! findmnt "$mnt" >/dev/null || { echo "$mnt is in use, refusing" >&2; exit 1; }
[ -x "$main/init" ] && [ -x "$unlock/init" ] || { echo "not NixOS systems: $main $unlock" >&2; exit 1; }
# cryptsetup, btrfs, nixos-install: the new system's own (the running one may not have them).
export PATH="$PATH:$main/sw/bin"
lsblk -o NAME,SIZE,MODEL,TRAN,LABEL "$dev"
read -rp "Everything on $dev will be erased. Type ERASE to go on: " ok
[ "$ok" = ERASE ] || exit 1

while true; do
  read -rsp "Disk password (the one password): " pw; echo
  read -rsp "Again: " pw2; echo
  [ -n "$pw" ] && [ "$pw" = "$pw2" ] && break
  echo "Empty or different, again."
done
recovery=$(head -c 20 /dev/urandom | base32 | tr -d = | fold -w 4 | paste -sd-)
(umask 077; mkdir -p "${pwfile%/*}"; printf '%s' "$pw" > "$pwfile")
pw="" pw2=""
ln -sfn "$(readlink -f "$dev")" "$link"

# The new disk's LUKS opened under its own name while this runs: its systems expect sos-root at
# boot (and so do disko's scripts), but run from an encrypted disk, sos-root is this system's own
# root ("Device sos-root already exists", round 9: writing the card from the USB drive). The
# disko scripts run as copies with the name swapped; the disk itself is the same.
map=sos-root
[ ! -e /dev/mapper/sos-root ] || map=sos-new
as_map() { sed "s|sos-root|$map|g" "$1" > "$2"; chmod 700 "$2"; }
as_map "$disko" "${pwfile%/*}/disko"
as_map "$mountUnlock" "${pwfile%/*}/mount-unlock"

cleanup() {
  umount -R "$mnt" 2>/dev/null || true
  cryptsetup close "$map" 2>/dev/null || true # (never this system's own root: $map is sos-new then)
  rm -f "$pwfile" "$link" "${pwfile%/*}/disko" "${pwfile%/*}/mount-unlock"
}
trap cleanup EXIT

echo "1/4 partitions, LUKS2 (argon2id), filesystems (disko)"
"${pwfile%/*}/disko" --yes-wipe-all-disks
crypt=$(cryptsetup status "$map" | awk '$1 == "device:" { print $2 }')
cryptsetup luksAddKey --key-file="$pwfile" "$crypt" <(printf '%s' "$recovery")

echo "2/4 the main system"
# The firmware + U-Boot: the running system's (the same config), without its kernels and menu
# (and no Tailscale key: outside LUKS, and the node itself comes with the identity).
find /boot -mindepth 1 -maxdepth 1 ! -name extlinux ! -name nixos ! -name main ! -name 'pi4-diagnostics.txt' ! -name tailscale-authkey \
  -exec cp -r {} "$mnt/boot/" \;
nixos-install --root "$mnt" --system "$main" --no-root-passwd --no-channel-copy

echo "3/4 identity + /home"
PI4_ROOT_DIR=/ bash "$here/pi4-identity.sh" save
PI4_ROOT_DIR="$mnt" bash "$here/pi4-identity.sh" restore
snap=/.snapshots/home-encrypt-$(date +%Y-%m-%d_%H%M%S)
btrfs subvolume snapshot -r /home "$snap" >/dev/null
btrfs send -q "$snap" | btrfs receive "$mnt/.snapshots" >/dev/null
btrfs subvolume delete "$snap" >/dev/null
btrfs subvolume delete "$mnt/home" >/dev/null
btrfs subvolume snapshot "$mnt/.snapshots/${snap##*/}" "$mnt/home" >/dev/null
umount -R "$mnt"
cryptsetup close "$map"

echo "4/4 the unlock system"
"${pwfile%/*}/mount-unlock"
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
sync

cat <<EOF

Done: $dev is encrypted and boots this system with your files.

  RECOVERY KEY (opens the disk if the password is ever lost; write it down, keep it apart):

      $recovery

Use it: power off,$([ "$disk" = usb ] && echo " SD card out,") power on. The password prompt shows on the screen,
the serial consoles, and over SSH: ssh -p 2222 unlock@izels-pi4 (Enter at its login prompt).
EOF
