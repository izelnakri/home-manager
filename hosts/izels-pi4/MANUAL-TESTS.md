# izels-pi4: what to know, and what to check by hand (PR #3)

Everything a machine can check is checked by `make pi4-test-fast` (on the Pi: unit tests + NixOS
VMs of each service, the hotspot policy and the real host config; see README "Testing"). This
list is the rest: real radios, real screens, real fingers. Each step says what to expect; if it
isn't that, the "if not" column of README "Peripheral checklist" has the first commands to run.

## Before you start: things to know

**Applying it**
- `sudo nixos-rebuild switch --flake ~/.config/home-manager#izels-pi4` applies everything except
  the boot chain. The natively built kernel, initrd and U-Boot start at the **next reboot** (step 1).
- **If a reboot doesn't come back:** the previous system is still on the card. Put it in any
  computer and, in `extlinux/extlinux.conf` on its FAT partition, set `DEFAULT` back to the
  previous entry. Or boot the old card (it needs `echo ",+," | sudo sfdisk -N2 /dev/sdX` once to
  use its full size).
- **Once, in the Tailscale admin console** (for `*.izels-pi4` names on every device): DNS →
  Nameservers → Add nameserver → Custom → `100.106.179.47` (`tailscale ip -4` on the Pi) →
  "Restrict to domain" → `izels-pi4` → Save. MagicDNS stays on.

**Names** (renamed in this PR): the machine is `izels-pi4` everywhere. `izels-pi4` builds on the
Pi, `izels-pi4-cross` is the same config cross-built on an x86_64 laptop (`make pi4-deploy`),
images are `izels-pi4-image-{ext4,btrfs,full}` (`make pi4-image*`, native or cross by itself).

**Public repo** (your decisions): the home Wi-Fi password is in plaintext in
`hosts/izels-pi4/configuration.nix`; the one password `testing` (`pi4.password`, `modules/raspberry-pi/passwords.nix`; hashed at build time, salt
`Pi4nasSaltFixed1`) is too. No SSH/GPG private keys are in git; the Tailscale key and other
secrets are only in `secrets/*.age`.

**Limits worth knowing**
- **Hotspot:** runs alongside Wi-Fi on 2.4 GHz and on **5 GHz non-DFS channels (36-48 or
  149-165)**; your router's `Moris_5GHz` is on 44 now. On a DFS channel (52-144) the chip refuses.
  Alongside 2.4 GHz, Bluetooth headphones may stutter while a device on the hotspot is busy
  (`pi4.hotspot.alongside24GHz = false` turns it off there).
- **USB Wi-Fi adapters:** plugging one in or out makes the built-in Wi-Fi reconnect once (~5 s;
  NixOS restarts wpa_supplicant, only the hotspot interface is exempt).
- **Video:** the Pi 4 has no hardware video encoder: VNC/browser desktop is sharp for text,
  Moonlight ~720p30. Smooth 1080p60 needs a sender with an encoder (an N100 mini PC).
- **Lock screen:** notifications can't show above it, so while locked the Pi draws Hyprland's own
  overlay instead (visible, not clickable): accept a pairing with **SUPER+Y** there.
- **SUPER+N** (new: hide a notification) sits next to **SUPER+M** (exit Hyprland; it restarts
  locked).
- **From the Pi:** `make pi4-verify` and `make run-pi4` need x86_64 (the QEMU runner); `gh` isn't
  on PATH, so `git push` needs the SSH key's passphrase in a terminal.

## The checks (about 60 min, in this order)

### 1. Switch, then reboot
- [ ] `sudo nixos-rebuild switch --flake ~/.config/home-manager#izels-pi4` ends without errors.
- [ ] `sudo reboot`. Within ~2 min: the lock screen on the DisplayLink screen, the dashboard on
  the MHS screen, `ssh izels-pi4` works, the JBL reconnects by itself.
- [ ] Memory safety (new): `swapon` lists `/dev/zram0` (~3.8 GB); `oomctl` lists the monitored
  slices. Running out of memory now stops the heaviest program instead of freezing the Pi.
- [ ] Time zone (new): `sudo systemctl start tzupdate`, then `date` shows your local time
  (`+03` in Turkey); the top bar's clock agrees. Abroad it changes by itself after joining
  Wi-Fi; `iw reg get` shows the matching Wi-Fi country (TR).

