# pi4-nas (Raspberry Pi 4 Model B 8GB)

NixOS 26.05, mainline kernel 7.3.5 + mainline DTB, U-Boot → extlinux, cross-built on x86_64.
Verified on the real Pi: boot, HDMI console + Hyprland, Wi-Fi + internet, Bluetooth (BCM4345C0),
sshd, sudo, NetworkManager without sudo, root expanded to the full card.

Login: `izelnakri` / `testing` (temporary — change with `passwd`). Root has the same password.

## Images

| Image | Root FS | Status |
|---|---|---|
| `make pi4-image` → `result-pi4-nas` | ext4 | boot chain verified on the real Pi; that `result-pi4-nas` is an older build without the features below: rebuild (`make pi4-image`) or use btrfs |
| `make pi4-image-btrfs` → `result-pi4-nas-btrfs` | btrfs, zstd | **recommended.** QEMU: 67/67 (2026-11-29, every feature below: locked desktop, VNC, Bluetooth access, VITURE driver, BitBox, audio, Wi-Fi, Bluetooth) |
| `nix build .#images.pi4-nas-btrfs-displaylink` | btrfs + DisplayLink | builds (evdi without pyevdi); see the full image for checks |
| `nix build .#images.pi4-nas-btrfs-full` → `result-pi4-nas-btrfs-full` | btrfs + DisplayLink + Sunshine/Moonlight | QEMU: 71/71 (2026-11-29): everything in the btrfs image + evdi card, DisplayLinkManager starts/stays up (udev starts it on plug-in), Sunshine waits for Hyprland and listens only on tailscale0. Not run on the Pi yet: Moonlight streaming (no Wayland capture in the VM) ⏳ |

Flash (card must be removable + unmounted; ~3 min):

```sh
sudo make pi4-flash DEV=/dev/sdc               # ext4
sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs  # btrfs (recommended)
sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs-full  # btrfs + DisplayLink + Sunshine/Moonlight
lsblk -o NAME,LABEL,FSTYPE /dev/sdc            # NIXOS_SD shows ext4 / btrfs
```

