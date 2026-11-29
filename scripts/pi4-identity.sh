#!/usr/bin/env bash
# Keep the Pi's identity across a reflash (used by `make pi4-flash`):
#
#   pi4-identity.sh save    /dev/sdX   before writing the image: from the old card's root
#   pi4-identity.sh restore /dev/sdX   after writing it: onto the new card's root
#
# Identity = what pairing/joining created on the device, so a reflash doesn't undo it:
#   var/lib/bluetooth                        bonds: keyboard, phone, headphones reconnect
#   var/lib/tailscale                        the same tailnet node (no "izels-pi4-1")
#   etc/ssh/ssh_host_ed25519_key{,.pub}      the same SSH host key (no "host key changed")
#   etc/NetworkManager/system-connections    Wi-Fi networks joined on the Pi (+ passwords)
# They're secrets: kept only in root-only memory (/run) between the two steps, then deleted.
# A card without a previous NixOS root (new card, other OS): nothing to save, nothing restored.
#
# PI4_ROOT_DIR=<dir> instead of a device: work on a directory (tests).
set -euo pipefail

STASH=${PI4_IDENTITY_STASH:-/run/pi4-identity.tar}
PATHS=(var/lib/bluetooth var/lib/tailscale etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub
  etc/NetworkManager/system-connections)
mode=${1:?usage: pi4-identity.sh save|restore /dev/sdX}
dev=${2:-}
mnt=/mnt/pi4-identity-root

# The root partition: the card's 2nd partition, labelled NIXOS_SD.
with_root() { # ro|rw command...
  local opt=$1; shift
  if [ -n "${PI4_ROOT_DIR:-}" ]; then "$@" "$PI4_ROOT_DIR"; return; fi
  local part
  part=$(lsblk -lnpo NAME,LABEL "$dev" | awk '$2 == "NIXOS_SD" { print $1; exit }')
  [ -n "$part" ] || { echo "(no NIXOS_SD partition on $dev: no previous Pi identity)"; return 3; }
  # The desktop may have auto-mounted it (right after flashing): use that mount.
  local existing
  existing=$(lsblk -no MOUNTPOINTS "$part" | head -1)
  if [ -n "$existing" ]; then
    [ "$opt" = ro ] || mount -o remount,rw "$existing"
    "$@" "$existing"
    return
  fi
  mkdir -p "$mnt"
  mount -o "$opt" "$part" "$mnt" || { echo "(could not mount $part)"; return 3; }
  local rc=0
  "$@" "$mnt" || rc=$?
  umount "$mnt"
  return $rc
}

save_from() {
  local root=$1 have=()
  for p in "${PATHS[@]}"; do [ -e "$root/$p" ] && have+=("$p"); done
  if [ ${#have[@]} -eq 0 ]; then echo "(old card has no Pi identity to keep)"; return 0; fi
  # (explicit checks: set -e doesn't apply inside a function called from `if`)
  (umask 077; tar -C "$root" -cpf "$STASH" "${have[@]}") || return 1
  echo "kept from the old card: ${have[*]}"
}

restore_to() {
  local root=$1
  tar -C "$root" -xpf "$STASH" || return 1
  echo "restored on the new card: Bluetooth bonds, Tailscale node, SSH host key, Wi-Fi networks (what existed)"
}

case "$mode" in
  save)
    (umask 077; : > "$STASH") # fresh and root-only, also when there's nothing to save
    chmod 600 "$STASH"        # (also if a stale one existed)
    with_root ro save_from || true # no old identity: flash anyway
    ;;
  restore)
    [ -s "$STASH" ] || exit 0
    if with_root rw restore_to; then
      shred -u "$STASH" 2>/dev/null || : > "$STASH"
    else
      echo "identity NOT restored; it's kept in $STASH (root-only): retry with" \
        "'sudo scripts/pi4-identity.sh restore $dev'"
      exit 1
    fi
    ;;
  *) echo "usage: pi4-identity.sh save|restore /dev/sdX" >&2; exit 2 ;;
esac
