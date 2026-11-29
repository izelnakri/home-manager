# pi4-nas (Raspberry Pi 4 Model B 8GB)

NixOS 26.05, mainline kernel 7.3.5 + mainline DTB, U-Boot → extlinux, cross-built on x86_64.
Verified on the real Pi: boot, HDMI console + Hyprland, Wi-Fi + internet, Bluetooth (BCM4345C0),
sshd, sudo, NetworkManager without sudo, root expanded to the full card.

Login: `izelnakri` / `testing` (temporary — change with `passwd`). Root has the same password.

## Images

| Image | Root FS | Status |
|---|---|---|
| `make pi4-image` → `result-pi4-nas` | ext4 (default) | verified on the real Pi |
| `make pi4-image-btrfs` → `result-pi4-nas-btrfs` | btrfs, zstd | verified in QEMU: 48/49 + the 1 fixed check (all inodes root-owned, resize, services, Wi-Fi, Bluetooth, Hyprland config, keyboard auto-pair unit test) |
| `nix build .#images.pi4-nas-btrfs-displaylink` | btrfs + DisplayLink | builds once (kernel + cross rustc for evdi), then cached |
| `nix build .#images.pi4-nas-btrfs-full` | btrfs + DisplayLink + Sunshine/Moonlight | large one-time build (Boost, FFmpeg, Node.js) |

Flash (card must be removable + unmounted; ~3 min):

```sh
sudo make pi4-flash DEV=/dev/sdc               # ext4
sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs  # btrfs
lsblk -o NAME,LABEL,FSTYPE /dev/sdc            # NIXOS_SD shows ext4 / btrfs
```

