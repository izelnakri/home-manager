# Fairphone 6 / 6+: to NixOS + Waydroid, safely, sharing this repo

## Where it stands (2026-12-11)

A mainline kernel boots the FP6 now. postmarketOS (its site moved to nura.eco) ships the
`fairphone-fp6` port, maintained by Fairphone's Luca Weiss: kernel **milos-mainline v7.3.7-milos**.
Its wiki's feature table:

| works | partly | not yet |
|---|---|---|
| screen, touch, 3D (Adreno), USB networking, OTG, battery + charging, Bluetooth, mobile data, SMS, microSD, full-disk encryption, camera flash, vibration, hall sensor | Wi-Fi (2.4 GHz only), calls (no sound), cameras (front and wide; not the main one) | audio (speaker/mic), GPS, NFC, other sensors, fingerprint |

On this Fairphone 6+ since 2026-12-10: NixOS boots from `boot_a` with its root on the microSD
card; Phosh, the GPU, touch, the on-screen keyboard, SSH over the cable. `sos-fp6-check` (below)
says, part by part, what works on the phone right now.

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
- Never flash `modem`, `persist`, `fsg`, `modemst*` (calibration), `traceability` (the IMEIs), `xbl*`, `abl*`, `tz*`.
- Never relock the bootloader on anything but Fairphone's stock image.

## Step 1: on stock Android, no unlocking (today)

- **nix-on-droid** (F-Droid) for this flake's `home/`; **Termux** as the SSH client
  (`hosts/izels-pi4/termux-ssh-config`).
- From the Pi it's already a first-class device: phone link, ~/Sync, tethering both ways.

## Step 2: unlock the bootloader (wipes the phone twice, reversible)

Done on the Fairphone 6+ on 2026-12-10 (Android 17, FP6.QREL.17.43.0). What it took:

1. Back up: `adb pull /sdcard`, the APKs (`pm path` + `adb pull`), `getprop`, the settings and
   `fastboot oem device-info` / `fastboot getvar all` went to `~/Backups/fairphone-6/` on the Pi.
   App data (Termux's home, notes apps) needs root to read: export it from the apps first.
2. **The way back:** Fairphone's newest factory image, verified against the SHA256 on its
   [manual install page](https://support.fairphone.com/hc/en-us/articles/18896094650513)
   (`~/Backups/fairphone-6/stock/`). That page keeps only the two latest per Android version, and
   had no Android 17 image yet: the way back is Android 16's (it flashes any older or newer build
   as long as the bootloader stays unlocked), then an update to 17 over the air.
3. Developer options: *OEM unlocking* on (it checks online), *USB debugging* on. No unlock code
   was needed on this build.
4. `adb reboot bootloader`, `fastboot flashing unlock`: the phone asks; *Unlock* with the volume
   keys, power to confirm. **Wipes.** ("START" on that screen only starts Android again.)
5. In fastboot again: `fastboot flashing unlock_critical`, confirmed the same way. **Wipes again.**
   Needed for the factory image to restore every partition (its script refuses otherwise).

**The IMEI comes from `traceability`, at every boot** (found 2026-12-13): the modem keeps no IMEI
of its own. Android's vendor daemon `tctd` reads both from the factory `traceability` partition
and writes them into the modem at each start (Fairphone's QMI service 0x2ff); NixOS's
`sos-fp6-imei` does the same (`modules/fairphone/fp6-imei.py`). Without it the modem reports none
and networks refuse the phone ("illegal ME"). Check: `systemctl status sos-fp6-imei` ("SIM slot 1:
written") and `mmcli -m any` (an IMEI line; never paste the number anywhere).
If the networks still refuse the phone with the IMEI right ("roaming not allowed in this area" or
"no suitable cells" in ModemManager's log, on every network type): power off, take the SIM out,
put it back, start. The modem and SIM kept the refusals from the time without an IMEI; restarting
the modem alone (SIM still powered) didn't clear them (2026-12-13).
(Was: "After Fairphone's factory script, boot Android once before anything else: the script
erases `modemst1/2`, with the IMEI". Wrong: an Android boot made Android show the IMEI, but NixOS
still had none afterwards, because it is written again at every boot and never stored.)

**Booting Android once later, keeping NixOS** (done 2026-12-13, chasing the IMEI; not needed for it): Fairphone's
script with `DATA_WIPE="false"` (the zip verified, then every image against its `SHA256SUMS`;
`super.img` unpacked sparse, `dd conv=sparse`, 7 GB in about 6). It rewrites both slots' firmware,
`boot`, `vendor_boot`, `dtbo`, `vbmeta` and `super` (the unlock system: gone), erases `modemst1/2`,
sets slot a (the running one) and leaves `userdata` alone. Android then stops at its recovery
("can't load Android system": it can't read the LUKS disk; never pick "Factory data reset").
Back: Volume Down + Power, `fastboot flash boot_a` the main system's own image
(`/boot/fp6/boot.img`, copied off first), `fastboot erase dtbo_a`, then from NixOS
`sos-fp6-storage unlock-format` and a rebuild put the unlock system back.
- That image's prompt needs a keyboard on the phone: its touch keyboard doesn't react (the touch
  driver is in the initrd; why it gets no touches is open) and the dock's USB doesn't work there
  (the Type-C controller starts with the ADSP, later). So copy the main image off **and** keep a
  way to type: a wired USB-C keyboard, or (2026-12-13's way) the same image with a USB network
  in its initrd, the password sent over the cable.
- Each boot that doesn't finish costs slot a a try; when they're gone ABL stays in fastboot
  ("slot-unbootable:a: yes"): `fastboot set_active a` (the same slot) refills them.
- **Never flash a boot image whose ramdisk is over 23,388,667 bytes** (`maxRamdisk`,
  `pkgs/fairphone-fp6/tools.nix`), nor one larger than `boot_a` (33,333,248 bytes: fastboot
  writes it cut off, without an error), not even once to try. After one failed start every
  NixOS image fails within ~9 s, even known-good ones, warm or after a power-off, **until stock
  Android's boot.img has started once**: `make fp6-recover` (that, then the NixOS image).
  2026-12-13: hand-built images too large, then one with an `etc/systemd/system` entry (it
  replaced the initrd's link to its units: no units, so the initrd died); 7 failed starts
  and two power-offs, then the stock boot.img once and the next image booted.

**Never relock** on anything but the stock image just flashed: Fairphone warns that relocking on
an older security patch can brick the phone. **Never switch slots** (`fastboot set_active`,
qbootctl): postmarketOS's page warns it bricks this phone (EDL to recover).

## Step 3: NixOS on the phone (`boot_a`, `dtbo` erased; the root on the microSD)

**`fastboot boot` doesn't work on the FP6:** its bootloader answers "Booting OKAY" and never
starts the image (a second try: "Failed to load/authenticate boot image: Load Error"); Fairphone's
forum reports the same. So the first start already means writing the boot partition, as
postmarketOS (Nura) does: Android stops starting until step 2's factory image restores it.

On the Pi (aarch64, native). The kernel's first build took about 9 hours there; it compiles
through ccache (`/var/cache/ccache`, `sos.fp6.kernelCcache`), so a change takes minutes.

```sh
nix build --option extra-sandbox-paths /var/cache/ccache \
  .#nixosConfigurations.fairphone-6-plus-image.config.system.build.sdImage -o result-fp6-sd
nix build --option extra-sandbox-paths /var/cache/ccache \
  .#nixosConfigurations.fairphone-6-plus-image.config.system.build.bootImage -o result-fp6-boot
unpack_bootimg --boot_img result-fp6-boot --out /tmp/fp6 --format mkbootimg   # header v2, Nura's offsets
# The root, on the microSD card (in a reader on the Pi), then into the phone:
sudo dd if=result-fp6-sd/sd-image/nixos-fp6.img of=/dev/sdX bs=8M conv=fsync oflag=direct
sudo cmp -n "$(stat -c %s result-fp6-sd/sd-image/nixos-fp6.img)" result-fp6-sd/sd-image/nixos-fp6.img /dev/sdX
```

With the card in the phone (`adb reboot bootloader`):

```sh
fastboot getvar current-slot          # a: write only that slot's partitions
fastboot flash boot_a result-fp6-boot
fastboot erase dtbo_a                 # else ABL applies Android's DT overlays to ours (Nura: the same)
fastboot reboot
```

Check in order: the screen and touch (Phosh's lock screen; the password is the Pi's), SSH over the
cable (`ssh izelnakri@172.16.42.1` from the Pi), charging, Wi-Fi, then the modem. From then on,
`sos.fp6.flashOnRebuild = true;` and each `nixos-rebuild boot` writes the new generation's image
to the running slot's `boot` itself; the one before stays in `/boot/fp6/previous.img`
(`fastboot flash boot_a previous.img` from a computer, if a new one doesn't start).

## Step 4: daily use, and every update after

**Unlock the screen** with the Pi's password (`sos.password`, "testing"; the disk password is a
different one, the Pi's only). The keyboard button on the lock screen opens the on-screen keyboard.
The power button blanks and wakes the screen; holding it powers off.

**Updates** come from the Pi, over the USB cable (the phone is 172.16.42.1 there):

```sh
make fp6-deploy     # build here, copy over, switch there (writes boot_a: sos-fp6-install's checks)
make fp6-hwtest     # sos-fp6-check on the phone: every part, pass / FAIL / known
```

`sos-fp6-check` is the hardware's regression test: run it before and after any kernel, firmware or
package upgrade. "known" parts don't work in mainline yet (and never fail it); one that starts
working shows "now-works".

**Boots confirm themselves** (round 14): the bootloader gives a slot a few tries (GPT bits 51–53 of
`boot_a`) and marks it unbootable when they run out unless something sets "successful" (bit 54);
Android did that, NixOS didn't, so after a few restarts the phone went to fastboot by itself.
`sos-fp6-mark-good` (a timer, 60 s after each boot) sets bit 54 on the running slot only, and
nothing else. Already in that loop: `fastboot set_active a` (same slot) refills the tries.

**Once, on the phone** (a terminal, or SSH from the Pi):

1. **Wi-Fi**: Settings › Wi-Fi, or `nmcli dev wifi connect <name> --ask` (2.4 GHz for sure; 5 GHz
   showed one network here, upstream says not yet). No Wi-Fi yet: the Pi can route for it over
   the cable (NAT on the Pi + `ip route replace default via 172.16.42.2 dev usb0` on the phone;
   round 13 did that by hand for the first download).
2. **Tailscale**: `sudo tailscale up --hostname=izels-fp6-plus` and open the link it prints (or a key
   on the card's FAT partition, as for the Pi: `tailscale-join.nix`). Then from anywhere:
   `mosh izelnakri@izels-fp6-plus`; on the LAN: `izels-fp6-plus.local`.
3. **Mobile data**: the SIM in, its PIN (Phosh asks; or `mmcli -i any --pin=<PIN>`), then
   Settings › Mobile Network (the APN from the built-in list). At boot `sos-fp6-uim` opens the
   SIM's session on the modem (Android's radio layer does that there; without it: "SIM missing").
   Check: `mmcli -m any` (SIM, operator, signal). SMS: Chatty, or `mmcli -m any --messaging-list-sms`.
4. **Waydroid with Google's apps**: online, `sos-waydroid-init` fetches the image by itself (~1 GB,
   once; `journalctl -u sos-waydroid-init`). Then `sos-waydroid-gapps-id`: register the ID it prints
   at google.com/android/uncertified (your Google account), wait a few minutes,
   `waydroid session stop`, open the Play Store.

**Two desktops**: Phosh (the phone) and Hyprland (for a dock with a screen and a keyboard):
`sos-session hyprland`, `sos-session phosh`.

**Apps**: Calls, Chatty (SMS/MMS; Matrix too, through the insecure olm: for private chats use
Fractal), Fractal (Matrix), Web, Console, Camera (Snapshot), Maps, Clocks, Weather, Calculator,
Contacts, Calendar, Files, Image Viewer, Music, Text Editor; Android's through Waydroid.

**Not possible in Waydroid**: calls, SMS, RCS (Android there has no SIM or modem; NixOS has them).

## Step 5: the systems on UFS and the card, encrypted (from the step-3 card system)

`modules/fairphone/storage.nix`. Afterwards:

| where | what |
|---|---|
| UFS `userdata` (LUKS2 `CRYPT_FP6` → btrfs) | **the default system** (`fairphone-6-plus`) |
| card p1 `FP6BOOT` (FAT, 256 MB) | the card system's `boot.img`: `fastboot flash boot_a` it on any FP6 |
| card p2 `CRYPT_FP6_SD` (50 GB) | the second system (`fairphone-6-plus-sd`): `sos-boot sd`, back with `sos-boot ufs` |
| card p3 `CRYPT_FP6_DATA` (50 GB) | `/storage` = `~/Storage`, yours, outside NixOS |
| card p4 `CRYPT_FP6_BACKUP` (the rest) | `/backups` = `~/Backups`: `/` and `/home` every day at 03:00, incremental |

One password at one prompt: unl0kr's on-screen keyboard in the initrd. The card's other
partitions open after it with a key file kept on both roots. Snapshots look like
`/backups/home/2026-12-11_Fri_0300/izelnakri/...`, with `latest` pointing at the newest; every day is
kept for 31 days, then each month's first (`sos-backup --list`; `sos-backup` takes one now).

ABL starts only `boot_a`/`boot_b` on UFS, never a card. So "booting the card" means its boot image
in `boot_a` (`sos-boot sd`, through `sos-fp6-install`'s checks). On a new FP6: unlock it (step 2),
then `fastboot flash boot_a FP6BOOT/boot.img` and `fastboot erase dtbo_a`.

**Keep a way back first:** the running system's boot image on the computer
(`scp izelnakri@172.16.42.1:/boot/fp6/boot.img image-system-boot.img`). If the new system doesn't
start: Volume Down + Power → `fastboot flash boot_a image-system-boot.img` → the card system again.

On the phone, as root, from the step-3 card system (the password comes in on stdin, never as an
argument):

```sh
# Build both systems on the Pi and copy them over: `nix copy --to ssh://izelnakri@172.16.42.1 <path>`.
sos-fp6-storage ufs-format <<< "$PASSWORD"          # erases userdata (Android's data)
sos-fp6-storage install ufs /nix/store/...-nixos-system-izels-fp6-plus-...
sos-fp6-storage copy ufs                            # /home, /var/lib, ssh keys, Wi-Fi, machine-id
sos-boot ufs && systemctl reboot                    # unl0kr asks for the password
# From the UFS system, the card is free: (erases the card)
sos-fp6-storage sd-format /dev/mmcblk0 <<< "$PASSWORD"
sos-fp6-storage install sd /nix/store/...-nixos-system-izels-fp6-plus-...   # the -sd system
sos-fp6-storage copy sd
```

`make fp6-deploy` reads `/etc/sos-fp6-root` (ufs, sd, or none: the image) and builds the matching
system, so a deploy never switches a system onto another root's disks.

Next: a boot menu in the initrd (the Pi's `sos-menu.bash`) to pick UFS or the card at each boot
without `sos-boot`, and USB sticks.

## Waydroid

`virtualisation.waydroid.enable = true;` is on, with Google's apps (`modules/fairphone/waydroid-gapps.nix`,
step 4). The kernel has binder + binderfs (`sos:` in `kernel.config`). Banking/payment apps that
check device integrity won't run in it, nor will RCS.