If you run the btrfs card, set `pi4.rootFs = "btrfs";` in `configuration.nix` before any
`make pi4-deploy` (deploys must match the card's root filesystem).

## First-boot test plan (no laptop needed)

Flash `sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs` (or `ROOTFS=btrfs-full` for DisplayLink +
Sunshine). Insert, power on, wait ~2 min. Then, in this order (each step only needs the previous):

1. **Bluetooth, within 5 min of boot:** phone → Bluetooth → pair **izels-pi4** (no code).
   Serial Bluetooth Terminal → izels-pi4 → `login:` izelnakri / testing. You have a shell.
   Missed the window? Any shell: `bt-visible`, or power-cycle.
2. **Wi-Fi** (in that shell): `nmcli dev wifi connect "<SSID>" --ask`; then
   `sudo tailscale up --hostname=izels-pi4`, open the URL on the phone. From now on:
   `ssh izelnakri@izels-pi4` from anywhere.
3. **Desktop:** AVNC → server 127.0.0.1:5900 with SSH tunnel to `izels-pi4` (or `10.44.0.1` over
   Bluetooth after enabling "Internet access" for izels-pi4) → lock screen → password → Hyprland.
   Same on the Quest 3 (AVNC from the store / sideloaded) with the Bluetooth keyboard.
4. **VITURE:** HDMI0 → VITURE HDMI→USB-C cable (USB-A into the Pi) → glasses. Unlock on the
   glasses, `SUPER+G` for head-mouse, `xr-glasses status`.
5. **Audio:** `bt-pair "JBL Tune Beam 2"`. **BitBox02:** plug it in, `systemctl status bitbox-bridge`.
6. Full image only: `https://izels-pi4:47990` (Sunshine, izelnakri / testing) → Moonlight pair.

If something is off, everything is in `/boot/pi4-diagnostics.txt` (readable on any card reader,
written 2 min after boot), and `make run-pi4 ARGS="--ssh izels-pi4"` re-runs every check on the
real Pi in seconds (from any machine with this repo).

## On the Pi

- First boot: ~1–2 min (root resize + Nix store registration), then the HDMI screen shows the
  **Hyprland lock screen** (tty1 logs in by itself, Hyprland starts locked): type the password.
  Config: `/etc/hypr/hyprland.lua` (ported from `static/.config/hypr/hyprland.lua`;
  `~/.config/hypr/hyprland.lua` overrides it). SUPER+Return/Q = foot, SUPER+R = nmtui,
  SUPER+M = exit. Ctrl+Alt+F2 = text console with a normal `login:`.
- Wi-Fi: `nmtui` or `nmcli dev wifi connect "<SSID>" --ask` (no sudo needed).
- Bluetooth: `bluetoothctl` → `power on`, `scan on`.
- Bluetooth keyboard ("Bluetooth 5.1 Keyboard", E6:7A:00:00:2C:8E, from the Quest 3): put it in
  pairing mode once near the Pi; `bt-autopair` pairs (no passkey), trusts and connects it, and it
  reconnects by itself afterwards. Add devices in `pi4.bluetooth.autoPair`. Log: `journalctl -u bt-autopair -f`.
- DisplayLink: `pi4.displaylink.enable = true;` (evdi + DisplayLinkManager 6.3; 6.4 needs its zip
  downloaded by hand, see `modules/raspberry-pi/displaylink.nix`). Off by default for build cost.
- Diagnostics: 2 min after boot `/boot/pi4-diagnostics.txt` (FAT, readable from any card reader:
  nmcli, ip, dmesg, NetworkManager/Bluetooth journal, Hyprland log).

## Peripheral checklist (expect / if not)

Run the first-boot test plan first (it gets you a shell). `$` lines run on the Pi. Over SSH or
Bluetooth, `hyprctl` needs the session first: `export HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1)`.

| Peripheral | Do | Expect | If not |
|---|---|---|---|
| HDMI monitor (HDMI0, port next to USB-C power) | power on with it plugged in | lock screen after ~2 min, password unlocks | `journalctl -b -u getty@tty1`; `tail ~/.hyprland.log` (also in `/boot/pi4-diagnostics.txt`); Ctrl+Alt+F2 for a text login |
| No monitor | boot without HDMI | AVNC shows a 1920x1080 lock screen | `$ hyprctl monitors` should list `PI4-REMOTE`; `$ systemctl --user status wayvnc` |
| Phone: Bluetooth console | pair izels-pi4 ≤5 min after boot; Serial Bluetooth Terminal | `login:` prompt | `$ journalctl -u bt-access -f` while pairing; `bt-visible` reopens the window; on the phone "forget" izels-pi4 and pair again |
| Phone: SSH over Bluetooth | izels-pi4 → enable "Internet access"; Termux `ssh izelnakri@10.44.0.1` | phone gets 10.44.0.x | `$ journalctl -u bt-pan -u bt-access`; `$ ip addr show pan0` (10.44.0.1/24) |
| Phone / Fold / Quest: AVNC | 127.0.0.1:5900 + SSH tunnel (izels-pi4, pi4-nas.lan or 10.44.0.1) | lock screen → password → desktop, keyboard + touch work | SSH alone first (Termux); `$ systemctl --user status wayvnc`; a frozen picture refreshes on the next key press |
| Wi-Fi | `$ nmcli dev wifi connect "<SSID>" --ask` | `nmcli dev` shows wlan0 connected | `$ nmcli dev wifi list`; `$ journalctl -b -u NetworkManager -u wpa_supplicant` |
| Tailscale | `$ sudo tailscale up --hostname=izels-pi4`, open URL | `ssh izels-pi4` works from any tailnet device | `$ tailscale status`; `$ journalctl -u tailscaled` |
| Bluetooth keyboard (E6:7A:00:00:2C:8E) | pairing mode near the Pi (unpair from the Quest first) | types on the lock screen within ~30 s | `$ journalctl -u bt-autopair -f`; `$ bluetoothctl info E6:7A:00:00:2C:8E` |
| Headphones (JBL Tune Beam 2) | pairing mode; `$ bt-pair "JBL Tune Beam 2"` | `wpctl status` shows it as sink; audio plays | `$ systemctl --user status pipewire wireplumber`; `$ bt-pair --find JBL`; mic: `wpctl set-profile <id> headset-head-unit` |
| VITURE One (video) | HDMI0 → VITURE HDMI→USB-C cable, its USB-A into a Pi USB port | lock screen in the glasses (1920x1080) | `$ hyprctl monitors`; `$ cat /sys/class/drm/card*-HDMI-A-1/status`; try another USB port (the cable needs power) |
| VITURE One (head tracking) | `SUPER+G` (or `$ xr-glasses mouse`) | head moves the mouse; `SUPER+SHIFT+G` stops | `$ lsusb \| grep 35ca` (glasses seen on USB); `$ xr-glasses status`; `$ xr-glasses log` |
| VITURE One 3D (Monado, laptop) | `systemctl --user stop xr-driver; monado-service` + an OpenXR app | log shows "VITURE One", SBS 3D | `VITURE_LOG=1 monado-service`; ⏳ untested with real glasses |
| BitBox02 | plug in; open a web wallet (BitBoxApp web / Rabby) | wallet finds the device | `$ systemctl status bitbox-bridge`; `$ ss -ltn \| grep 8178` (listening) |
| DisplayLink adapter (full image) | plug in, screen on its HDMI | second screen in Hyprland | `$ systemctl status dlm` (udev starts it); `$ journalctl -u dlm`; `$ lsmod \| grep evdi`; Hyprland must restart to pick it up: SUPER+M (tty1 logs out, logs in again, locked) |
| Moonlight (full image) | `https://izels-pi4:47990` → pair PIN from Moonlight | desktop streams ~720p30 | `$ journalctl --user -u sunshine -f` ("waiting for Hyprland" until unlocked desktop exists) |
| Quest 3 | AVNC + Termux panels, Bluetooth keyboard paired with the Quest | several Pi windows side by side | same as AVNC row; Limbo emulation below for testing without the Pi |

All of it at once from a laptop (or Termux with the repo): `make run-pi4 ARGS="--ssh izels-pi4"`.

## Audio + Bluetooth headphones (PipeWire)

PipeWire/WirePlumber (`modules/raspberry-pi/audio.nix`): HDMI audio + Bluetooth headsets with A2DP
(music, SBC-XQ) and HFP (microphone, mSBC wideband). Pair once, headphones in pairing mode:
`bt-pair "JBL Tune Beam 2"` (by name, or `bt-pair <MAC>`; scan, pair without passkey, trust,
connect; `bt-pair --find <name>` only prints the MAC). Mic: `wpctl status` → `wpctl set-profile <id> <headset-head-unit…>`.
Headphones are not in `autoPair` on purpose (it would keep reconnecting them away from your phone/laptop).

## Streaming (Sunshine host + Moonlight client), Tailscale-only

`pi4.streaming.sunshine.enable` / `pi4.streaming.moonlight.enable` (on in `images.pi4-nas-btrfs-full`).
Sunshine starts with your login, waits for Hyprland (retries every 10 s; `journalctl --user -u sunshine`) and only listens through `tailscale0`.
Pair: in Moonlight add host `izels-pi4`, open `https://izels-pi4:47990` (izelnakri / testing — change
it there), enter the PIN. The mainline Pi 4 kernel has no HW H.264 encoder, so it's software x264
(superfast/zerolatency): ~720p/30. For coding, `ssh izels-pi4` + tmux is faster than any stream.
Client on the Pi: `moonlight pair <host>` / `moonlight stream <host>` (moonlight-embedded).

## VITURE One XR glasses (`modules/raspberry-pi/xr-glasses.nix`, on by default)

**Wired (in the image):** the glasses are a normal 1920x1080@60 monitor (3840x1080 in their SBS/3D
mode). The Pi 4 has no USB-C video output, so use VITURE's **HDMI to USB-C Adapter Cable**:
micro-HDMI→HDMI from the Pi's HDMI0 port into the adapter, and its **USB-A plug into a Pi USB port**
(power + the USB data link for head tracking, brightness, SBS). Generic HDMI→USB-C adapters give
video only. Hyprland uses whatever output is connected at its preferred mode; no config needed.

Head tracking: XRLinuxDriver (wheaney, official VITURE collaboration; prebuilt aarch64 + VITURE's
closed SDK) runs as a user service and **starts off**: `SUPER+G` / `xr-glasses mouse` = head moves
the mouse, `SUPER+SHIFT+G` / `xr-glasses off`, `xr-glasses status|recenter|log`. Metrics are off;
the binary contains a license client (driver-backend.xronlinux.com) for its paid features.

**Wireless:** no VITURE One mode is wireless; something has to drive the cable. Plug the glasses into
the Z Fold 5 (USB-C DisplayPort out) and run Moonlight there against the Pi's Sunshine (full image,
over Tailscale): the Pi's desktop shows on the glasses with no cable to the Pi.