### 2. Notifications (new)
- [ ] Unlock, then in a terminal: `notify-send "hello" "from the Pi"`. A dark box with a green
  title, top right, gone after 6 s.
- [ ] **SUPER+N** hides it early; **SUPER+SHIFT+N** brings it back.
- [ ] `pi4-notify "from a script" "works over SSH too"` from an SSH session: same box on the screen.
- [ ] Lock (or wait for the lock), then `pi4-notify test locked`: Hyprland's overlay text shows
  on the lock screen.

### 3. Top bar (new: the omnibook's ironbar)
- [ ] After unlocking, move the mouse to the **top edge**: the bar slides down (it hides by itself,
  as on the omnibook). Left: power button, workspaces, window title. Right: disk, memory, CPU,
  volume, Wi-Fi with traffic, Bluetooth, weather, clock. Values change every few seconds. CPU shows
  the cores' clock speed (`💻 12% [0.60 GHz]` idle, up to 1.80 under load; `nix build` something to
  see it rise). If it ever adds an orange `CAPPED 1.2/1.8GHz` (too hot) or a red `LOW-V` (power
  supply), believe it.
- [ ] Clicks: window title → copied (paste it); memory/CPU → htop; volume → pw-cli; Wi-Fi →
  wifui; Bluetooth → bluetui (click again closes each); weather → wttr.in in Brave; ⏻ → wlogout
  (Esc closes it; its Hibernate/Suspend don't apply to the Pi).
- [ ] Narrow screens: `hyprctl eval 'hl.monitor({ output = "DVI-I-1", mode = "preferred",
  position = "auto", scale = 2 })'` (960 px wide; `hyprctl monitors` names your output): within
  ~3 s the `[…]` details go, the title shortens, the clock stays on screen. `scale = 1` restores.
- [ ] `systemctl --user status ironbar` is active; `systemctl --user kill -s KILL ironbar` → back in 2 s.

### 4. Bluetooth pairing (accept on the Pi)
- [ ] Phone → Bluetooth → pair **izels-pi4**. The Pi shows "Pair <phone>?" with the **same code
  as the phone**: as a notification (desktop), as a banner (MHS dashboard), as overlay text if locked.
- [ ] **Click the notification** (unlocked) → paired. Remove it on the phone, pair again, this time
  press **SUPER+Y** → paired. Once more, run `bt-accept` in a terminal → paired.
- [ ] Do nothing for 25 s → the request disappears, the phone says it failed.
- [ ] Reboot, pair a phone and don't accept on the Pi → it fails (no pairing without a code
  after boot any more). `bt-visible`, pair again → paired without a code; then the serial console
  logs you in and stays connected (the automated test can't check this order: its emulated radios
  drop the link after a refused pairing).
- [ ] `bt-pair --help` prints the usage (it used to try pairing a device called "--help").
- [ ] JBL: turn it on → connects by itself, shows in herdr's bottom bar (`BT JBL 80%`).
  `pi4-headset test` → `result: sound=y microphone=y`.

### 5. Network: the ways in
- [ ] `pi4-access`: four ways in, lowest latency first; line 1 is the hotspot state. On
  `Moris_2.4GHz` the hotspot runs alongside it too, on its channel (2.4 GHz).
