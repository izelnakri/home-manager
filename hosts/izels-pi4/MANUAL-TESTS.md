# izels-pi4: what to know, and what to check by hand (PR #3)

Everything a machine can check is checked by `make pi4-test-fast` (on the Pi: unit tests + NixOS
VMs of each service, the hotspot policy and the real host config; see README "Testing"). This
list is the rest: real radios, real screens, real fingers. Each step says what to expect; if it
isn't that, the "if not" column of README "Peripheral checklist" has the first commands to run.

## This round, in this order

**Round 15** (2026-12-12): the Pi powered itself off from heat (no heatsink: 90 °C in a long
build). Both disks written again: restart into either. Then:
- `cat /sys/class/thermal/thermal_zone*/trip_point_*_temp` → 80000 (passive) and 90000; under a
  build (`nix build .#checks.aarch64-linux.sos-display-modes --rebuild`), the temperature holds
  near 80–84 °C, `journalctl -u sos-thermal-builds` shows builds held to fewer cores past 86, and
  typing in a terminal stays smooth. Best of all for speed: any fan or heatsink.
- `hyprctl monitors`: HDMI and the DisplayLink screen each at their chosen mode
  (`sos-display-modes` in the journal says why: link and budget).
- `iw reg get` → TR (the Wi-Fi country of the time zone; now shared with the phone).

**Round 14** (2026-12-12): the phone's USB internet before *and* after unlocking, `izels-pi4` over
the cable, the hand-over on systemd 262. Both disks written again; restart into either. Then,
with the test phone (Fairphone 6, Android, USB debugging on) on a USB-A port:

- **Unlock phase:** "Allow USB debugging?" → Allow (the unlock system's key is new each start, in
  RAM). gnirehtet's VPN comes on (key icon). Termux: `ssh -p 2222 unlock@izels-pi4` works now
  (was: only `@localhost`; gnirehtet gave the phone 8.8.8.8, which doesn't know izels-pi4; now
  the Pi's relay DNS, 10.47.0.1). A website opens over the cable.
- **The hand-over:** the password → the main system starts with **no restart** (was: systemd
  262 refused the soft-reboot, "Access denied", and the Pi restarted). The key icon goes away
  at the hand-over (the unlock system stops the VPN), so the phone's Wi-Fi/Bluetooth/mobile data
  carry on instead of a dead tunnel.
- **Main system:** the phone asks "Allow USB debugging?" once for the main system's key → tick
  **Always allow** → the VPN comes back by itself; `ssh izelnakri@izels-pi4` and websites work
  over the cable. Next boots: no question for the main system.
- **Hotspot and Bluetooth** (USB unplugged, or the VPN off: Settings → Network & internet →
  VPN): `izels-pi4` Wi-Fi (password izelnakri) and Bluetooth tethering each: a website, and
  `ssh izelnakri@izels-pi4`. (Round 14's "nothing works" was the stranded VPN, not these.)
- **Web dashboard** `http://izels-pi4:8090`: Wi-Fi with ↑/↓ speeds (a Wi-Fi link isn't labeled
  "WIRED" any more when NetworkManager isn't up yet).

**Round 13** (2026-12-10): the phone on the Pi's USB-A port, the menu's buttons on a phone, the
Fairphone's config in a VM. Both disks written again; restart into either. Then:

- **Phone on USB-A, "USB tethering" on** (Android: USB Preferences → "This device" controls USB,
  which is right: the Pi's USB-A port is a host only, it can't take that role):
  - The Pi's internet stays on its Wi-Fi: `ip route | grep default` lists wlan0 (600) first and
    the phone (700) after it. A phone without internet of its own sinks further (+20000).
  - **SSH from the phone to the Pi:** `sos-uplink` (or `ip -4 addr`) shows the Pi's address on
    the phone's network (`10.x.y.z`); in Termux `ssh izelnakri@10.x.y.z` with the password
    works (and mosh). Unplugged, that network no longer takes passwords.
  - **The Pi's internet on the phone** over USB-A takes USB debugging (Developer options):
    gnirehtet starts by itself (`systemctl status sos-phone-internet`); Termux then also
    reaches the Pi at `ssh -p 2222 izelnakri@localhost`. Without USB debugging: Wi-Fi
    (the `izels-pi4` hotspot) or Bluetooth.
- **Boot menu on a phone** (over SSH, or any small terminal): the buttons are always there now:
  ▲ ▼ ↵ GO / on one row under 40 columns (FIND, DISKS, OFF on a second row when there's room),
  each stretched to the width for a thumb.
- **Fairphone config in a VM:** `make pi4-test T=fp6-host` (~15 min): boots the phone's real
  config, Phosh, Waydroid, and SSH over a virtual USB cable.

**Round 12** (2026-12-10): router, IPv6, never asleep. Both disks written again; restart into
either. Then, before Round 11's list:

- **IPv6 on the hotspot:** join `izels-pi4` while the Pi is on 5 GHz Wi-Fi. The device gets an
  `fd42:5049:3400:1:` address, `ping -6 fd42:5049:3400:1::1` reaches the Pi, and
  https://test-ipv6.com shows IPv6 working (NAT). The same over Bluetooth tethering (`:3::`). USB
  and the no-Wi-Fi fallback hotspot stay IPv4.
- **Router:** `sysctl net.ipv4.tcp_congestion_control` says `bbr`; `vnstat -d` counts traffic per
  day; a big download over the phone's tethering doesn't stall. Ads are blocked only with
  `sos.router.blockAds = true`.
- **Never asleep:** `systemctl suspend` is refused; GNOME left idle doesn't suspend.
- **Status bar:** volume, CPU and network refresh every 5 s, disk every 30 s; `htop` shows ironbar
  far below a core.
- **Compiler cache:** `nix-ccache --show-stats` after a Fairphone kernel build shows hits on a
  rebuild.

**Round 11** (2026-12-09). Both disks are written for you (see the PR), so just restart. Then:

- **Boot menu:** the count really runs its 34 s. It counts on the Pi's own clock, not the wall
  clock, so a time sync during the menu (+34 days seen in the unlock log) can't end it early.
  Every item shows its **city** (the time zone it was built under): `Istanbul`, `Madrid`...
  "Starting ..." repeats the one picked: its name, date, city, disk and kernel.
  - **Vim keys:** j/k or Ctrl+J/Ctrl+K move, Ctrl+D/Ctrl+U a half page, g/G top/bottom, l (or
    Enter/Space) starts, h or q go back.
  - **Search:** `/` or any letter that isn't a key above starts one. Typing filters, Backspace
    edits, Esc clears. The digits still pick by number.
  - **Thumbs:** the ▲/▼ page buttons are 3 rows tall. On a wide screen (100+ columns), a button
    bar: ▲ UP, ▼ DOWN, ↵ START, / SEARCH, ⇄ DISKS, POWER OFF.
  - **Look:** the Parrots of Paradise colours as cards on the dark ground, the picked one lit,
    a green/purple rule, a bar for the count.
  - **Pressed early:** Enter (or Down, Down, Enter) pressed while the menu is still coming up
    starts what it should. Before, an early Enter arrived as Ctrl+J and moved down.
- **zsh:** every new line starts in insert mode. Before, after a command run from normal mode,
  the next prompt began in normal mode, so `echo` became `o`. Esc, then b/w/e, dw, ciw, daw, x, D
  as on the omnibook. The VM test types each of these.
- **Boot without the tailnet:** offline (or before Tailscale is logged in), the boot no longer
  waits up to 5 min for Sunshine's tailnet page. No failed `systemd-vconsole-setup` either when a
  screen appears mid-boot (it tries again 2 s later).
- **Scrolling:** Claude Code 4x per notch (`CLAUDE_CODE_SCROLL_SPEED`; `/scroll-speed` tries
  others live), herdr 5 lines per notch, Hyprland wheel 1.5x and touchpad 2x (both machines).
- **Phone on USB-A:** the Pi saw nothing at all when the phone was plugged in or replugged.
  No USB event, on any port, not even an error, which a bad port or driver would give. Try
  **another cable** (many USB-C cables are charge-only), in a black USB 2 port. `lsusb` should
  list the phone. External hubs no longer sleep (one did, with wake-up off, and would have
  missed the phone). Then `sudo journalctl -fu sos-phone-ssh` shows it, and tethering both ways
  works as in step 14.

**Round 10** (done):

Install first (your sudo password changed, so this round is built and tested in
VMs, not installed). Booted from the microSD as now, in `~/.config/hm-pr3`:

    sudo nixos-rebuild boot --flake .#izels-pi4-sd-encrypted   # the card: both its systems
    sudo make pi4-encrypt-update DEV=/dev/sda DISK=usb         # the USB drive: both, the disk password once

**Your password:** users are declarative here (users.mutableUsers = false): the rebuild sets the
login/sudo password back to `sos.password` ("testing"). To keep the new one, put it in
`sos.password` (modules/raspberry-pi/passwords.nix) before running these. The disk password is
separate (LUKS: `sudo cryptsetup luksChangeKey /dev/disk/by-partlabel/CRYPT_SD`, `CRYPT_USB`).

Then reboot. (The second one used to refuse from an encrypted system, "sos-root is already open";
it opens the other disk under its own name now.)

- **zsh: vim keys as on the omnibook** (zsh-vi-mode again: `ciw`, `di"`, visual mode, `y` to
  the clipboard, the cursor's shape per mode; Ctrl+R/T fzf, Ctrl+F the suggestion, Ctrl+K/J
  history, as before).
- **herdr: Alt+h/j/k/l out of a zoomed pane** and on to the next one in one press (as tmux).
- **Boot menu, both disks:** with the card and the drive in, every generation of both, each
  saying which disk it's on (`SD card (this one)`, `USB drive (sda)`); one on the other disk:
  that disk starts it (its default from then on), the password again there. **f** (or Tab, or a
  tap on the title) cycles the filter: all disks, this one only, the other one only.
- **Online before unlocking from the first start:** writing a disk now copies the saved Wi-Fi
  networks onto its unlock system too (a fresh card had none until its main system had run).
- **USB tethering before unlocking:** the prompt's third line says the Pi's address on the
  phone's network (`Online: via a phone over USB (… the Pi is 192.168.x.y there)`): from the
  phone, `ssh -p 2222 unlock@192.168.x.y`. With tethering on, the phone shares its own internet
  (mobile data) with the Pi; the Pi's internet for the phone over USB is gnirehtet (USB debugging).
- **HiDPI:** Hyprland scales each screen by its size (a 4K screen about 2, this 1080p one 1), and
  Brave/Electron apps run natively on Wayland, so they follow it, sharp.

**Round 9** (check these first):
- **Your sites without Tailscale** (on the Pi's hotspot, its Bluetooth network or the USB-C
  cable): once per phone, open `http://izels-pi4/ca.crt` and install it (Android: Settings >
  Security > Encryption & credentials > Install a certificate > CA certificate). Then
  `https://desktop.izels-pi4`, `https://shell.izels-pi4`, `https://dashboard.izels-pi4`,
  `https://izels-pi4` open with a padlock; plain `http://…` there goes to `https://`. Over
  Tailscale both work as before.
- **Unlock over Bluetooth, surviving its drops:** the Pi's Bluetooth chip stalls now and then
  (the kernel: "bnep0: transmit queue timed out"); the phone rejoins in seconds, but Android
  ends an SSH session with the network. mosh carries on: in Termux,
  `mosh --ssh="ssh -p 2222" unlock@10.44.0.1` (Bluetooth) or `@10.42.4.1` (hotspot). Same prompt.
- **USB phone: a 1-minute check.** In the whole round the Pi's USB saw no data connection from
  the phone at all (the kernel logs even a failed one). On the Pi, `sudo dmesg -w`, then plug
  the phone in (unlocked, its USB notification set to *USB tethering* or *File transfer*):
  - a line `usb 1-1.x: new high-speed USB device` → the Pi has it; `journalctl -u sos-phone-ssh`
    and `sos-uplink` take it from there;
  - an error line (`device descriptor read`, `unable to enumerate`) → the cable's data is bad;
  - nothing at all → no data wires reach the Pi: another cable, or the same cable with a USB
    stick in the same port (it must show up) to rule the port out.

**Round 8** (check these first; then section 14, internet both ways):
- **USB phone, still nothing on the Pi:** with the new cable too, the Pi's USB saw no device
  (no line in any boot). The most likely reason now: Android in "charging only" with USB
  debugging off doesn't show itself on USB at all. Turn on USB debugging (Developer options),
  or pick USB tethering / File transfer in the phone's USB notification, then plug in;
  `journalctl -u sos-phone-ssh -f` shows the phone the moment the Pi sees it. The Pi's side of a
  phone's USB tethering is now tested through the kernel's real USB stack (sos-usb-tether).
- **Online or not, everywhere:** the unlock prompt says whether the Pi is online and through
  what (`Online: via Wi-Fi "…"`, a phone over USB/Bluetooth); `sos-uplink` after unlocking.
  Round 7's offline unlock phase was its first boot: the saved Wi-Fi networks are copied from
  the main system, which hadn't run yet; the next unlock phase was online.
- **Bluetooth network staying up:** the Pi no longer pages devices that are off while a phone
  is on its Bluetooth network, backs off for ones that stay off (1, 2, 4... 10 min), and the
  unlock system doesn't try headphones (it has no audio).
- **Boot menu buttons always:** with ten generations the menu had no room for padding and
  dropped it; it now keeps 5-row buttons and scrolls (tap "▲ more" / "▼ more" to page).

**Fixed since your last round** (round 7; check these first, on the USB drive):
- **Faster to a usable screen.** The MHS screen shows the boot's progress ~3 s after the kernel
  starts (its driver in the initrd; it was white until ~16 s). No 1 s firmware wait, no rainbow
  splash, no 2 s U-Boot "Hit any key" (its menu stays, 2 s). After unlocking, the desktop no
  longer waits ~18 s for Home Manager re-linking an unchanged home.
- **Boot menu for thumbs:** each entry a 5-row button (padding above and below, highlighted
  whole), a gap between buttons; a tap anywhere on a button picks it.
- **Rollback that works:** a generation is marked good 2 min after *it* came up; it was marked
  at once (the unlock phase had used up the timer), so a broken one was never rolled back.
- **Internet before unlocking:** your saved Wi-Fi networks are copied to the unlock system (at
  every boot of the main system, and when you add or forget one), so it's online and shares it
  on the hotspot, Bluetooth and USB-C before the disk is open. (Their passwords are on its
  unencrypted partition; nothing else is.)
- **A phone on the Pi's USB-A: SSH and internet through the Pi.** With USB debugging on, the
  phone gets `ssh -p 2222 <user>@localhost` (as before) and now internet through the Pi
  (gnirehtet: the Pi installs its app once; the phone asks once to allow its VPN). The other
  way, the phone's internet for the Pi: turn on USB tethering on the phone, NetworkManager
  takes it. **Cable:** both of your rounds used an adapter with a USB-C *socket* on a USB-A
  plug; those can't tell the phone it's on a computer (no USB-C pull-up), so the phone only
  charges and the Pi sees no device (every boot's log: no new USB device). It needs a
  one-piece **USB-A-to-USB-C cable** (any data cable that came with a phone).
- **DisplayLink on low power:** the prompt retries the screen every 3 s (was 10), so a dock that
  comes up late (39 s on the phone's power) gets it within 3 s. A phone's USB-C can't power the
  Pi, the dock and the drive together; the dock then doesn't start at all (no USB device in
  those boots), which only more power fixes (a power bank, or the dock's own supply).

1. **The encrypted USB drive** (section 13, ~20 min). It's already written and brought up to this
   branch (`sudo make pi4-encrypt-update DEV=/dev/sda`), so start at its second step: power off,
   SD card out, power on. The SD card isn't touched.
2. **The SD card on this branch** (sections 1-12): SD card back in, `sudo nixos-rebuild boot
   --flake ~/.config/home-manager#izels-pi4`, reboot. (`boot`, not `switch`: it starts at the
   reboot, and the running generation stays in the boot menu as the way back.) Skip section 10:
   the USB drive holds the encrypted system now.
3. Once 1 and 2 pass: the SD card encrypted too (section 13's last step).
4. Then (not in this list yet): the passwords out of the public repo; the Fairphone 6+.

## Before you start: things to know

**Applying it**
- `sudo nixos-rebuild switch --flake ~/.config/home-manager#izels-pi4` applies everything except
  the boot chain. The natively built kernel, initrd and U-Boot start at the **next reboot** (step 1).
- **If a reboot doesn't come back:** the previous system is still on the card: pick it in the boot
  menu (DisplayLink, 15 s) or U-Boot's (HDMI, 2 s), or `ssh -t izels-pi4 pi4-boot menu`. If
  nothing starts at all: put the card in any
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
`hosts/izels-pi4/configuration.nix`; the one password `testing` (`sos.password`, `modules/raspberry-pi/passwords.nix`; hashed at build time, salt
`Pi4nasSaltFixed1`) is too. No SSH/GPG private keys are in git; the Tailscale key and other
secrets are only in `secrets/*.age`.

**Limits worth knowing**
- **Hotspot:** runs alongside Wi-Fi on 2.4 GHz and on **5 GHz non-DFS channels (36-48 or
  149-165)**; your router's `Moris_5GHz` is on 44 now. On a DFS channel (52-144) the chip refuses.
  Alongside 2.4 GHz, Bluetooth headphones may stutter while a device on the hotspot is busy
  (`sos.hotspot.alongside24GHz = false` turns it off there).
- **USB Wi-Fi adapters:** plugging one in or out makes the built-in Wi-Fi reconnect once (~5 s;
  NixOS restarts wpa_supplicant, only the hotspot interface is exempt).
- **Video:** the Pi 4 has no hardware video encoder: VNC/browser desktop is sharp for text,
  Moonlight ~720p30. Smooth 1080p60 needs a sender with an encoder (an N100 mini PC).
- **Lock screen:** notifications can't show above it, so while locked the Pi draws Hyprland's own
  overlay instead (visible, not clickable): accept a pairing with **SUPER+Y** there.
- **SUPER+N** (new: hide a notification) sits next to **SUPER+M** (exit Hyprland; it restarts
  locked).
- **From the Pi:** `make pi4-verify` and `make run-pi4` need x86_64 (the QEMU runner). `gh` is
  there now (your login in `~/.config/gh/hosts.yml`), also as git's credentials for https pushes.
- **SSH password guessing** is slowed per address: retyping a wrong password, any number of times
  at a person's pace, is never blocked; firing many attempts at once gets that address refused
  for up to 10 min (Tailscale devices are never slowed). If it ever happens to you: wait, or come
  in over Tailscale.
- **The disk password prompt** hands over without a reboot (systemd soft-reboot: the main system
  starts on the prompt's own kernel), so both come from the same build: update the drive with
  `sudo make pi4-encrypt-update DEV=/dev/sda`, not one system alone.

## The checks (about 60 min, in this order; 12 needs the Omnibook, ~15 min more)

### 1. Install, then reboot
- [ ] `sudo nixos-rebuild boot --flake ~/.config/home-manager#izels-pi4` ends without errors
  (26.05 → 26.11: `boot` rather than `switch`, so nothing changes under the running desktop).
- [ ] `sudo reboot`. Within ~2 min: the lock screen on the DisplayLink screen, the dashboard on
  the MHS screen, `mosh izels-pi4` works, the JBL reconnects by itself.
- [ ] Memory safety (new): `swapon` lists `/dev/zram0` (~3.8 GB); `oomctl` lists the monitored
  slices. Running out of memory now stops the heaviest program instead of freezing the Pi.
- [ ] Time zone (new): `sudo systemctl start tzupdate`, then `date` shows your local time
  (`+03` in Turkey); the top bar's clock agrees. Abroad it changes by itself after joining
  Wi-Fi; `iw reg get` shows the matching Wi-Fi country (TR).

### 2. Notifications (new)
- [ ] Unlock, then in a terminal: `notify-send "hello" "from the Pi"`. A dark box with a green
  title, top right, gone after 6 s.
- [ ] **SUPER+N** hides it early; **SUPER+SHIFT+N** brings it back.
- [ ] `sos-notify "from a script" "works over SSH too"` from an SSH session: same box on the screen.
- [ ] Lock (or wait for the lock), then `sos-notify test locked`: Hyprland's overlay text shows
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
  `sos-headset test` → `result: sound=y microphone=y`.

### 5. Network: the ways in
- [ ] `sos-access`: four ways in, lowest latency first; line 1 is the hotspot state. On
  `Moris_2.4GHz` the hotspot runs alongside it too, on its channel (2.4 GHz).
- [ ] **Hotspot alongside Wi-Fi** (needs the router's 5 GHz on channel 36-48): `sos-wifi` → join
  `Moris_5GHz`. Within ~10 s `izels-pi4` appears on the phone; `sos-access qr` shows its QR.
  Join it with `izelnakri`: `mosh izels-pi4` works (also from a device without your key, with
  your login password) and websites load (the Pi shares its internet). `curl -m 5
  http://izels-pi4:8090` from it fails: only SSH and mosh are open on the hotspot.
- [ ] **Fallback after 30 s:** router off (or out of range) → after ~30-40 s `izels-pi4` appears;
  join, `mosh izels-pi4`. Router back on: the Pi rejoins it within ~10 min of the
  hotspot being idle (or `sos-hotspot off` at once).
- [ ] **SSH policy** (mosh logs in through SSH, so the same applies): over Tailscale, `mosh izelnakri@izels-pi4` with the password works. Over the
  LAN, `ssh izelnakri@izels-pi4.local` without a key → "Permission denied (publickey)" (expected).
- [ ] **Guessing slowed, people not:** from the phone on the hotspot, `ssh izelnakri@izels-pi4`
  and type a wrong password many times (new connections too): it keeps asking; the right one
  logs in. (The burst case is checked by `tests/sos-hotspot.nix`.)

- [ ] **Tethering, the Fold5 on the Pi's internet:** Fold5 → Bluetooth → izels-pi4 → ⚙ →
  "Internet access" on; Wi-Fi and mobile data off on the phone → websites load.
- [ ] **Tethering, the Pi on the Fold5's internet:** Fold5 → Mobile Hotspot and Tethering →
  Bluetooth tethering on. `sos-tether` → "On Izel's Z Fold5's internet"; with the Pi's Wi-Fi off
  (`nmcli radio wifi off`), `curl -sI https://nixos.org | head -1` answers; `nmcli radio wifi on`
  → within ~20 s `sos-tether status` says `off` (Wi-Fi preferred again). Without running
  anything: Wi-Fi off and wait ~10 s, `sos-tether status` says `on`.
- [ ] **Laptop over the USB-C cable** (when a laptop is around): wall supply out, a USB-C data
  cable from the laptop into the Pi's power port (the laptop now powers it; nothing else on the
  Pi's USB). The laptop shows a new wired connection with a 10.45.0.x address and its own
  internet unchanged; `mosh izelnakri@10.45.0.1` works with your password; `screen /dev/ttyACM0`
  → Enter → `login:`. `cat /sys/class/hwmon/hwmon*/in0_lcrit_alarm` stays `0` (enough power).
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
- [ ] Key repeat (new): hold a letter: it repeats after ~0.2 s, fast (50/s); a normal tap never
  types it twice. The mouse is at its fastest. Same in GNOME (Settings → Keyboard/Mouse).

### 7. Browser access (after the Split DNS step)
On the Fold5 or the Quest, typed with `http://` the first time:
- [ ] `http://izels-pi4`: the start page listing the sites.
- [ ] `http://dashboard.izels-pi4` (also `http://izels-pi4:8090/`): the dashboard, refreshing.
- [ ] `http://shell.izels-pi4`: a login, then your zsh.
- [ ] `http://desktop.izels-pi4`: noVNC asks for a username + password (`izelnakri` and yours),
  then the lock screen; password → the desktop. Drag a terminal around
  and scroll for 20 s; if it feels slow, ask Claude to measure (route via `sos-links`, RTT,
  wayvnc CPU) before tuning anything.
- [ ] `http://stream.izels-pi4`: Sunshine; pair Moonlight with its PIN, then stream (~720p30).

### 8. Screens
- [ ] DisplayLink: unplug, plug back: the desktop returns on it within a few seconds.
- [ ] DisplayLink sandboxed: `ps -o user= -C DisplayLinkMana` → `dlm` (not root); `grep CapEff
  /proc/$(systemctl show -p MainPID --value dlm)/status` → all zeros. Unplug + plug back as above
  still works; a dock with two screens shows both.
- [ ] MHS dashboard: clock ticks; your login and last command appear; during step 4 the pairing
  banner with the code.
- [ ] VITURE (once you have the HDMI→USB-C adapter): plug in → notification "XR glasses on …
  1920x1080@…" → **SUPER+G**: head moves the mouse; **SUPER+SHIFT+G** stops.

### 9. Boot menu, GNOME, XR desktops (new; DisplayLink or HDMI + a keyboard)
- [ ] `sudo reboot`. On the **DisplayLink screen** (HDMI without it) the menu: `> N  Hyprland …
  running`, `N  GNOME (XR: Breezy)`, older ones, and `sda  USB drive (encrypted): power off, SD card out, power on` while the USB
  drive is in (Enter on it does nothing). The count runs down from 15 s (any key stops it). Do nothing →
  Hyprland's lock screen as before. (On HDMI, U-Boot's own list comes first; ignore it.)
- [ ] Reboot, **Down** once + **Enter** → it reboots into GNOME: GDM's login → GNOME (top bar,
  Activities, Settings, Files, Console, "Breezy Desktop" in the apps). Reboot again: Hyprland.
- [ ] Reboot, pick an older generation → it boots that one (`nixos-version`); reboot without
  touching anything → still that one (`pi4-boot` shows `next`); `pi4-boot use <newest>` → back.
- [ ] The menu itself (here and in the unlock prompt's): each entry is a tall block, its details
  dim under it (`built <date>`; in the unlock prompt: kernel, `starts by default`, `last good`);
  on a narrow screen (the 3.5" one, a phone over SSH) everything centered. Hold Down, then Up:
  the selection moves with no flicker. Tap an entry: it starts. Last entry **Power off**: Enter
  → the Pi turns off. **Ctrl+C** anywhere in the menu → the selection jumps to Power off and says
  "Enter: power off"; Up → back to the list, nothing happens.
- [ ] Over SSH: `pi4-boot` lists the same; `pi4-boot gnome` reboots into GNOME.
- [ ] Reboot; while the screen counts down, `ssh -t izels-pi4 pi4-boot menu` → the same menu;
  the screen says "Someone is choosing over SSH" and stops counting; Enter on the running one
  there → the screen's menu ends too, the desktop comes. (`q` instead: the screen counts on.)
- [ ] Glasses on (HDMI→USB-C adapter): in GNOME, open Breezy Desktop → turn the effect on: the
  desktop stays put as you turn your head; Ctrl+Super+Space recenters.
- [ ] In Hyprland, a terminal: `xr-stardust --flat` → a Stardust window with the launcher; Shift +
  Right-click + mouse looks around. With the glasses: `xr-stardust` (note the frame rate).

### 10. The USB copy (unencrypted; skip this round)
**Skip it now:** the USB drive holds the encrypted system (section 13), which this would erase.
It's for a plain copy on another drive.
- [ ] The USB drive in the Pi (everything on it is replaced): `cd ~/.config/home-manager &&
  sudo make pi4-usb-backup DEV=/dev/sda` (the image is already built: `result-izels-pi4-usb`;
  ~15 min: writing, the Pi's identity, /home). It ends with `Done: /dev/sda boots this system`.
- [ ] `sudo poweroff`, take the SD card out, power on → the boot menu, then Hyprland's lock
  screen; log in (`testing`). `findmnt /` shows NIXOS_USB; your files are in ~; `mosh izels-pi4`,
  Wi-Fi, Bluetooth headphones and Tailscale work as before (same identity).
- [ ] `sudo poweroff`, SD card back in, power on → the SD system again (`findmnt /`: NIXOS_SD).

### 11. Daily driving
- [ ] `brave` starts; a video plays in the JBL.
- [ ] `cd ~/.config/home-manager && git pull && git status`; `nvim flake.nix` (plugins install on
  first start, ~5 min, with no errors or questions; `:Lazy` then shows all of them installed).
  Codeium asks nothing now: `:Codeium Auth` once, when you want it.
- [ ] `cd ~/.config/home-manager && claude --resume` brings back the sessions.
- [ ] Claude Code is the newest (new: from its own installer, `home/claude-code.nix`): `claude
  --version` matches the latest release; `systemctl --user list-timers claude-code-update` shows
  the daily update. `gh pr view 3` works.
- [ ] Edit something small, `sudo nixos-rebuild switch --flake .#izels-pi4`: minutes, not hours.
- [ ] **Phone link:** KDE Connect app on the Fold5, same Wi-Fi → `izels-pi4` listed → Pair → accept in
  `valent`. Copy text on the phone → paste on the Pi; a phone notification shows on the Pi.
- [ ] **~/Sync with the phone:** Syncthing-Fork → + → scan `sos-sync qr` → `sos-sync accept` → accept the
  Sync folder on the phone; a photo put in it appears in ~/Sync on the Pi.

- [ ] **Printing** (when a printer is around): on its Wi-Fi, `lpstat -e` lists it; Brave → Print →
  it's in the list, the page comes out. USB: plug it in, `lpstat -e` (or add it once in
  `system-config-printer`), `lp file.pdf`.

### 12. With the Omnibook (when it's back; it switches to this branch first)
- [ ] **Fastest route:** on the Omnibook, `sos-route`: `izels-pi4 → wifi` (or `tailscale` away from
  home). Join the Pi's hotspot: within ~5 s `hotspot 10.42.4.1`. USB-C cable in (wall supply
  out; the Omnibook powers the Pi): `usb 10.45.0.1`, ~1 ms. The cable is the Pi's power, so take
  the link down instead: `nmcli dev disconnect <its enx… device>` → the next route within ~5 s
  (`nmcli dev connect` → back). `mosh izels-pi4` works each time, and on the Pi `sos-route`
  shows `omnibook` on the same link.
- [ ] **Pair:** on the Pi `sos-share pair omnibook` → "paired with omnibook".
- [ ] **Keyboard + mouse:** `sos-share input on omnibook` on the Pi: the pointer leaves the Pi's
  screen on the left and types on the Omnibook; `sos-share input on izels-pi4` on the Omnibook:
  the other way. Take the cable link down while using it (as above): it carries on over the next
  route within ~5 s.
- [ ] **Audio:** on the Pi `sos-share audio to omnibook` → a video's sound plays on the Omnibook;
  `sos-share audio off` → back on the Pi. On the hotspot (no cable) it goes over Tailscale.
- [ ] **Deploy from the Omnibook:** in its repo, `make pi4-deploy` → one sudo password prompt for the
  Pi → "Done"; on the Pi `readlink /run/current-system` is the new system.
- [ ] **~/Sync:** on the Pi `sos-sync pair omnibook` → "paired". A file put in ~/Sync on one shows up on
  the other within ~10 s. Phone tethering as the Omnibook's internet: `sos-sync` says paused.


### 13. The encrypted disk (USB drive first, then the card)
- [x] On the Pi (booted off the card): `sudo make pi4-encrypt DEV=/dev/sda` → ERASE, the password
  twice → "Done" and a recovery key: write it down. (Done 2026-12-05; brought up to this branch
  with `sudo make pi4-encrypt-update DEV=/dev/sda`, which keeps everything on it.)
- [ ] Power off, card out, power on. For ~20-40 s nothing on DisplayLink (U-Boot draws on HDMI
  only), then the password prompt on the screen (DisplayLink too); it waits, no countdown. (The
  card stays the default: with both in, the Pi starts the card, whose boot menu lists the USB
  drive with this how-to.) A wrong password → "Wrong password (1)" after a few seconds; the
  right one → "Starting nixos-system-…", a few seconds of the prompt's screen going away, then
  the boot menu (15 s) and the desktop as usual, **without a black restart** (soft-reboot: the same kernel
  carries on, the screens stay lit; SSH sessions to the prompt end, `ssh izels-pi4` works ~20 s
  later). `lsblk` shows `sos-root` (crypt) under the USB drive's 3rd partition; `nproc` → 4;
  `systemctl show -P SoftRebootsCount` → 1.
- [x] **Round 1 (2026-12-06): the hand-over failed** (after the right password: screens dark, MHS
  white, the main system never started).
- [x] **Round 2 (2026-12-06): the same hang, and no reset** (the kernel stopped the watchdog at
  the kexec; fixed).
- [x] **Round 3 (2026-12-06): the watchdog reset worked, "safe mode" (one CPU) hung too, and the
  RAM log was empty every time.** So the main kernel died right at the kexec, whatever the
  CPUs: kexec itself doesn't work on this Pi. **Round 4:** no kexec any more. The main system
  starts on the unlock system's own running kernel (systemd soft-reboot; tested end to end in
  the VM test `sos-unlock`, which now does exactly this from the encrypted disk). Expect the
  step above. If it still fails: wait 3 minutes (the watchdog, then the prompt again), then
  power off, card in, and tell Claude (the unlock system's journal on the drive has the whole
  hand-over now: it no longer leaves its kernel).
- [x] **Round 4 (2026-12-07): the hand-over itself worked** (soft-reboot, the main system's
  systemd up on the drive), **but the main system was dead to everyone but root:** the drive's
  `/nix` was root-only (`700`: btrfs makes a new subvolume's top directory so, the disk was laid
  out like that from the start), so every program run as a normal user or a service's own user
  failed with "Permission denied": no desktop, no DisplayLink, no logins, SSH refused you. Looked
  like a dead Pi; the power cycles after it were the short starts. Fixed: new disks get `755`
  (disk.nix), the unlock prompt opens it and checks a normal user can run the system before
  handing over (else it stays at the prompt and says why), the main system's activation and
  `pi4-encrypt-update` fix older disks; the VM test now lays the drive out that way and checks
  normal users and services after the hand-over. The journal is written every 15 s now (each
  start's last minutes were lost at the power cut).
- [x] **Round 5 (2026-12-06): the main system came up both times, its programs ran (round 4's
  fix held), but no screen:** the soft-reboot keeps the devices, so udev adds none of them again,
  and the services that a device's arrival starts never started: DisplayLink's manager (no
  external screen, nor the boot menu on it), the MHS screen's dashboard (stuck on the prompt's
  last frame). Fixed: `sos-unlock-devices` starts each of them in the main system, as a cold
  boot does, before the boot menu (the VM test: a device added at the prompt, its service
  started again after the hand-over). Also from the logs:
  - The phone cable: no phone appeared on the Pi's USB in any start (8 starts, both phones;
    the mouse in the same port did): the C-female-to-A adapter passes power only. The phone
    service now logs every USB device it sees and, after a minute with no phone, says so
    (`journalctl -u sos-phone-ssh`).
  - Bluetooth: the Fold5 joined and got 10.44.0.20, but no SSH ever reached the Pi: the name
    went to the phone's other networks. The Termux config (README, "By name on any link")
    tries the Pi's own addresses first; or `ssh -p 2222 unlock@10.44.0.1`.
  - The Fairphone couldn't pair: the unlock system waited for an accept on the Pi, which nobody
    can give with the disk locked. Now any phone pairs there (one tap on the phone), and any
    keyboard or mouse in pairing mode is paired and connected by itself; a keyboard paired at
    the prompt is handed to the main system (its key), so it keeps working after.
  - Bluetooth's first "power on" failed in every start (it came back 3 s later): it retries now.
  - The hotspot worked: `ssh -p 2222 unlock@izels-pi4` from the Fold5, the password, the hand-over.
- [x] **Round 6 (2026-12-06): Bluetooth and the hotspot worked** (the Fairphone paired with
  nothing on the Pi, SSH and the password over both), **the main system came up, but the
  external screen stayed dark:** DisplayLink's manager was started this time, but couldn't open
  the dock. Its device file kept the group the unlock system gave it, by that system's
  numbers (displaylink 989 there, 983 here: each system numbers its own groups), and after a
  soft-reboot udev doesn't go over the devices again. Fixed: right after the hand-over every
  device is added again (udev's coldplug, what a cold boot does), so owners and groups are this
  system's, then the services devices start (the VM test: a group numbered differently in the
  two systems, its devices' files by the main system's number after the hand-over).
  - The boot menu after the hand-over waited for a screen 2 minutes, then failed (the desktop
    waited too). The menu is now the prompt's, right after the password (below); the main
    system's on-screen one is off on the encrypted disk.
  - DisplayLink checks itself now: `journalctl -u dlm-check` says "screen on card1-DVI-I-1
    after 4s", or why not (the dock's group is fixed on the spot, then one restart).
  - The cable: the Pi's USB saw no phone again (its list: the keyboard dongle, the drive, the
    dock). Same adapter? A plain USB-C-to-A cable straight into the Pi.
  - The SSH session ends at the hand-over (the unlock system stops); it now says where to go:
    "In about a minute: ssh izelnakri@<the address you used>".
- [ ] **Round 7 (with what was planned for round 8: other kernels, the other disk):**
  - [ ] Once, first: the SD card's system from this branch (its U-Boot reads "the next start
    from USB, once"): the Pi on the SD card, then from the laptop `make pi4-deploy ACTION=boot`
    (the Pi's sudo password), `sudo reboot` on the Pi.
  - [ ] SD card → USB drive: on the SD card's system `pi4-boot` lists "sda USB drive
    (encrypted): restart from it"; `pi4-boot disk /dev/sda` (or pick it in its menu) → the Pi
    restarts into the USB drive's prompt, the SD card still in.
  - [ ] The right password on the screen → the menu there (a cyan title, the selection cyan,
    sized to the screen): every generation (Hyprland and GNOME
    each), the marked one, "starts in 40s", then "SD card (mmcblk0): restart from it"; any key
    waits; Up/Down + Enter, its number, or a tap → the desktop on the DisplayLink screen.
    `journalctl -u dlm-check`: "screen on … after Ns".
  - [ ] `sudo reboot` there → the SD card's system again (the USB drive was for one start).
  - [ ] Again into the USB drive; the password over the hotspot or Bluetooth (Termux) → the
    same menu there, a tap picks (turn the phone: it redraws to fit; long lines cut, not
    wrapped); the session ends with "In about a minute: ssh izelnakri@…". `pi4-boot menu` on
    the SD card's system: the same menu, the same look.
  - [ ] An older generation once → it starts; the next start marks the newest again.
  - [ ] A generation marked "(linux-…: another kernel)", if the drive has one: "1 Start it now,
    on this kernel" → its desktop, `lsmod | grep evdi` (this kernel's drivers); "2 Restart with
    its own kernel" → a restart, the password again, it starts; back to the newest the same way.
  - [ ] From the USB drive's menu, "SD card: restart from it" → the SD card's system.
  - [ ] (Optional) The phone on a plain USB-C-to-A data cable, USB debugging on: Allow, then
    `ssh -p 2222 unlock@localhost` from Termux.
- [ ] If the prompt itself fails: a photo of the screen, power off, card back in → the card's
  system as before.
- [ ] Once more, answering elsewhere: from the phone on the hotspot (round 1: worked),
  `ssh -p 2222 unlock@izels-pi4` → Enter → the password → the SSH session ends, the Pi comes
  up. Over Bluetooth (round 1: worked; round 2: dropped every ~16 s, the Pi was asking the
  phone for its internet over the same link: fixed, not asked any more on the unlock system,
  nor while a phone is on the Pi's Bluetooth network). Over the Omnibook's USB-C cable:
  `screen /dev/ttyACM0` or `ssh -p 2222 unlock@10.45.0.1`.
- [ ] **A serial terminal from the phone** (Serial USB Terminal app): needs a 3.3 V USB-to-serial
  adapter (CP2102/FTDI/CH340) on the Pi's GPIO pins 6 (GND), 8 (TX), 10 (RX) and plugged into
  the phone, 115200 baud. A phone cabled straight into a USB-A port has no serial port to
  list (round 2: the app's Devices tab was empty, as expected).
- [ ] DisplayLink (round 2): the dock only appeared on USB 140 s after the first start (the
  prompt then came up by itself); on the second it was there at 9 s. A loose or slow link,
  not the Pi; reseat the dock's cable if the screen stays dark past ~40 s.
- [ ] **The phone's plain USB cable (new, round 4):** the Fold5 into a Pi **USB-A** port with a
  USB-C-to-A cable (the Pi's USB-C port is its power input), unlocked, USB debugging on. The
  phone asks "Allow USB debugging?" → Allow. Termux: `ssh -p 2222 unlock@localhost` → the
  password prompt. After the hand-over, unplug and replug (or wait ~5 s): it asks once more (the
  main system's own key; "Always allow" keeps it), then `ssh -p 2222 izelnakri@localhost`.
  (Rounds 3–5: the Pi never saw the phone on USB at all; round 5 used a USB-C cable in a
  BitBox02 C-female-to-A adapter, both phones charged but no data. `journalctl -u
  sos-phone-ssh` lists every USB device the Pi sees: the phone's line there ("USB 1-1.3:
  SAMSUNG …, USB debugging on") means the cable works; nothing there → power-only cable or
  adapter.)
- [ ] **The phone's USB tethering** (optional, any network on the cable): Fold5 → Mobile
  Hotspot and Tethering → USB tethering; the MHS screen shows the Pi's address on it within
  ~10 s → `ssh -p 2222 unlock@<that address>`.
- [ ] Only `unlock` logs in here with a password: `ssh -p 2222 izelnakri@izels-pi4` from the
  hotspot without your key → "Permission denied (publickey)" (round 1 let it in with the
  public password: someone on the hotspot could have become root where the disk password is
  typed). With your key it works, for looking around.
- [ ] Everything from sections 1–12 that you care about, on this system: Wi-Fi joined, Tailscale
  the same node (`tailscale status`: no `izels-pi4-1`), Bluetooth keyboard and headphones,
  `ls ~` has your files.
- [ ] Rollback: `sudo nixos-rebuild boot --flake .#izels-pi4-usb-encrypted` with a broken
  generation is hard to make on purpose; instead `pi4-boot list`, `sudo pi4-boot use <older>`,
  reboot → that generation starts after the password.
- [ ] Updating it later: booted from it, `sudo nixos-rebuild boot --flake
  .#izels-pi4-usb-encrypted` (the main system); from the card, `sudo make pi4-encrypt-update
  DEV=/dev/sda` (both systems, the password once).
- [ ] The card: booted off the USB drive, card back in, `sudo make pi4-encrypt DEV=/dev/mmcblk0
  DISK=sd`; power off, USB drive out, power on → the same prompt, then the system from the card.

### 14. Internet both ways, before and after unlocking (round 8)

Where to read the Pi's side: **before unlocking**, the prompt's third line (on the screen, the
serial console or `ssh -p 2222 unlock@…`): `Online: via …` or `Not online: …`. It's checked
when the prompt starts, so reconnect (or wait for the screen's prompt to come back) after a
change. **After unlocking**: `sos-uplink` lists each way out, tried for real, and whom it's shared
with.

For each of the three below, do it in both phases (power on → prompt; then after unlocking),
with the Pi away from known Wi-Fi (or `nmcli radio wifi off` after unlocking, `on` after):

- [ ] **The phone's internet for the Pi, over USB:** the USB-A-to-C cable in; on the phone,
  **USB tethering** on (its USB notification, or Settings > Network > Hotspot & tethering).
  Prompt: `Online: via a phone over USB`. `sos-uplink`: `a phone over USB (its USB tethering)  online`.
  Nothing at all: `journalctl -u sos-phone-ssh` says what the Pi's USB sees (no line for the
  phone: it isn't presenting itself; with tethering on it must, so then it's the cable).
- [ ] **… over Bluetooth:** on the phone, **Bluetooth tethering** on (the phone is paired already).
  Within ~30 s: `Online: via a phone over Bluetooth`; `sos-tether status` says which phone.
- [ ] **… over Wi-Fi:** the phone's **Wi-Fi hotspot** on. Joined once (after unlocking:
  `sos-wifi`, pick it; it's then also in the unlock system from the next boot on): `Online: via
  Wi-Fi "<the phone's hotspot>"`.
- [ ] **The Pi's internet for the phone** (the Pi on Wi-Fi it knows, `Online: via Wi-Fi …`):
  - hotspot: phone joins `izels-pi4` (`izelnakri`) → a web page loads on the phone;
  - Bluetooth: phone's Bluetooth settings → `izels-pi4` → *Internet access* → a page loads;
  - USB: USB debugging on, the cable in, *Allow* → the Pi installs gnirehtet, *Allow* its VPN
    once → a page loads (`journalctl -u sos-phone-ssh`: "online through the Pi").
  In each: Termux `ssh -p 2222 unlock@10.42.4.1` (hotspot) / `@10.44.0.1` (Bluetooth) /
  `@localhost` (USB) before unlocking; `ssh izelnakri@…` after.
- [ ] **Bluetooth staying up:** joined the Pi's Bluetooth network, the phone stays on it for 5
  minutes (`journalctl -k | grep bnep0` on the Pi: one "entered forwarding", no "unregistering").
  It dropped every 20-60 s in round 7, during the Pi's attempts to reconnect devices that were
  off; those now wait while a phone is on it.

## Reviewing the PR: a map

~18k added lines in 136 files; about a third is generated or vendored (`Cargo.lock`,
`flake.lock`, tuicr patches). Suggested order, each area self-contained:

| Area | Where | Read for |
|---|---|---|
| Flake wiring | `flake.nix` (pi4System, pi4Images, pi4Checks), `Makefile` | one machine, two build paths, one test set |
| Host config | `hosts/izels-pi4/configuration.nix`, `home/pi4.nix`, `home/{colors,notifications,ironbar,git}.nix`, `static/.config/ironbar` | what the Pi runs; what's shared with the omnibook |
| Boot + image | `modules/raspberry-pi/{firmware,rootfs,make-btrfs-fs}.nix`, `modules/build-raspberry-pi-image.nix`, `scripts/pi4-usb-backup.sh` | the boot chain (emulated-boot verified, `scripts/run-pi4.ts`); the USB copy |
| Connectivity | `modules/raspberry-pi/{passwords.nix,remote.nix,usb-access.nix,sos-netd.sh,tailscale-join.nix,sites.nix,vnc.nix}`, `modules/{tailnet-sites,sos-route,sos-share,printing,phone-link,sync}.nix` (+ `.sh`) | hotspot policy, SSH policy, `*.izels-pi4`, route choice (`choose`), audio only over cable/Tailscale |
| Bluetooth | `modules/raspberry-pi/{bt-access,bt-autopair,audio}.nix`, `pkgs/sos-rust/crates/bt-access` | pairing policy (`policy.rs`), agent (`bluez.rs`) |
| Desktop | `modules/raspberry-pi/{desktop-session,boot-menu,gnome,stardust,displaylink,xr-glasses,sos-notify,streaming}.nix`, `pkgs/breezy-desktop.nix`, `hosts/izels-pi4/files/hyprland.lua` | locked-at-boot session, GNOME entry, screens, notifications |
| Dashboard | `pkgs/sos-rust/crates/sos-dashboard`, `modules/raspberry-pi/{mhs-screen,dashboard-web}.nix` | `collect.rs` (data) → `model.rs` → `view.rs` (layout) |
| VITURE | `pkgs/sos-rust/crates/viture-*`, `pkgs/monado-viture`, `pkgs/xr-linux-driver.nix` | head tracking, Monado driver (laptop) |
| Tests | `tests/*.nix`, `pkgs/sos-rust/*-test.nix`, `scripts/run-pi4.ts` | what's covered automatically (above) |
| Omnibook | `users/izelnakri/default.nix`, `hosts/omnibook`, `static/.config/{nvim,lazygit,tuicr}`, `pkgs/cr`, `pkgs/tuicr*.patch` | review tooling (tuicr, neogit, `cr`), shared modules |
| Fairphone | `hosts/fairphone-6-plus`, `modules/fairphone`, `pkgs/fairphone-fp6`, `tests/fp6-boot.nix` | phase 1 built: kernel, boot image, root image (not yet on the phone: INSTALL.md) |