**Buy this adapter:** VITURE's own *HDMI to USB-C Adapter Cable* (~30 €, viture.com): its USB-A
plug carries the head-tracking data. Generic HDMI→USB-C "AR glasses" adapters (KIHENG, Hagibis,
~20–25 €) give video only: fine as a flat screen, no head tracking. Your DisplayLink adapter
outputs HDMI too, so it would still need one of these; the Pi's second micro-HDMI port already
gives a second screen.

**3D (OpenXR) with Monado — our VITURE driver** (`pkgs/monado-viture`, `pkgs/pi4-rust`):
upstream Monado has no VITURE driver (it has XREAL Air, which Matthew Croughan used with Stardust
XR), so this repo adds one: a Rust core (`viture-core`: VITURE SDK, OpenXR axes, recentering,
prediction, display geometry) behind a 169-line C device in Monado. Tested without glasses:
`nix build .#checks.x86_64-linux.monado-viture -L` boots a VM where a virtual USB device with a
VITURE One's ids appears, and Monado picks the VITURE builder (head = "VITURE One", 2 views,
3D side-by-side on open, back to 2D on close). Not yet run with the real glasses. Use it on the laptop (x86_64 package:
`.#monado-viture`; stop `xr-driver` first, both want the glasses' USB):
`systemctl --user stop xr-driver; monado-service` then any OpenXR app (Stardust XR, xrgears).
On the Pi 4 the GPU is too weak for a stereo 3D compositor at 3840x1080, so the Pi image keeps
the 2D desktop + head-mouse; the laptop (or the Quest 3) is the place for the 3D workspace.

## Development setups: boot the Pi, connect from anything (cable-free)

Nothing to set up on the Pi. Status: ✅ verified (VM test or on the real Pi), ⏳ needs your
hardware to confirm.

**What the Pi does at boot** (default image):
1. Logs `izelnakri` in on tty1 and starts Hyprland **locked** (hyprlock): the HDMI screen
   shows a password field, like a login prompt (`pi4.desktop.alwaysOn`). No monitor? It
   creates a virtual 1920x1080 screen so remote viewers still get a desktop. If Hyprland exits
   (crash, SUPER+M), tty1 logs out and the next session comes up locked again; it never leaves a
   logged-in console behind (Ctrl+C on tty1 logs out too).
2. Shares that desktop over VNC on 127.0.0.1:5900 (only reachable through SSH).
3. Is visible over Bluetooth as **izels-pi4** for 5 minutes (pairing without a code) and
   joins known Wi-Fi. Tailscale needs one login, once per card: `sudo tailscale up
   --hostname=izels-pi4` (do it over Bluetooth SSH if there's no screen); after that
   `izels-pi4` works from anywhere. (Zero-touch would need a Tailscale auth key in the image's
   secrets: not done, it's a credential.)

**One app for screen + keyboard + mouse: AVNC** (Android: phone, Fold, Quest 3; FOSS, F-Droid
or Play). Why AVNC over Moonlight on a Pi 4: VNC sends only the changed parts of the screen
losslessly, so code stays sharp and the Pi stays cool; Moonlight sends video, and the Pi 4 has
no usable hardware encoder (software x264: ~720p30, blurry small text, CPU pegged). Moonlight
is better for video/animation, and from the laptop (hardware encoder). Setup once in AVNC:
- New server → Host `127.0.0.1`, Port `5900` → enable **SSH tunnel**: SSH host
  `izels-pi4` (Tailscale) or `pi4-nas.lan` (same Wi-Fi) or `10.44.0.1` (Bluetooth, see below),
  user `izelnakri`, password (or key).
- Connect → the lock screen → type your password → the desktop. Touch = mouse; the keyboard
  button = keyboard; your Bluetooth keyboard works too (pair it with the phone/Quest).
- Over Bluetooth only (no Wi-Fi anywhere): pair with izels-pi4 in the first 5 minutes after
  boot, turn on "Internet access" for it, then use `10.44.0.1` as SSH host. Bluetooth carries
  ~1–2 Mbit/s: fine for terminals/editors in VNC, slow for big redraws. ⏳

**Text-only, any network: Termux** (`pkg install openssh tmux`): `ssh izelnakri@izels-pi4`,
`pi4-nas.lan` or `10.44.0.1`. No network at all: "Serial Bluetooth Terminal" → izels-pi4 →
`login:` (✅ the whole Bluetooth pairing + serial login runs in `checks.x86_64-linux.bt-access`).

**Meta Quest 3:** AVNC and Termux run as side-by-side panels (several windows = several
screens); the Bluetooth keyboard pairs with the Quest. ✅ The Quest reaches the Pi's SSH over
Wi-Fi (checked via adb). The VITURE HDMI cable does **not** work with a Quest (no video input).
Real 3D (Monado/OpenXR, Matthew Croughan's Stardust XR): WiVRn from a GPU host (the repaired
Omnibook), not the Pi 4. ⏳ The WiVRn server and headset app versions must match (Quest: 26.11;
nixpkgs 26.05: 26.6.2, unstable: 26.9).

**VITURE glasses:** from the Pi: VITURE's HDMI→USB-C cable, a 1080p screen (SUPER+G =
head-mouse). From the **Z Fold 5**: plug the glasses straight into USB-C (video out, no
adapter), Samsung **DeX** on the glasses, AVNC/Termux windows into the Pi, Bluetooth keyboard:
the most cable-free big-screen setup. ⏳

**Moonlight** (Android, on `pi4-nas-btrfs-full` with Sunshine): the Pi's desktop as video,
touch + keyboard included; over Wi-Fi/Tailscale (Bluetooth is too slow for video). ⏳

## Phone access over Bluetooth (`modules/raspberry-pi/bt-access.nix`, on by default)

Nothing to configure on the Pi. Within **5 minutes of boot** (or after `bt-visible`), pair the
phone with **izels-pi4** in its Bluetooth settings (no code). Then, any time:

- **Console, no network needed:** Android app "Serial Bluetooth Terminal" → Devices → izels-pi4 →
  connect → `login:` izelnakri / testing.
- **SSH over Bluetooth:** phone's Bluetooth settings → izels-pi4 → enable "Internet access", then
  `ssh izelnakri@10.44.0.1` (Termux). The phone gets 10.44.0.x; if the Pi is online it shares it.
- **Phone as keyboard/mouse:** any Bluetooth HID keyboard app (the Pi accepts HID input devices;
  BlueZ `uhid` is loaded). ⏳ Simpler: AVNC's keyboard + touchpad already do this inside the session.

During the window anyone nearby could pair (they'd still face the password): change `testing`.
`bluetoothctl remove <MAC>` revokes a device. Logs: `journalctl -u bt-access -f`.

## BitBox02 bridge

`services.bitbox-bridge` (nixpkgs): starts when a BitBox02 is plugged in, web wallets talk to it
on `localhost:8178`.

## Storage

57 GB card: ~6 GB used by the system (closure 5.6 GB), DisplayLink + streaming add ~1–2 GB.
`/boot` (512 MB FAT) holds every generation's kernel/initrd (up to 10): run
`sudo nix-collect-garbage -d` after many deploys, or lower `configurationLimit`.

## Stable SSH address (Tailscale)

Once, on the Pi: `sudo tailscale up --hostname=izels-pi4` and open the printed URL.
Then from any tailnet device: `ssh izelnakri@izels-pi4`. On the LAN without Tailscale:
`ssh izelnakri@pi4-nas.lan` (router DNS; mDNS `.local` is blocked on campus Wi-Fi).
FOSS control server later: Headscale (same client, `--login-server`).

## Fast feedback loop (native, minutes)

```sh
make pi4-deploy                                  # nixinate: cross-build here, switch on the Pi
make run-pi4 ARGS="--ssh izels-pi4"              # ~22 checks in seconds (or --ssh pi4-nas.lan)
```

## Pre-flash verification (QEMU, no hardware)

```sh
make pi4-check                    # static image checks, seconds
make run-pi4                      # raspi4b (real U-Boot path) + virt (A72x4/8G) system checks
make run-pi4 ARGS="--tier uboot"  # U-Boot → extlinux → kernel only, ~1 min
make pi4-vm                       # interactive serial console
```

Runs on Deno (`scripts/run-pi4.ts`, all I/O async). Fails fast on the first FAIL (`--keep-going`
for a full report). Static stage includes a unit test of the keyboard auto-pair script against a
mock `bluetoothctl` (seconds). The virt VM runs its check groups concurrently (Wi-Fi via
mac80211_hwsim, Bluetooth, DisplayLink if enabled, diagnostics, Hyprland config + tty1 autostart +
screenshot, serial login + sudo). A full run takes ~12–13 min on an idle laptop; run nothing
heavy alongside (a kernel build slowed boots 5x). Use it for image/boot-chain changes and the
native loop (`pi4-deploy` + `--ssh`, minutes) for config changes.

## Meta Quest 3 (Limbo, emulated)

Bundle: `~/pi4-nas-limbo/` (also pushed to the headset at `/sdcard/Download/pi4-nas-limbo/`):
`nixos-pi4-nas-btrfs.qcow2` (64G virtual), `Image`, `initrd`, `cmdline.txt`, `SHA256SUMS`.
Limbo VM: ARM64, machine `virt`, CPU `cortex-a72`, 4 cores, 3072 MB, kernel `Image`,
initrd `initrd`, kernel cmdline = contents of `cmdline.txt`, disk = the qcow2 (virtio),
user networking. First boot takes long under emulation (device timeout is set to 30 min).

## Root causes fixed (see git log for details)

- U-Boot: bootable flag on the btrfs partition; `bootcmd` only listed bootflows.
- nixpkgs `make-btrfs-fs.nix`: image files owned by the build user → systemd tmpfiles and
  NetworkManager's Wi-Fi plugin refused them. Fixed builder runs mkfs under `unshare -r`.
- NetworkManager needs `networking.wireless` in D-Bus mode (don't force it off).
- `console=ttyAMA0` occupied the Bluetooth UART. Hyprland 0.57 parses configs as Lua.
- Pi 4 has two DRM cards (v3d render-only, vc4 HDMI): the launcher picks the one with connectors.
