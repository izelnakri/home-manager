the hotspot + remote-links indicator + SSH guessing slowed but not people (`tests/sos-hotspot.nix`), the boot menu (`tests/pi4-boot-menu.nix`: OCR, GNOME once, rollback, someone holding it over SSH, kexec into another disk), the encrypted disk (`tests/sos-unlock.nix`: disko layout, wrong/right password, kexec loaded, rollback), the dashboard (OCR), Bluetooth pairing + serial login. Not in a VM: whether the Pi's firmware allows kexec (it doesn't with 4 CPUs started: why the unlock system runs on one). |# izels-pi4 (Raspberry Pi 4 Model B 8GB)

NixOS 26.11, mainline kernel 7.3.7 + mainline DTB, U-Boot → extlinux, built on the Pi itself or cross-built on x86_64.
Verified on the real Pi: boot, HDMI console + Hyprland, Wi-Fi + internet, Bluetooth (BCM4345C0),
sshd, sudo, NetworkManager without sudo, root expanded to the full card.

Login: `izelnakri` / `testing`, root the same: **one password**, `sos.password` in
`modules/raspberry-pi/passwords.nix` (also sudo, the lock screen, VNC, Sunshine). Change it there
and switch (`passwd` no longer sticks: users are declarative). The hotspot's: `izelnakri`.

**Reviewing or re-checking by hand:** [MANUAL-TESTS.md](MANUAL-TESTS.md): what to know first,
then every check a machine can't do (radios, screens, pairing), in order.

## Maintaining the Pi from the Pi (no other computer needed)

The repo lives on the Pi (`~/.config/home-manager`, push/pull to GitHub with the Pi's own key).
Change a `.nix` file, then:
```
sudo nixos-rebuild switch --flake ~/.config/home-manager#izels-pi4
```
`izels-pi4` is the same configuration as the image, built **on the Pi**: aarch64 packages come
prebuilt from cache.nixos.org, only this repo's customisations compile (the Hyprland stack,
Sunshine, PipeWire, the Rust tools). The first build takes a few hours; after that a change
takes minutes. A changed kernel/initrd applies at the next reboot (`nixos-rebuild boot` +
`sudo reboot` to do both at once).

**From the Omnibook instead** (much faster than the Pi compiling): in its copy of this repo,
`make pi4-deploy` (or `make pi4-deploy ACTION=boot`). It builds the Pi's exact system on the
Omnibook (ARM emulation, `boot.binfmt.emulatedSystems`: the same cached packages as the Pi; only
this repo's compile), copies it to `izels-pi4` over the fastest link (USB-C cable, hotspot,
Wi-Fi, Bluetooth or Tailscale: sos-route), the Pi downloading cached packages itself, and
switches it there: one prompt, the Pi's sudo password. Rollback as always: the previous generation
in the boot menu. (`izels-pi4-cross`, the cross-compiled variant, stays for images.)

SD card images build on either machine: `make pi4-image-btrfs-full`
(native on the Pi, cross on x86_64), then `make pi4-flash`.
Hot during long builds (80C+ is normal under full load; a heatsink/fan helps): the bar shows it.

