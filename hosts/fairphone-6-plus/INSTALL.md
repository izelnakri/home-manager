# Fairphone 6 / 6+: to NixOS + Waydroid, safely, sharing this repo

## Where it stands (2026-12-09)

A mainline kernel boots the FP6 now. postmarketOS (its site moved to nura.eco) ships the
`fairphone-fp6` port, maintained by Fairphone's Luca Weiss: kernel **milos-mainline v7.3.7-milos**.
Its wiki's feature table:

| works | partly | not yet |
|---|---|---|
| screen, touch, 3D (Adreno), USB networking, OTG, battery + charging, Bluetooth, mobile data, SMS, microSD, full-disk encryption | Wi-Fi, calls | audio (speaker/mic), camera, GPS, NFC, sensors, fingerprint |

So: a usable pocket computer with a modem. **Not yet a daily phone**, because there's no audio, so calls
have no sound. This repo now builds that kernel and its firmware for NixOS:

- `pkgs/fairphone-fp6/kernel.nix` + `kernel.config`: postmarketOS's config, built with clang as
  they do. The repo's changes are marked `sos:`: binderfs on (Waydroid), no Rust, DMI ids, a fixed
  release name.
- `pkgs/fairphone-fp6/firmware.nix`: Fairphone's own blobs (FairBlobs/FP6-firmware), joined
  by `pil-squasher` and laid out as postmarketOS does.
- `modules/fairphone/fp6.nix` (`sos.fp6.enable`): the kernel, firmware, device tree, the initrd's
  screen/touch drivers, and an Android boot image per generation (`sos-fp6-bootimg`: header 2,
  postmarketOS's offsets). `tests/fp6-boot.nix` checks it all, and the flash guard below too.
- `hosts/fairphone-6-plus/configuration.nix`: Phosh (the phone shell: calls, on-screen
  keyboard), Waydroid, NetworkManager, SSH over the USB cable (172.16.42.1, as postmarketOS),
  the Pi's password and SSH keys.

## Never, on this phone

- **Never switch the A/B slot**, so no `qbootctl`, no `fastboot set_active`, no
  `--slot=other`. postmarketOS's wiki says it bricks the FP6, and only Fairphone's repair centre
  recovers it (EDL). Nothing in this repo does it. The install writes only the *running* slot's
  `boot`, and only after checking its size and that it holds a boot image (`ANDROID!`).
- Never flash `modem`, `persist`, `fsg`, `modemst*` (IMEI, calibration), `xbl*`, `abl*`, `tz*`.
- Never relock the bootloader on anything but Fairphone's stock image.

## Step 1: on stock Android, no unlocking (today)

- **nix-on-droid** (F-Droid) for this flake's `home/`; **Termux** as the SSH client
  (`hosts/izels-pi4/termux-ssh-config`).
- From the Pi it's already a first-class device: phone link, ~/Sync, tethering both ways.

## Step 2: unlock the bootloader (wipes the phone, reversible)

1. Back up everything: photos, 2FA, Signal. Download **Fairphone's factory image for the exact
   build**: it's the way back.
2. Settings > About > *Build number* 7x. In Developer options, turn on *OEM unlocking* and *USB debugging*.
3. Get Fairphone's unlock code (fairphone.com, "bootloader unlocking"), then run
   `fastboot flashing unlock` and confirm on the phone. Android starts fresh; set it up minimally.

## Step 3: try it from RAM (nothing written to the phone)

On the Pi (aarch64, native). The kernel's first build took about 9 hours there (2026-12-09, with
the Pi busy); it compiles through ccache (`/var/cache/ccache`, `sos.fp6.kernelCcache`), so a retry
or a small change takes minutes (`extra-sandbox-paths`: the cache is reachable before the Pi has
rebooted into its config; after that it's set already). The firmware is unfree, allowed by name
in `configuration.nix`.

```sh
nix build --option extra-sandbox-paths /var/cache/ccache \
  .#nixosConfigurations.fairphone-6-plus.config.system.build.sdImage -o result-fp6-sd
nix build --option extra-sandbox-paths /var/cache/ccache \
  .#nixosConfigurations.fairphone-6-plus.config.system.build.bootImage -o result-fp6-boot
# Check it (header v2, the offsets above, the Fairphone 6 dtb, init on the cmdline):
unpack_bootimg --boot_img result-fp6-boot --out /tmp/fp6 --format mkbootimg
# the root: a microSD card in the phone (or a USB stick on OTG), written on the Pi
sudo dd if=result-fp6-sd/sd-image/nixos-fp6-*.img of=/dev/sdX bs=4M conv=fsync status=progress
```

Phone off, then hold *Volume down* and plug the USB cable into the Pi (fastboot mode). Then:

```sh
fastboot devices                    # the phone's serial
fastboot boot result-fp6-boot       # starts NixOS once, from RAM: Android stays as it was
```

Check in order: the screen and touch (Phosh's lock screen; the password is the Pi's), SSH over the
cable (`ssh izelnakri@172.16.42.1` from the Pi), charging, Wi-Fi, then the modem. To go back, hold
power for about 10 s: Android starts as before.

## Step 4: keep it (the running slot's `boot` only)

Once step 3 works for days: `fastboot flash boot result-fp6-boot` (the current slot only). From
then on, set `sos.fp6.flashOnRebuild = true;` and each `nixos-rebuild boot` writes the new
generation's image there itself. The one before stays in `/boot/fp6/previous.img`
(`fastboot flash boot previous.img` from a computer, if a new one doesn't start). Android's
`recovery` and the other slot stay untouched.

## Step 5 (next): the root on the phone, encrypted, and a menu over UFS / microSD / USB

- `sos.disk` on `userdata` (`table = false`: LUKS2 → btrfs), unlocked in the initrd with unl0kr
  (an on-screen keyboard; nixpkgs has `boot.initrd.unl0kr`). This replaces Android's data. Its
  system partitions stay, so the factory image can always restore it.
- A menu in the initrd, the Pi's `sos-menu.bash` (taps, big buttons, search): pick a root on
  UFS, the microSD or a USB stick, and a generation on it. ABL loads only one boot image, so
  the menu is in that image and switches roots, much as the Pi's unlock system does.
- Audio, camera and sensors arrive with the kernel. Bumping `kernel.nix` to the next
  milos-mainline tag picks them up.

## Waydroid

`virtualisation.waydroid.enable = true;` is on. The kernel has binder + binderfs (`sos:` in
`kernel.config`). Banking/payment apps that check device integrity won't run in it.