- [ ] **Hotspot alongside Wi-Fi** (needs the router's 5 GHz on channel 36-48): `pi4-wifi` → join
  `Moris_5GHz`. Within ~10 s `izels-pi4` appears on the phone; `pi4-access qr` shows its QR.
  Join it with `izelnakri`: `ssh izels-pi4` works (also from a device without your key, with
  your login password) and websites load (the Pi shares its internet). `curl -m 5
  http://izels-pi4:8090` from it fails: only SSH and mosh are open on the hotspot.
- [ ] **Fallback after 30 s:** router off (or out of range) → after ~30-40 s `izels-pi4` appears;
  join, `ssh izels-pi4`. Router back on: the Pi rejoins it within ~10 min of the
  hotspot being idle (or `pi4-hotspot off` at once).
- [ ] **SSH policy:** over Tailscale, `ssh izelnakri@izels-pi4` with the password works. Over the
  LAN, `ssh izelnakri@izels-pi4.local` without a key → "Permission denied (publickey)" (expected).

- [ ] **Tethering, the Fold5 on the Pi's internet:** Fold5 → Bluetooth → izels-pi4 → ⚙ →
  "Internet access" on; Wi-Fi and mobile data off on the phone → websites load.
- [ ] **Tethering, the Pi on the Fold5's internet:** Fold5 → Mobile Hotspot and Tethering →
  Bluetooth tethering on. `pi4-tether` → "On Izel's Z Fold5's internet"; with the Pi's Wi-Fi off
  (`nmcli radio wifi off`), `curl -sI https://nixos.org | head -1` answers; `nmcli radio wifi on`
  → within ~20 s `pi4-tether status` says `off` (Wi-Fi preferred again). Without running
  anything: Wi-Fi off and wait ~10 s, `pi4-tether status` says `on`.
- [ ] **USB tethering:** cable, Fold5 → USB tethering on → `nmcli dev` shows an ethernet device
  connected (`usb0`/`enx…`); websites load.

### 6. Terminal
- [ ] `herdr server stop`, then **SUPER+Enter**: a 2×2 grid, top-left zoomed; `C-a z` shows all
  four. **Alt+t** (new tab) → `C-a Alt+4` → the grid again.
- [ ] Bottom bar: Wi-Fi, BT, disk, CPU, temperature, memory, date, in blue; updates within
  seconds. CPU reads like the top bar's (`CPU 12% [0.60 GHz]`); under a build it gets 🟠 from
  75% and 🔴 from 90%, as the top bar turns orange/red. Emoji are in colour, not black/white.
- [ ] zsh: type part of an earlier command → **Ctrl+F** takes the grey suggestion; **Ctrl+K**
  steps through matching history.
- [ ] herdr keys: `C-a |` split, Alt+h/l move, Alt+1/2 switch tab, `C-a Alt+g` lazygit popup.
- [ ] CapsLock: tap = Esc, hold = Ctrl. F2/F3 change the volume.

### 7. Browser access (after the Split DNS step)
On the Fold5 or the Quest, typed with `http://` the first time:
- [ ] `http://izels-pi4`: the start page listing the sites.
- [ ] `http://dashboard.izels-pi4` (also `http://izels-pi4:8090/`): the dashboard, refreshing.
- [ ] `http://shell.izels-pi4`: a login, then your zsh.
- [ ] `http://desktop.izels-pi4`: noVNC asks for a username + password (`izelnakri` and yours),
  then the lock screen; password → the desktop. Drag a terminal around
  and scroll for 20 s; if it feels slow, ask Claude to measure (route via `pi4-links`, RTT,
  wayvnc CPU) before tuning anything.
- [ ] `http://stream.izels-pi4`: Sunshine; pair Moonlight with its PIN, then stream (~720p30).

### 8. Screens
- [ ] DisplayLink: unplug, plug back: the desktop returns on it within a few seconds.
- [ ] MHS dashboard: clock ticks; your login and last command appear; during step 4 the pairing
  banner with the code.
- [ ] VITURE (once you have the HDMI→USB-C adapter): plug in → notification "XR glasses on …
  1920x1080@…" → **SUPER+G**: head moves the mouse; **SUPER+SHIFT+G** stops.

### 9. Boot menu, GNOME, XR desktops (new; DisplayLink or HDMI + a keyboard)
- [ ] `sudo reboot`. On the **DisplayLink screen** (HDMI without it) the menu: `> N  Hyprland …
  running`, `N  GNOME (XR: Breezy)`, older ones; the count runs down from 5 s. Do nothing →
  Hyprland's lock screen as before. (On HDMI, U-Boot's own list comes first; ignore it.)
- [ ] Reboot, **Down** once + **Enter** → it reboots into GNOME: GDM's login → GNOME (top bar,
  Activities, Settings, Files, Console, "Breezy Desktop" in the apps). Reboot again: Hyprland.
- [ ] Reboot, pick an older generation → it boots that one (`nixos-version`); reboot without
  touching anything → still that one (`pi4-boot` shows `next`); `pi4-boot use <newest>` → back.
- [ ] Over SSH: `pi4-boot` lists the same; `pi4-boot gnome` reboots into GNOME.
- [ ] Glasses on (HDMI→USB-C adapter): in GNOME, open Breezy Desktop → turn the effect on: the
  desktop stays put as you turn your head; Ctrl+Super+Space recenters.