If you run the btrfs card, set `pi4.rootFs = "btrfs";` in `configuration.nix` before any
`make pi4-deploy` (deploys must match the card's root filesystem).

## On the Pi

- First boot: ~1–2 min (root resize + Nix store registration), then `pi4-nas login:` on HDMI.
- Logging in on tty1 starts Hyprland (`/etc/hypr/hyprland.lua`, ported from
  `static/.config/hypr/hyprland.lua`; `~/.config/hypr/hyprland.lua` overrides it).
  SUPER+Return/Q = foot, SUPER+R = nmtui, SUPER+M = exit. `NO_HYPRLAND=1` or Ctrl+Alt+F2 = text console.
- Wi-Fi: `nmtui` or `nmcli dev wifi connect "<SSID>" --ask` (no sudo needed).
- Bluetooth: `bluetoothctl` → `power on`, `scan on`.
- Bluetooth keyboard ("Bluetooth 5.1 Keyboard", E6:7A:00:00:2C:8E, from the Quest 3): put it in
  pairing mode once near the Pi; `bt-autopair` pairs (no passkey), trusts and connects it, and it
  reconnects by itself afterwards. Add devices in `pi4.bluetooth.autoPair`. Log: `journalctl -u bt-autopair -f`.
- DisplayLink: `pi4.displaylink.enable = true;` (evdi + DisplayLinkManager 6.3; 6.4 needs its zip
  downloaded by hand, see `modules/raspberry-pi/displaylink.nix`). Off by default for build cost.
- Diagnostics: 2 min after boot `/boot/pi4-diagnostics.txt` (FAT, readable from any card reader:
  nmcli, ip, dmesg, NetworkManager/Bluetooth journal, Hyprland log).

## Audio + Bluetooth headphones (PipeWire)

PipeWire/WirePlumber (`modules/raspberry-pi/audio.nix`): HDMI audio + Bluetooth headsets with A2DP
(music, SBC-XQ) and HFP (microphone, mSBC wideband). Pair once, headphones in pairing mode:
`bt-pair "JBL Tune Beam 2"` (by name, or `bt-pair <MAC>`; scan, pair without passkey, trust,
connect; `bt-pair --find <name>` only prints the MAC). Mic: `wpctl status` → `wpctl set-profile <id> <headset-head-unit…>`.
Headphones are not in `autoPair` on purpose (it would keep reconnecting them away from your phone/laptop).

## Streaming (Sunshine host + Moonlight client), Tailscale-only

`pi4.streaming.sunshine.enable` / `pi4.streaming.moonlight.enable` (on in `images.pi4-nas-btrfs-full`).
Sunshine starts with your login (retries until Hyprland is up) and only listens through `tailscale0`.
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

## Development setups: Quest 3, VITURE, phone

The Pi is the machine you work *on* (SSH + tmux + nvim); the headset/glasses/phone is the screen.
Status: ✅ verified here, ⏳ verified once you try it (needs your hands/hardware).

**Meta Quest 3, multiple screens, works today (no build).** Horizon OS runs Android apps as
side-by-side panels you can place around you:
- *Termux* (installed on your Quest): `pkg install openssh tmux`, then `ssh izelnakri@pi4-nas.lan`
  (or `izels-pi4` once Tailscale runs on both). ✅ The Quest reaches the Pi's SSH server over
  Wi-Fi (checked via adb: `SSH-2.0-OpenSSH_10.6`). Open 2–3 Termux/browser panels = 2–3 screens.
- *Brave/Quest browser* panel for docs, GitHub, the Sunshine web UI.
- *Moonlight* (sideload the Android APK) panel to see the Pi's Hyprland desktop: needs Sunshine,
  i.e. the `pi4-nas-btrfs-full` image. ⏳
- Keyboard: the paired Bluetooth keyboard works with the Quest too.
The VITURE cable does **not** work with a Quest: the Quest has no video input, only Wi-Fi
streaming.

**Quest 3 as a real 3D Monado/OpenXR display (Matthew Croughan's Stardust XR way).** WiVRn
streams a Monado session to the Quest over Wi-Fi (its client is on your Quest). It needs a
host with a GPU video encoder, so the repaired Omnibook, not the Pi 4. ⏳ Requires the server and
headset WiVRn versions to match: the Quest has 26.11, NixOS 26.05 ships 26.6.2, unstable 26.9;
either override `services.wivrn.package` to 26.11 on the laptop or install the matching client
APK. Then run Stardust XR (`stardust-xr-server`, `stardust-xr-flatland` for 2D Wayland apps as 3D
panels) on the laptop with terminals that SSH into the Pi. ALVR (also on your Quest) is the
SteamVR route; Immersed (installed) has no ARM agent, so not for the Pi.

**VITURE glasses.** Wired from the Pi: VITURE's HDMI→USB-C cable (see above): one big 1080p
screen with Hyprland workspaces; head-mouse with SUPER+G. Wired from the **Z Fold 5**: no adapter
at all: its USB-C outputs video, so plug the glasses straight in and use **Samsung DeX** on them:
multiple windows (Termux SSH sessions, Moonlight, browser), Bluetooth keyboard. ⏳ 3D head-tracked
virtual monitors: Monado + our VITURE driver on the laptop (above).

**Android phone as the Pi's screen, keyboard and mouse: Moonlight** (Android app, free/FOSS),
against the Pi's Sunshine (`pi4-nas-btrfs-full` image): the phone shows the Pi's whole Hyprland
desktop, the touchscreen is a trackpad/touch mouse, three-finger tap opens the keyboard (a
Bluetooth keyboard works too). Over Wi-Fi or Tailscale (`izels-pi4`). One app, full desktop.
Over Bluetooth only it is *not* a good fit: Moonlight could connect to 10.44.0.1, but Bluetooth
networking carries ~1–2 Mbit/s with high latency, far below a usable video stream. Over Bluetooth
use text instead: Termux + `ssh izelnakri@10.44.0.1` (one app; tmux for several "screens") or
"Serial Bluetooth Terminal" (no network at all). Termux is the best single app for both: SSH over
Wi-Fi, Tailscale or Bluetooth.

**Android phone as screen + keyboard for the Pi (text):**
- Wi-Fi/Tailscale: Termux `ssh izelnakri@izels-pi4` (or `pi4-nas.lan`). ✅ (SSH path verified
  with run-pi4 --ssh).
- Bluetooth only, no network (see next section): pair within 5 min of boot, then the serial
  console ("Serial Bluetooth Terminal") or `ssh izelnakri@10.44.0.1` over Bluetooth networking.
- Phone as the Pi's keyboard: any Bluetooth HID keyboard app, paired the same way.

## Phone access over Bluetooth (`modules/raspberry-pi/bt-access.nix`, on by default)

Nothing to configure on the Pi. Within **5 minutes of boot** (or after `bt-visible`), pair the
phone with **izels-pi4** in its Bluetooth settings (no code). Then, any time:

- **Console, no network needed:** Android app "Serial Bluetooth Terminal" → Devices → izels-pi4 →
  connect → `login:` izelnakri / testing.
- **SSH over Bluetooth:** phone's Bluetooth settings → izels-pi4 → enable "Internet access", then
  `ssh izelnakri@10.44.0.1` (Termux). The phone gets 10.44.0.x; if the Pi is online it shares it.
- **Phone as keyboard/mouse:** any Bluetooth HID keyboard app.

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