**Time zone:** follows wherever the Pi is (`tzupdate`, from the internet address's location),
checked when a network connects and hourly; `sudo systemctl start tzupdate` checks now. Behind a
VPN or Tailscale exit node it sees that place: `sudo timedatectl set-timezone Europe/Istanbul`.
The Wi-Fi country (allowed channels and power) follows the time zone: `iw reg get`.

**Boot menu: which generation, Hyprland or GNOME** (`modules/raspberry-pi/boot-menu.nix`): every
boot shows it on the screen, on **DisplayLink** too (else HDMI), right before the desktop:

    > 7  Hyprland            2026-12-04 10:12   running
      7  GNOME (XR: Breezy)  2026-12-04 10:12
      6  Hyprland            2026-12-02 18:40
    sda  USB drive (encrypted): power off, SD card out, power on

Up/Down + Enter; after 15 s (any key stops the count; was 60 s, which delayed every boot) the running one starts as usual; only the
desktop waits, SSH and Tailscale are up meanwhile. Another
entry reboots into it: an **older generation stays the default** until the next rebuild (a bad
generation is left behind for good), **GNOME is for that boot only**. No screen: no menu, no wait.
From SSH or any terminal (hotspot, Bluetooth, anywhere): `ssh -t izels-pi4 pi4-boot menu` is the
same menu (the screen's count waits while it's open; what you pick there ends the screen's),
`pi4-boot` lists them, `pi4-boot use 41` (from now on), `pi4-boot gnome` / `pi4-boot hyprland`
(reboot into it). **Other disks** (the USB drive while booted off the card, the card from the USB
drive) are listed too. Starting one from here needs kexec, which needs CPUs Linux can stop
(PSCI); the Pi 4's firmware starts them with spin-table, so here it says how to start it
instead (`pi4-boot disk /dev/sda` once there's PSCI, e.g. TF-A as the firmware's armstub).
U-Boot's own menu still comes first on HDMI (2 s, number + Enter): if a generation is so broken
that Linux shows nothing, that one, or `pi4-boot use N` over SSH, gets you back.
**GNOME** (`modules/raspberry-pi/gnome.nix`): the shell, Settings, Files, a terminal and a text
editor, GDM's login screen, and **Breezy Desktop** (the XR desktop, below); Hyprland stays the
default. Only in generations the Pi built itself (cross builds from the laptop leave GNOME out).

## Images

| Image | Root FS | Status |
|---|---|---|
| `make pi4-image` → `result-izels-pi4-ext4` | ext4 | boot chain verified on the real Pi |
| `make pi4-image-btrfs` → `result-izels-pi4-btrfs` | btrfs, zstd (compressed at build: 5.8 GB) | **recommended.** QEMU: 81/81 (2026-11-29): locked desktop, VNC, Bluetooth access + keyboard auto-pair, DisplayLink, MHS screen dashboard, VITURE driver, BitBox, audio, Wi-Fi, /home snapshots |
| `make pi4-image-btrfs-full` → `result-izels-pi4-full` (`.#izels-pi4-image-full`) | btrfs + DisplayLink + Sunshine/Moonlight | QEMU: 71/71 (2026-11-29): everything in the btrfs image + evdi card, DisplayLinkManager starts/stays up (udev starts it on plug-in), Sunshine waits for Hyprland and listens only on tailscale0. Not run on the Pi yet: Moonlight streaming (no Wayland capture in the VM) ⏳ |

Flash (card must be removable + unmounted; ~3 min):

```sh
sudo make pi4-flash DEV=/dev/sdc               # ext4
sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs  # btrfs (recommended)
sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs-full  # btrfs + DisplayLink + Sunshine/Moonlight
lsblk -o NAME,LABEL,FSTYPE /dev/sdc            # NIXOS_SD shows ext4 / btrfs
```

Reflashing keeps the Pi's identity: before writing, `pi4-flash` copies the old card's
Bluetooth bonds, Tailscale node, SSH host key and Wi-Fi networks (`scripts/pi4-identity.sh`,
held in root-only `/run` meanwhile) and puts them on the new card. So the keyboard and phone
reconnect, `izels-pi4` stays the same Tailscale device (no `izels-pi4-1`), SSH sees the same
host. A brand-new card: nothing to keep (pair/join once). Deploys build for btrfs
(`pi4.rootFs = "btrfs"` in the host config, matching the card).

## First-boot test plan (no laptop needed)

Flash `sudo make pi4-flash DEV=/dev/sdc ROOTFS=btrfs` (or `ROOTFS=btrfs-full` for DisplayLink +
Sunshine). Insert, power on, wait ~2 min. Then, in this order (each step only needs the previous):

1. **Bluetooth:** phone → Bluetooth → pair **izels-pi4**. The Pi shows "Pair <phone>? <code>"
   (MHS screen + desktop notification): click it or press **SUPER+Y**. No screen or keyboard? Join
   the Pi's Wi-Fi "izels-pi4" (`izelnakri`, there ~30 s after boot without a known network),
   `mosh izelnakri@izels-pi4`, run `bt-visible`, then pair: 2 minutes without a code. Serial
   Bluetooth Terminal → izels-pi4 → `login:`. You have a shell.
2. **Wi-Fi** (in that shell, if it isn't a known network): `nmcli dev wifi connect "<SSID>" --ask`.
   Tailscale then joins by itself (key placed by `pi4-flash`, see "Stable SSH address"; no key:
   `sudo tailscale up --hostname=izels-pi4`). From now on: `mosh izelnakri@izels-pi4` from anywhere.
3. **Desktop:** AVNC → server 127.0.0.1:5900 with SSH tunnel to `izels-pi4` (also over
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
  `~/.config/hypr/hyprland.lua` overrides it). SUPER+Return/Q = alacritty (herdr), SUPER+R = nmtui,
  SUPER+M = exit. Ctrl+Alt+F2 = text console with a normal `login:`.
  Top bar: the omnibook's ironbar (`home/ironbar.nix`, `static/.config/ironbar`), hidden until the
  mouse touches the top edge; on screens under 1400 px wide its widgets drop their `[…]` details.
- Wi-Fi: **`sos-wifi`** (any console, also the Bluetooth serial one: numbered list, pick, type
  the password), or `nmtui` on a real terminal, or `nmcli dev wifi connect "<SSID>" --ask`.
  No sudo needed. Joined networks are remembered; the default profile stays.
- Bluetooth: `bluetoothctl` → `power on`, `scan on`.
- Bluetooth keyboards and mice: within 2 min after `bt-visible`, put one in pairing
  mode near the Pi: it's paired (no passkey), trusted and connected by itself, and reconnects
  afterwards. Multi-device keyboards: any channel works (each channel has its own address; a
  channel bonded to the Quest has to be put in pairing mode again). Phones/headphones are never
  auto-paired. `sos.bluetooth.autoPair` lists addresses to pair even outside the window.
  Log: `journalctl -u bt-autopair -f`.
- DisplayLink (on by default): plug the adapter in any time, also while logged in; its screen
  joins the desktop (evdi + DisplayLinkManager 6.3; 6.4 needs its zip downloaded by hand, see
  `modules/raspberry-pi/displaylink.nix`). DisplayLinkManager is closed source; here it runs as
  its own throwaway user with no root rights, no network traffic and no access to /home, only the
  adapter and its screen (`modules/displaylink-sandbox.nix`).
- Diagnostics: 2 min after boot `/boot/pi4-diagnostics.txt` (FAT, readable from any card reader:
  nmcli, ip, dmesg, NetworkManager/Bluetooth journal, Hyprland log).

## Peripheral checklist (expect / if not)

Run the first-boot test plan first (it gets you a shell). `$` lines run on the Pi. Over SSH or
Bluetooth, `hyprctl` needs the session first: `export HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1)`.

| Peripheral | Do | Expect | If not |
|---|---|---|---|
| HDMI monitor (HDMI0, port next to USB-C power) | power on with it plugged in | lock screen after ~2 min, password unlocks | `journalctl -b -u getty@tty1`; `tail ~/.hyprland.log` (also in `/boot/pi4-diagnostics.txt`); Ctrl+Alt+F2 for a text login |
| No monitor | boot without HDMI | AVNC shows a 1920x1080 lock screen | `$ hyprctl monitors` should list `PI4-REMOTE`; `$ systemctl --user status wayvnc` |
| Phone: Bluetooth console | pair izels-pi4 (SUPER+Y on the Pi, or after `bt-visible`); Serial Bluetooth Terminal | `login:` prompt, then commands + their output as plain text; M1 macro `03` = Ctrl+C | `$ journalctl -u bt-access -f` while pairing; `bt-visible` reopens the window; on the phone "forget" izels-pi4 and pair again |
| Phone: SSH over Bluetooth | izels-pi4 → enable "Internet access"; Termux `mosh izelnakri@izels-pi4` | phone gets 10.44.0.x | `$ journalctl -u bt-pan -u bt-access`; `$ ip addr show pan0` (10.44.0.1/24) |
| Laptop: USB-C cable | wall supply out, Pi's USB-C (power) port → laptop (it powers the Pi), `mosh izelnakri@10.45.0.1` (or `izels-pi4.local`); serial: `screen /dev/ttyACM0` | laptop gets 10.45.0.x (its internet unchanged); a phone as the host (Android) gets the Pi as its router and DNS (`izels-pi4` resolves, NAT to the Pi's internet); `login:` on the serial port | `$ systemctl status usb-gadget usb-gadget-dhcp`; `$ ip addr show usb0` (10.45.0.1/24); `cat /sys/kernel/config/usb_gadget/pi4/UDC`; a charge-only cable carries no data |
| Phone / Fold / Quest: AVNC | 127.0.0.1:5900 + SSH tunnel (izels-pi4; izels-pi4.local on the same Wi-Fi without Tailscale) | lock screen → password → desktop, keyboard + touch work | SSH alone first (Termux); `$ systemctl --user status wayvnc`; a frozen picture refreshes on the next key press |
| Wi-Fi | `$ nmcli dev wifi connect "<SSID>" --ask` | `nmcli dev` shows wlan0 connected | `$ nmcli dev wifi list`; `$ journalctl -b -u NetworkManager -u wpa_supplicant` |
| Tailscale | `$ sudo tailscale up --hostname=izels-pi4`, open URL | `mosh izels-pi4` works from any tailnet device | `$ tailscale status`; `$ journalctl -u tailscaled` |
| Bluetooth keyboard / mouse | within 2 min of `bt-visible`, pairing mode near the Pi (any channel) | types on the lock screen within ~30 s | `$ journalctl -u bt-autopair -f` ("paired <MAC> (<name>, pairing window)"); `$ bluetoothctl devices`; window closed? `bt-visible` |
| Headphones (JBL Tune Beam 2) | pairing mode near the Pi (auto-paired: `sos.bluetooth.autoPair`), then `$ sos-headset test` | chime in the headphones, your 5 s recording played back, back to music mode (`result: sound=y microphone=y`). They're the default output while connected (above HDMI/DisplayLink), so Brave plays there; microphone for Brave/calls: `sos-headset mic`, back: `sos-headset music`. Tested without headphones: `checks.sos-headset` | `$ systemctl --user status pipewire wireplumber`; `$ bt-pair --find JBL`; mic: `wpctl set-profile <id> headset-head-unit` |
| VITURE One (video) | HDMI0 → VITURE HDMI→USB-C cable, its USB-A into a Pi USB port | lock screen in the glasses (1920x1080) | `$ hyprctl monitors`; `$ cat /sys/class/drm/card*-HDMI-A-1/status`; try another USB port (the cable needs power) |
| VITURE One (head tracking) | `SUPER+G` (or `$ xr-glasses mouse`) | head moves the mouse; `SUPER+SHIFT+G` stops | `$ lsusb \| grep 35ca` (glasses seen on USB); `$ xr-glasses status`; `$ xr-glasses log` |
| VITURE One 3D (Monado, laptop) | `systemctl --user stop xr-driver; monado-service` + an OpenXR app | log shows "VITURE One", SBS 3D | `VITURE_LOG=1 monado-service`; ⏳ untested with real glasses |
| BitBox02 | plug in; open a web wallet (BitBoxApp web / Rabby) | wallet finds the device | `$ systemctl status bitbox-bridge`; `$ ss -ltn \| grep 8178` (listening) |
| DisplayLink adapter | plug in any time (also logged in), screen on its HDMI | second screen joins Hyprland within a few seconds | `$ systemctl status dlm` (udev starts it); `$ journalctl -u dlm`; `$ lsmod \| grep evdi`; `hyprctl monitors`; if the screen stays dark: SUPER+M (Hyprland restarts locked, picks it up) |
| Moonlight (full image) | `https://izels-pi4:47990` → pair PIN from Moonlight | desktop streams ~720p30 | `$ journalctl --user -u sunshine -f` ("waiting for Hyprland" until unlocked desktop exists) |
| MHS screen (after the dashboard deploy) | screen on the GPIO header (pin 1 = the corner pin near the SD card side), boot | dashboard within ~1 min of boot; clock ticks; your login + last command appear | `$ journalctl -u sos-dashboard`; `$ cat /sys/class/graphics/fb*/name` (expect `fb_ili9486`); `$ dmesg \| grep -i -E 'fbtft\|ili9486\|spi'`; colours wrong/garbled: try `pi4.screen.model` |
| Quest 3 | AVNC + Termux panels, Bluetooth keyboard paired with the Quest | several Pi windows side by side | same as AVNC row; Limbo emulation below for testing without the Pi |

All of it at once from a laptop (or Termux with the repo): `make run-pi4 ARGS="--ssh izels-pi4"`.

## MHS screen + dashboard (`modules/raspberry-pi/mhs-screen.nix`, on by default)

The small SPI screen on the GPIO header shows a live dashboard by itself: no setup, it starts
when the panel's framebuffer appears (and does nothing on a Pi without one).

![dashboard, landscape](docs/dashboard-landscape.png) ![dashboard, portrait](docs/dashboard-portrait.png)

- **izels-pi4 card:** uptime, Tailscale address; power: battery %, charging (green) / on
  battery (yellow, red when low), time to full/empty, charge history behind (laptops, phones),
  or the Pi's supply check ("power ok" / red "LOW POWER": weak USB-C supply).
- **CPU / GPU / MEM / DISK:** value, bar, detail (temperature, clock, load / outputs / GB),
  history chart behind; DISK: used space over time with reads (cyan) and writes (orange).
- **Wi-Fi:** `SSID (signal%)`, `↑tx ↓rx` (the status bar's format), band, bitrate, IP; the
  throughput chart behind (download area, upload line).
- **Bluetooth:** adapter name, visible (pairing window), paired count, connected devices with
  battery levels.
- **Users:** everyone logged in (desktop / ssh / bt serial / console), since when, last action
  (or "locked"), and their **last command** (`› git push …`; the zsh hook writes it to RAM,
  readable only by the dashboard; off: `pi4.screen.showCommands = false`).
- Landscape (480x320) or portrait (any taller screen) layouts, scaled to the screen (the same
  binary runs on a phone-sized framebuffer). Clock, name: `pi4.screen.name`.

Orientation: `pi4.screen.rotate = 270` in the host config (landscape with the Pi's power cable
on top; 90 = the other way round, 0/180 portrait). Takes effect after a reboot (device tree).

Driver: the vendor's (goodtft LCD-show, newest release, Mar 2024) init sequence and settings
as a device-tree overlay for the mainline kernel's fbtft driver. Default model **MHS-3.5"**;
if yours says otherwise on its back: `pi4.screen.model = "mhs35ips" | "mhs395" | "mhs35b" |
"mhs32" | "mhs24"` (`mhs35b` has no touch). Upside down: `pi4.screen.rotate = 270`.
It can't disturb the rest: the panel is a plain framebuffer (Hyprland, VNC, Sunshine only use
DRM cards), the HDMI console stays on HDMI, the touch layer is ignored by the desktop.

Dashboard: `pkgs/sos-rust/crates/sos-dashboard` (Rust: flexbox layout via taffy, fontdue text,
straight to /dev/fbN, only changed rows sent over SPI; unprivileged throwaway user). Try it
anywhere: `sos-dashboard --print --once` (data as text), `sos-dashboard --demo --once --out x.ppm`.
Tested: `nix build .#checks.x86_64-linux.sos-dashboard -L` (VM: real framebuffer, OCR, a login +
its command shown, command files private, sandbox).

## Your shell: Home Manager (`home/pi4.nix`) + diagnostics (`sd diag`)

`home/pi4.nix` is the Pi's whole user config in one file (built with the system, so
`make pi4-deploy` updates it): zsh (vi keys, history, the omnibook's prompt + @host,
suggestions/highlighting on real terminals only), git + delta (`home/git.nix`, the omnibook's,
shared), tmux (the omnibook's `tmux.conf` + theme), fzf (Ctrl+R), direnv + nix-direnv
(`use flake` dev shells), `sd` with the same `~/scripts` tree, **nvim** with the omnibook's
config (`static/.config/nvim`, copied writable at each deploy; plugins install on first start,
~5 min, with gcc/make/rg/fd/unzip/tree-sitter/delve for them and nix-ld for mason's binaries;
`make test-fresh-install` in that folder repeats a first start in an empty home and fails on
any error), **pass**, **brave**.
pass: once, import your GPG key (`gpg --import`) and clone your store to `~/.password-store`. It reuses the files in `static/`, so improving one improves
both machines; the omnibook's `users/izelnakri/default.nix` is unchanged.

**Terminal: alacritty → herdr** (`home/pi4.nix`): the omnibook's alacritty and herdr configs,
plus on the Pi:
- **Dev layout** (the omnibook tmux session's 2x2 grid, top-left zoomed: `prefix+z` shows all
  four): built by itself when herdr starts fresh; in any new tab `prefix+alt+4` (or
  `herdr-dev-layout`). Prefix is `C-a`, like tmux.
- **Bottom bar** (the tmux status line, as herdr status entries, refreshed every 5–60 s):
  `WIFI <network> <signal>% TS` (or `HOTSPOT <n>`) · `BT <devices + battery>` · disk · CPU %
  and clock (`CAPPED` = slowed by heat, `LOW-V` = weak power supply) · temperature · memory ·
  zoom · date, in the tmux bar's blue; 🟠/🔴 mark what the top bar colours orange/red (usage
  from 75%/90%; temperature: 🟠 from 70C, 🔴 HOT from 80C). Each is a script in
  `static/scripts/<name>/check`, shared with the omnibook's tmux bar and the top bar (ironbar).
- zsh: **Ctrl+F** takes the grey suggestion, **Ctrl+K/J** search history by what's typed.

Diagnostics, one script per area (`static/scripts/diag/`, plain bash: the Pi, Limbo on the
Quest, the laptop):

```sh
sd diag                 # list: system cpu memory disk gpu network bluetooth usb sensors access bench all
sd diag all --quick     # everything but the benchmark
sd diag all --save      # + ~/diag-<host>-<date>.txt, e.g. from Limbo on the Quest
sd diag access          # what this user may do: sudo, groups, /dev/kvm, DRM, fb, uinput, namespaces
sd diag bench           # ~20 s: sha256, memory copy, disk write/read MB/s
```

## Audio + Bluetooth headphones (PipeWire)

PipeWire/WirePlumber (`modules/raspberry-pi/audio.nix`): HDMI audio + Bluetooth headsets with A2DP
(music, SBC-XQ) and HFP (microphone, mSBC wideband). Pair once, headphones in pairing mode:
`bt-pair "JBL Tune Beam 2"` (by name, or `bt-pair <MAC>`; scan, pair without passkey, trust,
connect; `bt-pair --find <name>` only prints the MAC). Mic: `wpctl status` → `wpctl set-profile <id> <headset-head-unit…>`.
Headphones are not in `autoPair` on purpose (it would keep reconnecting them away from your phone/laptop).

## Phone link: KDE Connect (`sos.phoneLink`, `modules/phone-link.nix`)

The phone as part of the Pi (and the Omnibook): shared clipboard, its notifications here (reply
too), files and links both ways, the phone as touchpad + keyboard, media controls, SMS from the
desktop. Valent (KDE Connect's GTK implementation) runs from login.

- **Pair once:** phone → install KDE Connect, same Wi-Fi or the Pi's hotspot → it lists
  `izels-pi4` → Pair → accept in Valent (`valent` opens its window). Away from home, over
  Tailscale: app → ⋮ → Add devices by IP → the Pi's Tailscale address (`tailscale ip -4`).
- **Security:** TCP/UDP 1714-1764; nothing works before both sides accepted the pairing (TLS).
- **If not:** `systemctl --user status valent` (it waits for the desktop).

## ~/Sync on all your devices (`sos.sync`, `modules/sync.nix`)

One folder, `~/Sync`, the same on the Pi, the Omnibook and your phone (Syncthing). Nothing else
is synced: it takes only the space of what you put in it.

- **Pair your machines once:** `sos-sync pair omnibook` (over SSH: each adds the other).
- **The phone:** Syncthing-Fork (F-Droid) → + → scan `sos-sync qr` → then `sos-sync accept` here; the
  folder appears on the phone (accept it). In the app: Settings → Run conditions → Wi-Fi only.
- **Data plan:** on a metered connection (phone tethering, a mobile hotspot) it pauses by itself
  and resumes on Wi-Fi/Ethernet. No relays (no third-party servers carry your files): devices
  connect directly or over Tailscale, by name (the fastest link, sos-route).
- **Status:** `sos-sync` (this device's ID, the folder, who's connected); `sos-sync pause` /
  `resume`; http://127.0.0.1:8384 (Syncthing's page, this machine only).
- **Security:** TLS between paired devices only; ports 22000 (TCP/UDP), 21027 (UDP, discovery).

## Printing (`sos.printing`, `modules/printing.nix`)

Any printer, Wi-Fi or USB, from any app's Print dialog or `lp file.pdf`:

- **Wi-Fi / Ethernet:** nothing to set up. Printers on the same network show up by themselves
  and print driverless (IPP Everywhere / AirPrint / Mopria: nearly every printer since ~2013):
  `lpstat -e` lists them. A printer's own Wi-Fi (Wi-Fi Direct): join it with `sos-wifi` first.
- **USB:** driverless when it speaks IPP-over-USB (ipp-usb, most recent printers); older ones
  with the bundled free drivers (Gutenprint, HP, Brother, Epson, Samsung/Xerox, ZjStream): add
  it once in `system-config-printer` (Hyprland) or GNOME Settings → Printers.
- **Options:** `lp -d <printer> -n 2 -o sides=two-sided-long-edge -o media=A4 file.pdf`;
  queue `lpstat -o`, cancel `cancel -a`. CUPS's page: http://localhost:631 (this machine only).
- **Security:** nothing is shared to the network (CUPS on localhost); only mDNS is open, to find
  printers.
- **If not:** `lpstat -e` empty → printer on another network/VLAN or mDNS blocked by the router:
  add it by address in `system-config-printer` (`ipp://<address>/ipp/print`);
  `journalctl -u cups -u ipp-usb`.

## Streaming (Sunshine host + Moonlight client)

On `izels-pi4-image-full` (what the Pi runs). Sunshine starts with your login, waits for Hyprland, and
accepts Moonlight through Tailscale (`sos.streaming.sunshine.lan = true` also allows the local
network, where Moonlight finds the Pi by itself; change the password first, see below).

Pair a device once: Moonlight → add host `izels-pi4` → it shows a PIN → on the Pi (SSH or the
serial console) `sos-moonlight-pair 1234` (asks the streaming password, `testing` for now;
change it at `https://izels-pi4:47990`). Then stream "Desktop". Software x264 (no HW encoder
on the mainline Pi 4 kernel): ~720p/30. Client on the Pi: `moonlight pair|stream <host>`.

Which app over which link:

| | Bluetooth only | Local network | Tailscale (any network) |
|---|---|---|---|
| SSH | `mosh izelnakri@izels-pi4` (phone: "Internet access" on), or the serial app | `izels-pi4.local` | `izels-pi4` |
| AVNC (desktop) | SSH tunnel to `izels-pi4`, slow (~1-2 Mbit/s) | SSH tunnel to `izels-pi4.local` | SSH tunnel to `izels-pi4` |
| Moonlight | no (video needs ~10+ Mbit/s) | with `sunshine.lan = true` | yes |

Over the internet without Tailscale: not offered (it would mean exposing SSH/VNC/streaming
ports publicly, and campus networks don't forward ports anyway); Tailscale is that path.

## Streaming & web development from other devices: the fastest path, and seeing it

(`modules/raspberry-pi/remote.nix`; ✅ `checks.x86_64-linux.sos-hotspot`: a virtual phone joins
the hotspot, gets DHCP, reaches SSH + a dev server, shows in `sos-links`.)

**`sos-access`** prints every way in right now (Tailscale, Wi-Fi/LAN, hotspot, Bluetooth,
screens) with the current addresses and states, then who's connected; `sos-access qr` adds
the hotspot's join QR code. Works on the Bluetooth serial console too.

**The Pi's own Wi-Fi "izels-pi4" (password `izelnakri`) is there on every network the chip allows**
(`sos-netd`, decided every 10 s from what the Pi finds; the Wi-Fi card on the MHS screen and
`sos-access` say which), so any device, yours or borrowed, gets in with a password:

| The Pi's network | Hotspot | Why |
|---|---|---|
| Wi-Fi on **5 GHz** | **on, alongside it** (same channel), sharing its internet | idle: no cost; busy: shares airtime |
| Wi-Fi on **2.4 GHz** | **on, alongside it** (`sos.hotspot.alongside24GHz = false` to turn off) | idle: no cost; busy: Bluetooth's band, headphones may stutter |
| 5 GHz on a channel the chip refuses (DFS 52–144, country rules) | off for 30 min, then retried | hardware limit |
| **Ethernet**, no Wi-Fi | **on**, the whole radio, sharing Ethernet | free |
| **no Wi-Fi for 30 s** (also while on a phone's Bluetooth internet) | **on** (never unreachable); idle 10 min → retries known Wi-Fi for 1 min | a Wi-Fi connection in progress (boot) gets up to 90 s first |

**As fast as the chip allows:** alongside Wi-Fi the hotspot takes the uplink's width (802.11ac
80 MHz on a 5 GHz router like yours: the Pi 4's widest; 20 MHz on 2.4 GHz). If the chip refuses
that, it starts with plain 802.11n 20 MHz at once. The rescue hotspot (no Wi-Fi) tries 80 MHz
too. WPA2: the chip can't do WPA3 as an access point. `sos-access` shows which it runs.

Router you control? Put its 5 GHz on channel **36–48** (admin page → Wireless → 5 GHz →
Channel; 80 MHz): no radar waits, every device supports it, and the hotspot runs alongside. On a
DFS channel the Pi has no hotspot while on that network: then it's Tailscale, Bluetooth, or a
screen + keyboard (also the only gap in "any device gets in").
Its password is always `izelnakri` (`sos-access qr`: the join QR). From a new place: join
"izels-pi4", or the Bluetooth serial console → `sos-wifi` to join the local Wi-Fi.
Fastest way in, best first: Ethernet → the hotspot (1 hop) → same Wi-Fi → Tailscale direct →
Tailscale relay → Bluetooth; `sos-links` shows each device's real route and round trip.

**SSH passwords only over your own links:** Tailscale, the Pi's hotspot, Bluetooth, the Pi
itself. On any other network (shared Wi-Fi, campus, cafés) SSH takes keys only, so nobody
there can try passwords. From your devices just use `izels-pi4` (Tailscale) or add a key
(`ssh-copy-id izelnakri@izels-pi4`).
Guessing is slowed per address (OpenSSH's `PerSourcePenalties`, `modules/raspberry-pi/remote.nix`):
a failed connection adds 5 s that wear off in real time, and an address is refused only while it
owes more than 60 s (at most 10 min). A person retyping a wrong password, however many times, is
never blocked; a script firing attempts in parallel is held to ~3 guesses per 5 s. Tailscale
devices are never slowed. (`tests/sos-hotspot.nix`: 21 wrong then the right one gets in; a burst
is refused.)

**Routes, fastest first.** Every device picks one; the Pi's screen and `sos-links` show which:

| Route | What it means | How you get it | Address of the Pi |
|---|---|---|---|
| `hotspot` | your device is on the Pi's own Wi-Fi: 1 radio hop, no router, no internet needed | `sos-hotspot on` on the Pi | `10.42.4.1` |
| `lan` | same Wi-Fi/router (Tailscale or not) | both on the same network | `izels-pi4` (Tailscale) or `izels-pi4.local` |
| `direct` | Tailscale peer-to-peer across the internet | different networks that allow UDP | `izels-pi4` |
| `relay xxx` | through a Tailscale relay (city code): works anywhere, slowest | networks that block UDP (campus, hotels) | `izels-pi4` |

**See it:**
- On the MHS screen, under USERS, one row per remote device:
  `● omnibook  moonlight ssh  hotspot 3.8 ms  ↑1.1 MB/s`.
  - A **filled dot** means a direct path. A **hollow ring** means relayed.
  - **Colour** gives the round trip: green under 30 ms, yellow up to 100 ms (or relayed), orange slower.
  - The ↑ rate is what the Pi sends that device; a running stream is typically 0.5–2 MB/s.
- `sos-links` on the Pi prints the same as text (works over SSH and the Bluetooth serial console).
- From any other device: `tailscale ping izels-pi4` ("via 192.168.x.x" = direct, "via DERP" = relay).
- Where the data comes from:
  - Tailscale's local API: each device's path, plus a ping every 10 s;
  - the kernel's TCP round-trip times: SSH, Moonlight setup, VNC through SSH, dev servers;
  - the hotspot's DHCP leases.

  Limit: a device without Tailscale that only uses UDP (Moonlight with `sunshine.lan = true`, mosh) shows up only while it's on the hotspot.

**The Pi's own hotspot**, for when there's no Wi-Fi, a bad Wi-Fi, or you want the fastest link:
```
sos-hotspot on         # Wi-Fi "izels-pi4" (5 GHz if allowed, else 2.4), prints password + QR code
sos-hotspot            # status: band, password, devices on it
sos-hotspot qr         # the join QR code again (phone camera → join)
sos-hotspot off        # back to the Pi's saved Wi-Fi networks
```
- **The password** is always `izelnakri` (`sos.hotspot.password`, in `remote.nix`): a fixed one is never a
  lockout. It's public like this repo; SSH still asks for your login password.
- **Devices on the hotspot reach SSH and mosh** at `izels-pi4` (10.42.4.1), as on any network: its password
  is public. Dev servers, Moonlight, the `*.izels-pi4` pages: over Tailscale (which also runs over the
  hotspot while the Pi shares internet there), or an SSH tunnel (`ssh -L`).
- **Safety net:** if nobody joins within 10 minutes, it switches itself off.
- **Started over SSH on Wi-Fi?** It warns you, finishes in the background, and you reconnect with `mosh izels-pi4`.
- **While it's on, the Pi has no internet over Wi-Fi.** So there's no Tailscale either, and `izels-pi4` is the Pi there (10.42.4.1).
- **Moonlight:** over Tailscale (`izels-pi4`), also when on the hotspot.
- **Phone as the hotspot instead** (the Pi joins it with `sos-wifi`): the phone keeps mobile internet and the Pi gets it too. Pi ↔ phone is then one hop as well.

**Best streaming, per app:**

| App | Best for | Settings |
|---|---|---|
| **AVNC** (Android/Quest) | coding, terminals, static desktop: sharp text, light on the Pi | SSH tunnel to the route's address (table above); quality: medium, "Tight" encoding |
| **Moonlight** / Artemis (Android/Quest), moonlight-qt (NixOS) | video, scrolling, animation | 1280×720, 30 fps, 5–10 Mbit/s; the Pi encodes in software, more just stutters. Fastest on `hotspot`/`lan` |
| **mosh** + tmux | terminal work on flaky links: survives Wi-Fi drops, network changes, sleep; instant typing | `mosh izelnakri@izels-pi4`. Client: Termux `pkg install mosh`, NixOS `nix shell nixpkgs#mosh` |
| **mosh** + tmux | terminal, everywhere (survives drops and network switches) | `mosh izelnakri@izels-pi4` |

**Web development:**
- Run dev servers on the Pi bound to all addresses (`vite --host`, `next dev -H 0.0.0.0`, `python -m http.server`).
- Open them from any device:

  | Device is on | Open |
  |---|---|
  | the tailnet | `http://izels-pi4:5173` |
  | the hotspot (or anywhere else) | `ssh -L 5173:localhost:5173 izels-pi4`, then `http://localhost:5173` |
  | the same LAN | the same, or Tailscale |

  - All ports are open on Tailscale: tailnet devices are yours.
  - On other networks, only SSH and mosh are reachable.
- HTTPS (needed for service workers, camera/mic, PWAs on phones):
  `tailscale serve --bg --https=8443 5173` gives `https://izels-pi4.<tailnet>.ts.net:8443`, with a real certificate. Port 443 is taken by the Sunshine web UI.

## Everything in a browser: `*.izels-pi4` (`modules/raspberry-pi/sites.nix`)

From any device on your tailnet (Fold5, Quest browser, a laptop), nothing to install:

| Address | What | Also |
|---|---|---|
| `http://izels-pi4` | start page: everything below | the plain Tailscale IP |
| `http://dashboard.izels-pi4` | the dashboard, live (the same picture as the MHS screen; portrait on tall screens) | `status.` |
| `http://desktop.izels-pi4` | the Hyprland desktop (noVNC): unlock with your password, keyboard + mouse | `vnc.` |
| `http://shell.izels-pi4` | a terminal (ttyd), logging in as on the console | `term.` |
| `http://stream.izels-pi4` | Sunshine: Moonlight pairing + settings | `sunshine.` |

- **Once, in the Tailscale admin console** (Split DNS): DNS → Nameservers → Add nameserver →
  Custom → `100.106.179.47` (`tailscale ip -4` on the Pi) → "Restrict to domain" → `izels-pi4`.
  Without it, only the start page works (`http://izels-pi4`, MagicDNS).
- **Type `http://` the first time** (`http://shell.izels-pi4`), else some browsers search for it.
- **Who can reach it:** the tailnet and the Pi's own hotspot; not the LAN (firewall). Plain HTTP
  on purpose: Tailscale encrypts every connection (WireGuard), no certificates on any device.
- **How:** `modules/tailnet-sites.nix` (any NixOS machine: `<site>.<hostname>`): Caddy routes the
  names, a dnsmasq on the Tailscale address answers `*.izels-pi4`. No access logs.
- **The browser desktop** is a second wayvnc (WebSocket, `127.0.0.1:5901`) next to the one AVNC
  uses: each only works while someone is connected. Speed: sharp for text and editors; fast
  motion is limited by the Pi 4 compressing in software (no hardware encoder; the Pi 5 has none
  either). Fastest: the same Wi-Fi or the Pi's hotspot (`sos-links`), a Chromium-based browser.
- **Phones the other way round:** `scrcpy` shows + controls a USB-connected Android phone or
  Quest in a window (`modules/android.nix`; USB debugging on, accept once on the device).
- **Tested:** `nix build .#checks.aarch64-linux.tailnet-sites` (a second VM resolves the names
  through the first) and the real host config, `.#checks.aarch64-linux.pi4-host`: both run on
  the Pi itself (KVM). Run `pi4-host` before a big `nixos-rebuild switch`.

## VITURE One XR glasses (`modules/raspberry-pi/xr-glasses.nix`, on by default)

**Wired (in the image):** the glasses are a normal 1920x1080@60 monitor (3840x1080 in their SBS/3D
mode). The Pi 4 has no USB-C video output, so use VITURE's **HDMI to USB-C Adapter Cable**:
micro-HDMI→HDMI from the Pi's HDMI0 port into the adapter, and its **USB-A plug into a Pi USB port**
(power + the USB data link for head tracking, brightness, SBS). Generic HDMI→USB-C adapters give
video only. Hyprland uses whatever output is connected at its preferred mode; no config needed.
Through a **DisplayLink adapter** too (its HDMI out → the same VITURE adapter, the adapter's
USB-A into the Pi): plug-and-play either way. `sos-display-watch` (started with the session)
sees the glasses arrive, gives them 1920x1080 at their best refresh (up to 120 Hz), puts them
right of other screens and shows a notification (SUPER+G for head tracking).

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

**3D (OpenXR) with Monado — our VITURE driver** (`pkgs/monado-viture`, `pkgs/sos-rust`):
upstream Monado has no VITURE driver (it has XREAL Air, which Matthew Croughan used with Stardust
XR), so this repo adds one: a Rust core (`viture-core`: VITURE SDK, OpenXR axes, recentering,
prediction, display geometry) behind a 169-line C device in Monado. Tested without glasses:
`nix build .#checks.x86_64-linux.monado-viture -L` boots a VM where a virtual USB device with a
VITURE One's ids appears, and Monado picks the VITURE builder (head = "VITURE One", 2 views,
3D side-by-side on open, back to 2D on close). Not yet run with the real glasses. Use it on the laptop (x86_64 package:
`.#monado-viture`; stop `xr-driver` first, both want the glasses' USB):
`systemctl --user stop xr-driver; monado-service` then any OpenXR app (Stardust XR, xrgears).
On the Pi it runs too (`xr-stardust` starts it, below), slowly: the laptop (or the Quest 3) is
the place for long 3D sessions.

**XR desktops on the Pi** (both need the glasses' video, i.e. the cable above):

| | Breezy Desktop (in GNOME) | Stardust XR (from Hyprland) |
|---|---|---|
| What | your GNOME desktop + extra virtual screens, fixed in space as you turn your head | a 3D space: 2D apps as panels you place around you, plus 3D apps |
| Start | boot menu → GNOME (or `pi4-boot gnome`), then the "Breezy Desktop" app | `xr-stardust` (glasses: OpenXR via Monado + our VITURE driver), `xr-stardust --flat` (a window) |
| Without the glasses | nothing (it draws into the glasses only) | the window: the mouse is the 3D pointer |
| Keys | Ctrl+Super+\ effect on/off, Ctrl+Super+Space recenter, Ctrl+Super+Return distance | Shift+Right-click+mouse look, +W/A/S/D/Q/E move, Right-click drag; the "manifold" window types into the panel you look at |
| Cost on the Pi | light (one shader in GNOME's compositor) | heavy: two eyes at 3840x1080, expect a low frame rate |
| Made of | GNOME Shell extension (JS) + XRLinuxDriver; prebuilt (`pkgs/breezy-desktop.nix`) | Rust (server, flatland, launcher), from nixpkgs (`modules/raspberry-pi/stardust.nix`) |
| License | free 2 months; then virtual screens need a Productivity license ($10/yr or $25 once, Ko-fi; refreshed online now and then) | free (GPL/MIT) |

Breezy is the comfortable, light one; Stardust is the open, programmable one (the long-term
target), at home on the laptop or the Quest 3's GPU. Breezy's installer is not used: Nix installs
the same release files read-only and nothing is sent (upstream's script posts an install event).

## Development setups: boot the Pi, connect from anything (cable-free)

Nothing to set up on the Pi. Status: ✅ verified (VM test or on the real Pi), ⏳ needs your
hardware to confirm.

**What the Pi does at boot** (default image):
1. Logs `izelnakri` in on tty1 and starts Hyprland **locked** (hyprlock): the HDMI screen
   shows a password field, like a login prompt (`sos.desktop.alwaysOn`). This lock screen *is*
   the login screen: same password (PAM), on every screen incl. DisplayLink, and Bluetooth
   keyboards work on it. Shortcuts are written on it: SUPER+Enter or Ctrl+Alt+T = terminal.
   Boot messages show on HDMI only: a DisplayLink screen is driven by a program
   (DisplayLinkManager), so it lights up with the graphical session, not before. No monitor
   after ~15 s? A virtual 1920x1080 screen for remote viewers, dropped as soon as a real one
   (HDMI or DisplayLink) connects. If Hyprland exits
   (crash, SUPER+M), tty1 logs out and the next session comes up locked again; it never leaves a
   logged-in console behind (Ctrl+C on tty1 logs out too).
2. Shares that desktop over VNC on 127.0.0.1:5900 (only reachable through SSH).
3. Is visible over Bluetooth as **izels-pi4** (phones pair with SUPER+Y on the Pi; without a code for 2 minutes after `bt-visible`) and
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
  `izels-pi4` (Tailscale, the hotspot, Bluetooth) or `izels-pi4.local` (same Wi-Fi),
  user `izelnakri`, password (or key).
- Connect → the lock screen → type your password → the desktop. Touch = mouse; the keyboard
  button = keyboard; your Bluetooth keyboard works too (pair it with the phone/Quest).
- Over Bluetooth only (no Wi-Fi anywhere): pair with izels-pi4 (SUPER+Y, or within 2 minutes of
  `bt-visible`), turn on "Internet access" for it, then use `izels-pi4` as SSH host. Bluetooth carries
  ~1–2 Mbit/s: fine for terminals/editors in VNC, slow for big redraws. ⏳

**Text-only, any network: Termux** (`pkg install mosh tmux`): `mosh izelnakri@izels-pi4`,
or `izels-pi4.local`. No network at all: "Serial Bluetooth Terminal" → izels-pi4 →
`login:` (✅ the whole Bluetooth pairing + serial login runs in `checks.x86_64-linux.bt-access`).

**Meta Quest 3:** AVNC and Termux run as side-by-side panels (several windows = several
screens); the Bluetooth keyboard pairs with the Quest. ✅ The Quest reaches the Pi's SSH over
Wi-Fi (checked via adb). The VITURE HDMI cable does **not** work with a Quest (no video input).
Real 3D (Monado/OpenXR, Matthew Croughan's Stardust XR): WiVRn from a GPU host (the repaired
Omnibook), not the Pi 4. ⏳ The WiVRn server and headset app versions must match (Quest: 26.11;
nixpkgs 26.11: 26.11, a match; unstable: 26.9).

**VITURE glasses:** from the Pi: VITURE's HDMI→USB-C cable, a 1080p screen (SUPER+G =
head-mouse). From the **Z Fold 5**: plug the glasses straight into USB-C (video out, no
adapter), Samsung **DeX** on the glasses, AVNC/Termux windows into the Pi, Bluetooth keyboard:
the most cable-free big-screen setup. ⏳

**Moonlight** (Android, on `izels-pi4-image-full` with Sunshine): the Pi's desktop as video,
touch + keyboard included; over Wi-Fi/Tailscale (Bluetooth is too slow for video). ⏳

## Phone access over Bluetooth (`modules/raspberry-pi/bt-access.nix`, on by default)

Nothing to configure on the Pi. The Pi is always visible as **izels-pi4**: pair from the phone's
Bluetooth settings, any time. The Pi shows **"Pair <phone>? <code>"** (MHS screen banner +
desktop notification, 25 s) with the code your phone shows: if they match, click the notification or press **SUPER+Y**
(works on the lock screen) or run `bt-accept` from any session (SSH/Tailscale from another
device too). Nobody nearby can pair without that, also right after boot. For **2 minutes after
`bt-visible`** (run by a logged-in user: over the hotspot, Tailscale, a screen) it pairs without
asking, for a first phone or keyboard. Unknown Bluetooth keyboards auto-pair only in those 2 minutes (a stranger's keyboard can't
type into the Pi later); listed ones (`sos.bluetooth.autoPair`) any time. Then, any time:

- **Console, no network needed:** Android app "Serial Bluetooth Terminal" → Devices → izels-pi4 →
  connect → `login:` izelnakri / testing. It's a text console (the Pi announces `TERM=dumb`, so
  output is plain text): commands and their output, no full-screen programs (vim, htop: use SSH).
  - **Ctrl+C** (and other control keys): the app's macro buttons above the keyboard. Long-press
    **M1** → Name `^C`, Value `03`, Edit mode **HEX** → save; tapping M1 now interrupts. Same way:
    `04` = Ctrl+D (log out), `1A` = Ctrl+Z, `09` = Tab (completion).
  - Settings → Send → Newline: **CR** (or CR+LF); Settings → Terminal → Local echo **off** (the
    Pi echoes what you type), Receive newline: **CR+LF**.
  - Settings in short: Send newline **CR**, Local echo **off**, Receive newline **CR+LF**,
    macros M1 = `03` (Ctrl+C, HEX).
  - Full-screen programs (htop, vim, less) can't draw in it: it shows lines of text, it isn't
    a terminal emulator. Use SSH for those (Termux; over Bluetooth: `mosh izelnakri@izels-pi4`).
  - Which app over which link: desktop = **AVNC** over **Wi-Fi** (Bluetooth PAN only without
    Wi-Fi: ~1-2 Mbit/s, set AVNC's quality low + 16-bit colour); terminal = Termux/SSH (fine over
    either); no network at all = this serial console.
  - The desktop doesn't fit through a serial line (text only). For the desktop over Bluetooth,
    use the Bluetooth network below + **AVNC** (the whole Hyprland desktop, with a full terminal
    in it: the closest to one app for everything); for a proper terminal, Termux/ConnectBot.
- **SSH over Bluetooth:** phone's Bluetooth settings → izels-pi4 → enable "Internet access", then
  `mosh izelnakri@izels-pi4` (Termux). The phone gets 10.44.0.x; if the Pi is online it shares it.
- **Phone as keyboard/mouse:** any Bluetooth HID keyboard app (the Pi accepts HID input devices;
  BlueZ `uhid` is loaded). ⏳ Simpler: AVNC's keyboard + touchpad already do this inside the session.

Nothing pairs without a code after boot; during a `bt-visible` window anyone nearby could pair
(they'd still face the password): change `sos.password` (passwords.nix).
`bluetoothctl remove <MAC>` revokes a device. Logs: `journalctl -u bt-access -f`.

## A phone on a plain USB cable: SSH with no network (adb)

`modules/raspberry-pi/phone-ssh.nix` (`sos.usb.phoneSsh`, on on the Pi). An Android phone,
with **USB debugging** on, goes into one of the Pi's **USB-A** ports with a USB-C-to-A cable
(the Pi's USB-C port is its power input). The phone asks **"Allow USB debugging?"**: tap Allow
(and "Always allow from this computer"). Then in Termux:

    ssh -p 2222 izelnakri@localhost     # the main system
    ssh -p 2222 unlock@localhost        # while it waits for the disk password

The Pi asks the phone (`adb reverse`) to pass its own `localhost:2222` to the Pi's SSH over the
cable, so no tethering, Wi-Fi or Bluetooth is involved. adb lets the Pi drive the phone, not
the phone the Pi, and the Pi uses it for that one forward only; its adb server (localhost:5037)
answers only root and the `adbusers` group (you), no other account or service. The main system keeps its adb
key on the encrypted disk (the phone asks once); the unlock system's is in RAM, new each start
(its partition isn't encrypted), so the phone asks each time. `journalctl -u sos-phone-ssh`
says what it sees: every USB device on the Pi ("USB 1-1.3: SAMSUNG SAMSUNG_Android (04e8:6860),
USB debugging on"), then "tap Allow", "in Termux, ssh -p 2222 ...". No line for the phone, and
after a minute "no phone with USB debugging on USB yet": the Pi's USB never saw it, so its
cable or adapter carries power only. It needs one that tells the phone it's on a computer
(USB-C's CC resistor): a USB-C-to-A data cable does; a C-female-to-A-male adapter (BitBox02's,
rounds 3–5 with two phones) passed power only: both phones charged, the Pi saw nothing (the
hub port: "not attached").

**Internet both ways on the same cable.** The phone online through the Pi: once its USB
debugging is allowed, the Pi installs gnirehtet's app on it and starts it (`sos.usb.phoneSsh.internet`,
on); the phone asks once to allow its VPN, then its traffic goes through the Pi's connection
(a relay on the Pi, `sos-phone-internet`). The Pi online through the phone: turn on **USB
tethering** on the phone; NetworkManager takes that network by itself.
**The cable:** a one-piece USB-A-to-USB-C cable. An adapter with a USB-C *socket* on a USB-A plug
(any C-to-C cable through it) can't tell the phone it's on a computer (no USB-C pull-up
resistor): the phone charges, the Pi sees no device at all.

**By name on any link** (`hosts/izels-pi4/termux-ssh-config`, once in Termux):

    mkdir -p ~/.ssh && curl -fsSL https://raw.githubusercontent.com/izelnakri/home-manager/pi4-reliable-boot/hosts/izels-pi4/termux-ssh-config >> ~/.ssh/config

Then `ssh izels-pi4` and `ssh -p 2222 unlock@izels-pi4` try the Pi's own links first (the
cable's localhost, Bluetooth 10.44.0.1, hotspot 10.42.4.1, USB-C 10.45.0.1; 1 s each), else
the name as the phone resolves it. Needed because the phone asks its main network (or
Tailscale, which knows only the main system) for names, never the Pi's Bluetooth network.

## Tethering: internet between the Pi and a phone, either way

- **The phone on the Pi's internet:** the phone's Bluetooth settings → izels-pi4 → ⚙ → turn on
  **"Internet access"** (Samsung; "Internet connection sharing" elsewhere). It gets 10.44.0.x and
  the Pi's Wi-Fi/Ethernet through NAT (`tests/pi4-host.nix` checks that path end to end). Android
  uses it only while it has nothing better: turn the phone's Wi-Fi off, and mobile data too if
  it should save data. Or simply join the Pi's hotspot (`sos-hotspot qr`): much faster.
- **The Pi on the phone's internet:** on the phone, Settings → Connections → Mobile Hotspot and
  Tethering → **Bluetooth tethering** on (or **USB tethering**, with the cable). Bluetooth:
  `sos-tether`, or wait: without Wi-Fi/Ethernet, `sos-netd` connects it within 10 s by itself
  and leaves it when known Wi-Fi is back (the phone's data and battery). USB: nothing to do,
  the phone is an Ethernet adapter to the Pi. `sos-tether status|off`. Bluetooth is slow
  (~1–2 Mbit/s): fine for SSH, git, chat; use USB or the phone's Wi-Fi hotspot (`sos-wifi`) for
  updates and streaming.
- **Fairphone 6 (or any phone) on 4G/5G:** the same three ways; the phone shares whatever it's
  on, Wi-Fi or mobile data, so nothing changes on the Pi. Worth knowing: mobile networks put
  phones behind carrier NAT (the Pi is reachable through Tailscale only, which it already
  does), some contracts limit tethering, and Android marks a tethered Pi as metered.

## BitBox02 bridge

`services.bitbox-bridge` (nixpkgs): starts when a BitBox02 is plugged in, web wallets talk to it
on `localhost:8178`.

## Storage

Two partitions: FIRMWARE (512 MB FAT, `/boot`: the Pi firmware can only read FAT) and
NIXOS_SD (btrfs, everything else). The image's btrfs is exactly as big as its contents; at
first boot it grows to the whole card (57 GB card: ~50 GB free).

- **Compressed:** zstd, already when the image is built (about half the size to flash and on
  the card), and for everything written later (`compress=zstd`).
- **Subvolumes:** `/home`, `/nix` and `/.snapshots` are their own subvolumes inside the root
  one. They look like normal directories; the point is that `/home` can be snapshotted and
  backed up on its own.
- **Snapshots:** a read-only snapshot of `/home` daily (`/.snapshots/home-<date>`, the last 7
  kept; they only cost what changed since). Take one now, e.g. before something risky:
  `sudo sos-snapshot`. Restore a file: `cp /.snapshots/home-<date>/izelnakri/<file> ~/`.
- **Backups:** send a snapshot to another btrfs disk or machine (incremental with `-p`):
  `sudo btrfs send /.snapshots/home-<date> | ssh <host> sudo btrfs receive /backups`
- System: ~5.4 GiB uncompressed. `/boot` holds every generation's kernel/initrd (generations
  sharing a kernel share the files): after many kernel changes, `sudo nix-collect-garbage -d`.
- A card flashed from an image before this layout (2026-11-29 morning) keeps a plain `/home`:
  `sos-snapshot` says so and does nothing; reflash to get it.
- **The USB copy (a second, bootable Pi):** `make pi4-image-usb && sudo make pi4-usb-backup DEV=/dev/sda`
  on the Pi writes the same system to a USB drive with its own labels (NIXOS_USB, FIRMWAREUSB:
  with both plugged in, neither mounts the other's partitions), then the Pi's identity (Bluetooth
  bonds, Tailscale node, SSH host key, Wi-Fi networks) and a snapshot of `/home`. It boots when
  the SD card is out: power off, card out, power on (the Pi's firmware tries USB when there's no
  card). Rebuilding it from itself: `sudo nixos-rebuild switch --flake .#izels-pi4-usb`. Run the
  backup again to refresh it (it rewrites the drive).

## The whole disk encrypted (`pi4.encryption`, `modules/raspberry-pi/encryption.nix`)

A lost or stolen card (or USB drive) gives nothing away: everything is in LUKS2 (argon2id),
`/home`, `/nix/store`, Wi-Fi passwords, the Tailscale node key, SSH keys. Only firmware and
kernels stay readable (none of them secret).

```
GPT (+ a hybrid MBR entry for the firmware partition: the Pi firmware reads MBR)
  FIRMWARE*  FAT 1 GiB  firmware, U-Boot; the unlock system's kernels; the main system's under /main
  UNLOCK_*   ext4 4 GiB the unlock system: the same configuration without desktop or Tailscale
  CRYPT_*    LUKS2      the main system (btrfs, as before: /home, /nix, /.snapshots subvolumes)
```

Declared once in `sos.disk` (`modules/disk.nix`, [disko](https://github.com/nix-community/disko)):
the same declaration partitions + formats the disk and gives NixOS its mounts; it's device-
agnostic (a phone: `table = false`, one existing partition such as `userdata` becomes LUKS2 → btrfs).

- **Online before unlocking:** your saved Wi-Fi networks are copied to the unlock system at
  every boot of the main system and whenever you add or forget one (`sos-unlock-wifi`), so it
  joins them and shares that internet on the hotspot, Bluetooth and USB-C. Their passwords are
  on its unencrypted partition (your choice, round 7); nothing else is.
- **Booting:** the unlock system comes up in seconds and asks for the disk password (your one
  password, `sos.password`) everywhere at once: full-screen on the screen in use (DisplayLink,
  else HDMI; Bluetooth keyboards work, their bonds are copied), the serial consoles (USB-C
  cable: `screen /dev/ttyACM0`), and over SSH from any network it's on (hotspot, Wi-Fi, USB-C,
  Bluetooth): `ssh -p 2222 unlock@izels-pi4`, Enter at the login prompt (no login password; the
  disk password is the check, its host key is its own). **From a phone on a plain USB cable**
  (USB-C-to-A, into a Pi USB-A port; USB debugging on): tap Allow on "Allow USB debugging?", then
  in Termux `ssh -p 2222 unlock@localhost` (`modules/raspberry-pi/phone-ssh.nix`, below). The
  first right password opens the disk and hands over with systemd's **soft-reboot**: the main
  system's activation runs in its root, then systemd stops the unlock system and starts the
  main one on the same running kernel. No firmware, kernel or initrd start again (screens, USB
  and Bluetooth carry on), and the disk stays open in the kernel: the key goes nowhere. Both
  systems need the same kernel, so both update paths install them together. A generation built
  for another kernel never starts (its modules, the firewall's among them, wouldn't load): the
  prompt takes the newest one that matches, or starts none and says how to update (the prompt
  says which). What the unlock system's accounts could leave in RAM (`/dev/shm`, their files in
  `/run`) is removed before anything of the main system starts (`sos-unlock-leftovers`). The
  devices stay plugged in through the hand-over, so udev doesn't add them again, and the services
  their arrival starts (DisplayLink's manager, the MHS dashboard, printers) are started by
  `sos-unlock-devices` instead, before the boot menu (round 5: no external screen without it).
  **Bluetooth at the prompt:** nobody can accept a pairing on a locked Pi, so there any phone
  pairs (one tap on the phone) and any keyboard or mouse in pairing mode is paired and
  connected by itself (`sos.bluetooth.access.openPairing`, on by default in any unlock system; with no `autoPair` list too). Keys
  go both ways: rebuilding copies the main system's bonds to the unlock system (your keyboards
  connect at the prompt), and a device paired at the prompt is handed to the main system with
  the disk (a keyboard keeps only its newest key). (Was: kexec into the main system's kernel. On the Pi that kernel
  died every time before logging anything, also on one CPU: rounds 1-3. soft-reboot is plain
  systemd, the same on ARM and x86: no firmware, CPU-start or kexec quirks involved.)
- **Generations, boot menu:** the menu is the prompt's, right after the password, wherever it was
  typed (the screen, an SSH session): every generation in `/boot/main` (Hyprland and GNOME
  each), newest first, the one that would start marked, then the other disks; 40 s
  (`pi4.encryption.menuTimeout`), any key waits; Up/Down or j/k + Enter, its number, or a
  tap/click on it (foot on the screen and Termux send taps as mouse reports). A pick is for this
  start only (the default and the rollback count stay as they are). `pi4-boot` (list, pick the
  next start) works as before; the on-screen menu after the hand-over is off here (a pick there
  would need the password again). (Was: that menu, round 6: it waited 2 minutes for a screen
  and held the desktop back.)
  - **One menu, everywhere** (`modules/raspberry-pi/sos-menu.bash`: this one and `pi4-boot`'s, on
    the screen and over SSH): Up/Down or j/k, PgUp/PgDn, Home/End, Enter or Space, its number
    (two digits typed together); a tap or click picks, the wheel moves (foot turns taps into
    clicks, Termux sends them). Sized to the terminal, again when it changes (a phone turned):
    lines cut to the width, never wrapped (a tap lands on what it shows), a spare line between
    items when they fit (a bigger target for a finger), else a window that follows the
    selection with where it is (3/19). One look: a bold cyan title over a dim rule, the selection black on cyan,
    the marked one's star green, what can't be picked dim, notes yellow. (Was: two menus, keys
    only in `pi4-boot`'s.)
  - **A generation built for another kernel** (the hand-over keeps the running kernel; kexec
    died on the Pi 4, rounds 1-3): asked how. *Now, on this kernel*: this kernel's drivers are
    mounted where its own would be (from the disk's store, where the newest generation keeps
    them; nothing on the disk changes), the password once. *Restart with its own kernel*: this
    unlock system's entry with that kernel (it keeps its last 3) and that generation become the
    defaults, a restart, the password again: a kernel rollback (back: the same way, or the next
    `nixos-rebuild`). (Was: shown, not picked.)
  - **Another disk** (`sos-boot-disk`): which disk starts is the Pi firmware's choice (the SD
    card when one is in), so the menu restarts into the other one, once: the SD card, a plain
    restart; the USB drive while the SD card is in, a request (`sos-next.txt` on the SD card)
    that the SD card's U-Boot reads before booting and empties right away, so the start after
    is the SD card again, also if that one fails (`modules/raspberry-pi/uboot-once.nix`;
    checks.sos-uboot-once runs it in QEMU). Needs the SD card's system from this branch (its
    U-Boot); an older one is said, with "power off, SD card out" instead. `pi4-boot` on the SD
    card's system restarts into the USB drive the same way. (Was: "power off, SD card out,
    power on", only shown.)
- **Devices after the hand-over:** added again (udev's coldplug, `sos-unlock-devices`): owners
  and groups by this system's numbers (each system numbers its own groups: round 6's dock kept
  the unlock system's, DisplayLink couldn't open it), and the services devices start.
  `journalctl -u dlm-check`: DisplayLink's screen and when, or why none (it fixes a dock its
  group can't open, then restarts the manager once).
- **Automatic rollback:** a new generation marks itself good after 2 minutes up. One that
  didn't make it twice (a hang ends in the hardware watchdog, a kernel panic reboots after 10 s,
  an activation that didn't get far restarts) is replaced by the last good one, which becomes
  the default again; a notification says so. (Was also: safe mode, one CPU after a failed
  start, and the watchdog kept running through the kexec; neither is needed without kexec.)
- **Crash log** (`modules/raspberry-pi/crash-log.nix`, every Pi system): the kernel's messages
  are kept in 2 MiB of reserved RAM (pstore/ramoops), which survives a reset but not a power
  cut. After a panic or a watchdog reset the next boot saves them in
  `/var/lib/systemd/pstore`; `sudo sos-crash-log` prints the newest. (Added for the USB drive's
  first hand-over, which died on the Pi before writing anything.)
- **Who logs in to the unlock system:** `unlock`, whose shell is the prompt, with no password
  (the disk password is the check). Anyone else needs an SSH key: the login password may be
  public, and this is where the disk password is typed.
- **Setting it up:** from the running Pi, `sudo make pi4-encrypt DEV=/dev/sda` (the USB drive) or
  `sudo make pi4-encrypt DEV=/dev/mmcblk0 DISK=sd` (the card, with the Pi booted off the USB
  drive). It erases the disk (asks first), asks for the password twice, builds both systems
  for that disk, copies the identity and `/home`, and prints a **recovery key**: a second way
  in if the password is lost. Write it down, keep it apart from the Pi.
- **Rebuilding:** booted from it, `sudo nixos-rebuild boot --flake .#izels-pi4-usb-encrypted`
  (`-sd-encrypted` on the card) installs the main system **and the unlock system built with it**
  (`sos-unlock-install`, run where the boot entries are written: the main system runs on the
  unlock system's kernel, so the two never drift apart; its older generations but two are
  removed first, the partition is small). From the other disk, `sudo make
  pi4-encrypt-update DEV=/dev/sda` (`DEV=/dev/mmcblk0 DISK=sd` for the card) installs both
  systems as new generations, keeping everything on the disk (the password once,
  `scripts/pi4-encrypt-update.sh`).
- **Changing the password:** `sudo cryptsetup luksChangeKey /dev/disk/by-label/CRYPT_SD` (or
  `CRYPT_USB`); keep it the same as `sos.password`.

## One name, the fastest route (`sos-route`, `modules/sos-route.nix`)

`mosh izels-pi4` (and `ssh`, http://izels-pi4:5173, Moonlight, lan-mouse) always takes the
fastest working link, nothing to look up:

| Order | Link | Pi's address |
|---|---|---|
| 1 | USB-C cable (`sos.usb.access`) | 10.45.0.1 |
| 2 | the fastest of: Pi's hotspot, Bluetooth network, shared Wi-Fi (`izels-pi4.local`) | 10.42.4.1, 10.44.0.1, its LAN address |
| 3 | Tailscale (any network) | MagicDNS |

- **How:** on the laptop (the Omnibook: `sos.route.peers.izels-pi4`) a service pings each
  candidate every 3 s and writes the winner into `/etc/hosts`, which every program reads before
  DNS. A route is only kept for a clearly faster one (30% and 1 ms: no flapping). No direct link:
  no entry, the name goes to Tailscale. The Pi does the same for `omnibook` (found by its DHCP
  lease on the cable / hotspot / Bluetooth, by mDNS on a shared Wi-Fi).
- **See it:** `sos-route` (the chosen route, every candidate's round trip); changes in
  `journalctl -u sos-route`. `sos-access` on the Pi still lists every address.
- **Phones** (no sos-route): on the hotspot or Bluetooth the Pi's own DNS answers `izels-pi4`
  with its local address; elsewhere Tailscale.
- **Limit:** a running mosh session keeps the address it started on: unplug the cable and it
  waits; `Ctrl+^ .` then `mosh izels-pi4` takes the next route.
- **Customize:** candidates per peer in `sos.route.peers.<name>` (`address`, `mdns` or `lease`,
  and a `tier`).

Passwords are accepted on all of these except a shared Wi-Fi, so a device without your SSH key
gets in too (`izelnakri@izels-pi4` from a device whose user has another name, e.g. Termux).

## Keyboard, mouse and audio across machines (`sos-share`, `modules/sos-share.nix`)

The Omnibook's keyboard + mouse drive the Pi's screen, and the Pi's drive the Omnibook's, by
moving the pointer past the screen edge; either machine's sound can play on the other's
speakers. Over the fastest link (above), following it when it changes.

| Do | Command |
|---|---|
| Once per pair of machines (over SSH: each trusts the other's key) | `sos-share pair omnibook` (on the Pi) |
| Status + numbered menu | `sos-share` |
| Keyboard + mouse to the other machine on/off (remembered across reboots) | `sos-share input on omnibook` / `off` |
| Back to your own screen | move the pointer back, or Ctrl+Shift+Super+Alt |
| Sound on the other machine / back here | `sos-share audio to omnibook` / `sos-share audio off` |

- **Where the screens are:** `sos.share.peers` (Pi: `omnibook = "left"`; Omnibook:
  `izels-pi4 = "right"`): change it to your desk.
- **Keyboard + mouse:** lan-mouse 0.11 (UDP 4242): encrypted (DTLS), and only paired keys are
  accepted, so any link is fine. Latency: the link's round trip (~1 ms on the cable).
- **Audio:** ROC over PipeWire (UDP 10001-10003, ~80 ms, repairs lost packets). Not encrypted,
  so it only goes over the cable or Tailscale, and only those can reach the receiver. Not over
  Bluetooth networking (too slow): pair Bluetooth headphones directly.
- **Screen:** Moonlight or VNC (above), over the same fastest route.
- **If not:** `systemctl --user status lan-mouse` (it waits for the desktop), `sos-share pair`
  again after reinstalling a machine (new key), `pactl list short modules | grep roc`.

## Stable SSH address (Tailscale), joining by itself

`mosh izelnakri@izels-pi4` from any tailnet device, any network. The Pi joins your tailnet on
its own on first boot, if the card got a key at flash time; it stays joined across reboots
(`/var/lib/tailscale`), and deletes the key once joined.

One-time setup (then every `make pi4-flash` does it). Images build the same with or without
a key, forever: the key only matters when a freshly flashed card joins.
1. Tailscale admin console:
   - **Access controls**: add `"tagOwners": { "tag:izels-pi4": ["autogroup:admin"] }` (who may use the tag).
   - **Settings → OAuth clients → Generate**: scope **Auth Keys (write)**, tag **tag:izels-pi4** →
     copy the secret (`tskey-client-...`). It **never expires**; the Pi joins tagged `tag:izels-pi4`,
     pre-approved, and tagged devices have no key expiry, so it stays joined.
   - (Or Keys → Generate auth key, Reusable + Pre-approved: `tskey-auth-...`, works the same
     but expires after at most 90 days, i.e. reflashed cards can't join with it after that.)
2. Encrypt it into the repo (only ciphertext is committed):
   `ragenix -e secrets/tailscale-authkey.age` → paste the secret → save → commit.
3. Flash as usual: `make pi4-flash` decrypts it with your age identity straight onto the card's
   FIRMWARE partition (root-only on the Pi). Not in the image, the Nix store, or git.

Without a key: on the Pi, `sudo tailscale up --hostname=izels-pi4` once and open the URL.
The key is readable on the card between flashing and the first boot (minutes); keep the card
with you until then. On the LAN without Tailscale: `mosh izelnakri@izels-pi4.local`.
FOSS control server later: Headscale (same client, `--login-server`).

## Router

What the Pi does that a travel router (OpenWRT, GL.iNet) does: shares whichever internet it has
(Wi-Fi, Ethernet, a phone over USB or Bluetooth) on its own hotspot, USB-C and Bluetooth, with
NAT, DHCP and DNS; fails over between uplinks (`sos-uplink`, `sos-netd`); runs its hotspot
alongside 5 GHz Wi-Fi at 80 MHz; Tailscale for getting in from anywhere.

`modules/raspberry-pi/router.nix` adds OpenWRT's defaults: MSS clamping (big downloads through a
phone's tethering no longer stall), BBR for the Pi's own uploads, packet work spread over all 4
cores (RPS), a 10,000-name DNS cache, traffic history (`vnstat -d`, `-m`, `-h`), and
`sos.router.blockAds` (off): StevenBlack's ad/tracker list for the devices on its networks.
`tests/sos-hotspot.nix` checks them.

Not done yet, roughly in order of value:
- **Guest isolation.** The hotspot's password is public, and devices on it reach the network the Pi
  is on (your home LAN, its router's admin page). Block forwarding to private addresses from the
  hotspot (Tailscale still works), and optionally devices on it from each other (`ap_isolate`).
- **Captive portals.** On hotel or train Wi-Fi the Pi can't log in by itself and its devices see
  nothing. `sos-uplink` could tell a portal from no internet and open its page on a screen.
- **IPv6 for its devices.** They only get IPv4 today (NAT66 or prefix delegation).
- **Smart queueing (CAKE).** Low latency under load, but it needs the uplink's speed, which changes
  with the network (cake-autorate measures it).
- **Encrypted DNS upstream** (DoT/DoH), and the uplink's own DNS where outside DNS is blocked.
- **Tailscale exit node and subnet router.** Your phone browses through the Pi; tailnet devices
  reach the hotspot's devices.
- **Hardware watchdog.** A hung Pi restarts by itself; with the encrypted disk it then waits at
  the unlock prompt (over SSH too).
- **Smaller ones:** per-device traffic (nlbwmon-like), static DHCP leases, WPA3 on the hotspot (if
  the chip's firmware supports it as an access point), a MAC per network for the uplink, UPnP
  (off on OpenWRT too: a security trade-off), nftables flow offloading (less CPU per packet).

## Testing: fastest first

| Tier | Command | Time | Catches |
|---|---|---|---|
| 0. quick | `make pi4-test-quick` | ~1 min, no VM | The boot menu alone in a terminal (`tests/sos-menu.nix`: every key incl. vim's, search, taps and the page buttons, the wheel, Ctrl+C, keys typed before it's up, the count's real length), the Fairphone's boot image and flash guard (`tests/fp6-boot.nix`), the Bluetooth and headset scripts. Run it first while changing any of those. |
| 1. fast | `make pi4-test-fast` | ~2 min cold, seconds cached | Rust unit tests; native KVM NixOS VMs: **the real host config** (`tests/pi4-host.nix`: `hosts/izels-pi4` + Home Manager + the full image's options, only the Pi platform swapped for x86: boots with no failed unit, autologin, Bluetooth with the host's device list, host commands run), the services in isolation (`tests/pi4-services.nix`), the hotspot + remote-links indicator (`tests/sos-hotspot.nix`), the dashboard (OCR), Bluetooth pairing + serial login. |
| 2. image | `make pi4-verify` | tier 1 + image build + seconds, or + ~15 min | Builds the image you flash, runs its static checks (partitions, firmware, U-Boot, DTB overlays, the bt-autopair logic against a fake `bluetoothctl`: seconds), then boots it in emulated aarch64 QEMU **only if its boot chain changed** since the last emulated boot that passed (`.pi4-verified-boot`). `make pi4-verify FULL=1` always boots. |
| 3. real Pi | `make pi4-deploy` then `make run-pi4 ARGS="--ssh izels-pi4"` | minutes + seconds | Real hardware: HDMI, Wi-Fi, 8 GB, peripherals. Needs Tailscale (or `--ssh izels-pi4.local`). |

While working on one thing: `make pi4-test T="sos-netd sos-hotspot"` runs only those (passing tests
are cached by Nix, so unchanged ones never rerun), and `make pi4-test-vm T=sos-netd` keeps the test's
VM up for poking at it interactively. `make pi4-test-fast` before a switch. On the Pi the VMs run one
at a time (`--max-jobs 1`: they take 1-4 GB each). A second `make pi4-test*` waits for the first (a lock:
two at once loaded the Pi so a VM couldn't boot in time).

**Limits** (`tests/lib/limits.py`, in every VM test): 8 min for a unit, 5 for any other wait, 10 for one
command, and a whole-test limit of about twice a passing run (`globalTimeout` in each test). A stuck
step fails in minutes, with what it saw (a boot-menu hang once ran 75 min). Per call: `timeout=`;
for the rest of a test: `sos_limits(timeout=60)`, `sos_limits(laptop, timeout=60)` or
`sos_limits(wait_for_unit=900)`.

**TODO (later): CI + a binary cache, so the Pi downloads instead of compiling.** Today everything
that isn't on cache.nixos.org (the kernel, the Rust tools, patched packages, test VMs) compiles on
the Pi: the first `nixos-rebuild switch` after a change can take an hour. Plan:
- `.github/workflows/pi4.yml`, on every push (free for a public repo): an ARM runner
  (`ubuntu-24.04-arm`) builds `nixosConfigurations.izels-pi4...toplevel` natively; an x86 runner
  (has KVM: enable `/dev/kvm` with a udev rule) runs `checks.x86_64-linux` (all but `pi4-host`,
  which needs aarch64 KVM: keep running it on the Pi). Both push what they build to the cache.
- The cache: Cachix (free for public caches): create a cache (e.g. `izels-pi4`) at cachix.org, add
  its auth token as the GitHub secret `CACHIX_AUTH_TOKEN`, and on the Pi add it to
  `nix.settings.substituters` + `trusted-public-keys` (`hosts/izels-pi4/configuration.nix`).
  Self-hosted alternative later: attic or `nix-serve` on an always-on machine over Tailscale.
- Needs once: `gh auth refresh -s workflow` (the current token can't push workflow files).
- Then: the PR shows whether a commit passes before you switch, and a switch on the Pi is a
  download of minutes. Ask Claude: "do the CI + binary cache TODO in the izels-pi4 README".

**The boot chain** (what the fingerprint hashes, `bootFingerprint` in `scripts/run-pi4.ts`):
- every file on the FAT partition: Pi firmware, `config.txt`, U-Boot, kernel, initrd, DTBs + overlays;
- `extlinux.conf`, so kernel parameters count; only the system path is masked;
- the partition layout, `/etc/fstab`, and the kernel modules + firmware trees;
- the image builder and first-boot code (`rootfs.nix`, `make-btrfs-fs.nix`, `firmware.nix`, `build-raspberry-pi-image.nix`), `flake.lock` (any input bump), and the harness itself.

What that means in practice:
- **A change to services, scripts, packages or Home Manager** (a Bluetooth address, a new command): verified by tier 1, which boots the real host config natively, plus the image's static checks. That's minutes in total.
- **A change to the kernel, U-Boot, firmware, DTB, partitions or first boot, or a nixpkgs bump:** gets the full emulated boot automatically.

Tier 2 is slow because every instruction is emulated (no KVM for aarch64 on this x86 laptop): the
boot itself takes most of it. `make pi4-check` = static image checks only (seconds);
`make pi4-vm` = interactive serial console of the image. The harness (`scripts/run-pi4.ts`,
Deno) runs its check groups concurrently and fails fast unless `--keep-going`.

## Meta Quest 3 (Limbo, emulated)

The same system, emulated in **Limbo** (ARM64 QEMU for Android; no KVM on the Quest, so it's
slow: first boot ~30+ min, then minutes). Bundle on the laptop: `~/izels-pi4-limbo/`; copy it to
the headset (`adb push ~/izels-pi4-limbo /sdcard/Download/`, check with `SHA256SUMS`).

Limbo → new machine: Architecture **ARM64** (aarch64), Machine **virt**, CPU **cortex-a72**,
CPU cores **4**, RAM **3072 MB**; Kernel = `Image`, Initrd = `initrd`, Kernel params = the
line in `cmdline.txt`; Hard disk A = `izels-pi4.qcow2` (interface **virtio**);
Network **User** (NAT); Display **VNC** or SDL. Boot, wait (the device timeout is 30 min).
What to check there: log in on the console as izelnakri / testing, then
`sd diag all --save` (a report of what the emulated machine can do: CPU, memory, devices,
access; the file lands in `~`). No GPU or Bluetooth inside Limbo: the desktop and pairing
are for the real Pi.


## Root causes fixed (see git log for details)

- U-Boot: bootable flag on the btrfs partition; `bootcmd` only listed bootflows.
- nixpkgs `make-btrfs-fs.nix`: image files owned by the build user → systemd tmpfiles and
  NetworkManager's Wi-Fi plugin refused them. Fixed builder runs mkfs under `unshare -r`.
- NetworkManager needs `networking.wireless` in D-Bus mode (don't force it off).
- `console=ttyAMA0` occupied the Bluetooth UART. Hyprland 0.57 parses configs as Lua.
- Pi 4 has two DRM cards (v3d render-only, vc4 HDMI): the launcher picks the one with connectors.