- [ ] In Hyprland, a terminal: `xr-stardust --flat` → a Stardust window with the launcher; Shift +
  Right-click + mouse looks around. With the glasses: `xr-stardust` (note the frame rate).

### 10. The USB copy (before the SD card is ever encrypted)
- [ ] The USB drive in the Pi (everything on it is replaced): `cd ~/.config/home-manager &&
  sudo make pi4-usb-backup DEV=/dev/sda` (the image is already built: `result-izels-pi4-usb`;
  ~15 min: writing, the Pi's identity, /home). It ends with `Done: /dev/sda boots this system`.
- [ ] `sudo poweroff`, take the SD card out, power on → the boot menu, then Hyprland's lock
  screen; log in (`testing`). `findmnt /` shows NIXOS_USB; your files are in ~; `ssh izels-pi4`,
  Wi-Fi, Bluetooth headphones and Tailscale work as before (same identity).
- [ ] `sudo poweroff`, SD card back in, power on → the SD system again (`findmnt /`: NIXOS_SD).

### 11. Daily driving
- [ ] `brave` starts; a video plays in the JBL.
- [ ] `cd ~/.config/home-manager && git pull && git status`; `nvim flake.nix` (plugins install on
  first start, ~5 min, with no errors or questions; `:Lazy` then shows all of them installed).
  Codeium asks nothing now: `:Codeium Auth` once, when you want it.
- [ ] `cd ~/.config/home-manager && claude --resume` brings back the sessions.
- [ ] Edit something small, `sudo nixos-rebuild switch --flake .#izels-pi4`: minutes, not hours.

## Reviewing the PR: a map

~18k added lines in 136 files; about a third is generated or vendored (`Cargo.lock`,
`flake.lock`, tuicr patches). Suggested order, each area self-contained:

| Area | Where | Read for |
|---|---|---|
| Flake wiring | `flake.nix` (pi4System, pi4Images, pi4Checks), `Makefile` | one machine, two build paths, one test set |
| Host config | `hosts/izels-pi4/configuration.nix`, `home/pi4.nix`, `home/{colors,notifications,ironbar,git}.nix`, `static/.config/ironbar` | what the Pi runs; what's shared with the omnibook |
| Boot + image | `modules/raspberry-pi/{firmware,rootfs,make-btrfs-fs}.nix`, `modules/build-raspberry-pi-image.nix`, `scripts/pi4-usb-backup.sh` | the boot chain (emulated-boot verified, `scripts/run-pi4.ts`); the USB copy |
| Connectivity | `modules/raspberry-pi/{passwords.nix,remote.nix,pi4-netd.sh,tailscale-join.nix,sites.nix,vnc.nix}`, `modules/tailnet-sites.nix` | hotspot policy, SSH policy, `*.izels-pi4` |
| Bluetooth | `modules/raspberry-pi/{bt-access,bt-autopair,audio}.nix`, `pkgs/pi4-rust/crates/bt-access` | pairing policy (`policy.rs`), agent (`bluez.rs`) |
| Desktop | `modules/raspberry-pi/{desktop-session,boot-menu,gnome,stardust,displaylink,xr-glasses,pi4-notify,streaming}.nix`, `pkgs/breezy-desktop.nix`, `hosts/izels-pi4/files/hyprland.lua` | locked-at-boot session, GNOME entry, screens, notifications |
| Dashboard | `pkgs/pi4-rust/crates/pi4-dashboard`, `modules/raspberry-pi/{mhs-screen,dashboard-web}.nix` | `collect.rs` (data) → `model.rs` → `view.rs` (layout) |
| VITURE | `pkgs/pi4-rust/crates/viture-*`, `pkgs/monado-viture`, `pkgs/xr-linux-driver.nix` | head tracking, Monado driver (laptop) |
| Tests | `tests/*.nix`, `pkgs/pi4-rust/*-test.nix`, `scripts/run-pi4.ts` | what's covered automatically (above) |
| Omnibook | `users/izelnakri/default.nix`, `hosts/omnibook`, `static/.config/{nvim,lazygit,tuicr}`, `pkgs/cr`, `pkgs/tuicr*.patch` | review tooling (tuicr, neogit, `cr`), shared modules |
| Fairphone | `hosts/fairphone-6-plus` | scaffold + findings, next project |
