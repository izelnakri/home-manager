# Fairphone 6+: manual tests

What only a person with the phone in hand can check. First the automatic part, from the Pi with
the phone on its USB cable:

```sh
make fp6-hwtest     # every part of the hardware: pass / FAIL / known (sos-fp6-check)
```

## Round 17 (2026-12-14): calls (VoLTE): sound, echo, speakerphone, a second call, a headset

The automatic part first: `nix build .#checks.aarch64-linux.fp6-call-audio` (a simulated call in
a sandbox, about 4 minutes on the phone: echo removed, no clipping, the voice's level, the
playback gain, the call through the echo canceller, a headset taking the call and giving it
back, earpiece to speakerphone mid-call: the devices remade, the echo re-learnt, the voice's
level kept) and `.#checks.aarch64-linux.fp6-voice` (imsd and oFono in containers).

Without a headset (another phone to call with; a second one for step 6):

1. Call the Fairphone: the screen comes on while it rings (also when locked). Answer.
2. At the ear, about 20 s: the volume buttons through the whole range, each press a step; 100%
   loud enough.
3. Speakerphone: louder, the button highlighted. The Fairphone at the far end of the room, the
   other phone at your ear (not on speaker), talk softly: no repeat of your voice ~0.5 s later.
   Ask the other side: your voice as loud on speakerphone as at the ear (after a second or two)?
4. Speaker off again: back at the earpiece's level.
5. Mute: the other phone hears nothing; unmute.
6. A second call while in one (from a third phone): note what the screen does; the first call
   stays up.
7. Hang up from the other phone: the Fairphone's call screen closes.
8. Call out from the Fairphone, talk, hang up from the Fairphone.

With a Bluetooth headset (paired from the Fairphone's Bluetooth settings):

9. The headset on and connected: a call starts in it, your voice through its microphone.
10. Mid-call, the top panel's sound menu (the arrow by the volume slider): the phone's speakers,
    the call moves to the phone; the headset again, back to it.
11. The headset off mid-call: the call goes on, on the phone.

## Round 15 (2026-12-12): the unlock phase's networks, a dock (DisplayLink), XR

0. **First: restart the phone once** (evdi, the dock's driver, is new: kernel modules come from
   the booted system). Then from the Pi: `make fp6-hwtest` → 0 FAIL in ~25 s, with
   `camera-1/2` ~30/54 fps, `ufs-speed` HS_GEAR4 x2 ≥ 800 MB/s, `wifi-board` (the phone's own
   Wi-Fi calibration), `wifi-link` Moris_5GHz at 5220 MHz, `net-speed`, `dock` pass. On the phone,
   `sudo sos-fp6-check --quick` takes ~7 s.
   - Wi-Fi after the restart: it joins **Moris_5GHz** by itself (priority over 2.4 GHz); the
     top bar shows full bars where it showed one or two.
   - What's still "known" and how each gets built: `ROADMAP.md`.
1. **Unlock phase, before the password** (the phone at its prompt, unplugged from the Pi):
   - Wi-Fi: join `izels-fp6-plus` (password izelnakri) from the Android phone → a website opens,
     and Termux `ssh -p 2222 unlock@izels-fp6-plus` shows the prompt.
   - Bluetooth: pair the Android phone with izels-fp6-plus (Settings → Bluetooth), turn on
     Bluetooth tethering → a website, and `ssh -p 2222 unlock@izels-fp6-plus` again.
   - The password over SSH → the menu → the default (UFS) starts with no restart.
2. **Dock** (the Acasis DS0602, USB-C from the phone; screen on its HDMI, keyboard + mouse on
   its USB): the phone keeps its screen on and doesn't sleep while docked
   (`systemd-inhibit --list` shows sos-dock). Phosh on the HDMI screen too: not tried yet (its
   compositor with a second GPU); if it stays on the phone only, use Hyprland below.
   - `sos-session hyprland` (over SSH, or a terminal) → the Pi's Hyprland on the HDMI screen and
     the phone's: its top bar, SUPER+Return a terminal (herdr), your keys. `sos-session phosh` back.
   - DisplayLink's manager runs locked down: `systemctl show dlm -p DynamicUser,IPAddressDeny`
     → yes / any; `ps -o user= -C DisplayLinkManager` → not root.
   - Unplug: Phosh/Hyprland keep the phone's own screen; plugged in again, the HDMI screen
     comes back by itself.
3. **XR glasses** (VITURE, through the dock's HDMI and VITURE's HDMI adapter, its USB-A plug in
   the dock): in the dock's Hyprland they come up as a screen (a notification says so),
   SUPER+G: head moves the mouse, SUPER+SHIFT+G stops it.
   - `xr-stardust`: Stardust XR in the glasses (Monado on the phone's GPU); `xr-stardust --flat`
     in a window on the HDMI screen.
4. **Display modes**: on the dock's screen, `hyprctl monitors` shows its sharpest ~60 Hz mode
   (on USB 3: up to 4K60); a 1080p screen that can do 120 Hz gets it.
5. **The phone as the dev machine** (set up 2026-12-12): `~/.config/home-manager` is a clone of
   this branch, and it rebuilds itself: `sudo nixos-rebuild switch --flake
   ~/.config/home-manager#fairphone-6-plus` (its own build took 134 s and came out identical to
   the deployed system). Your `~/.ssh` and `~/.gnupg` were copied from the Pi unread: `gpg
   --list-secret-keys` shows your key; `ssh -T git@github.com` asks for the key's passphrase as
   on the Pi. A deeper history when needed: `git fetch --unshallow`.
6. **Your machines by name, on the fastest link** (`sos-route`, as on the Pi and the laptop): on
   the phone, `sos-route` lists `izels-pi4` (with the cable to the Pi: `usb-phone 172.16.42.2`,
   ~3 ms) and `omnibook`; `mosh izels-pi4` goes that way. On the laptop, after its next rebuild:
   `mosh izels-fp6-plus` takes the phone's cable (172.16.42.1) when plugged in, else Wi-Fi.
7. **The phone's screen from the laptop** (VNC, localhost only, through SSH): `ssh -L
   5900:127.0.0.1:5900 izels-fp6-plus`, then a VNC viewer (Remmina, TigerVNC) at `localhost:5900`.
   Wake the phone's screen first (it blanks when locked). Touch arrives as mouse clicks and the
   laptop's keyboard types into the phone. There's no mouse pointer on the phone's screen.
8. **Daily use from the card is optional:** each start defaults to UFS (internal); the card's
   system is the menu's entry under the 10 UFS ones (`/microSD` searches it).
9. **The unlock screen's keyboard** (2026-12-13): restart; at the password prompt the keys fill the
   screen's width edge to edge (a few pixels either side), each letter exactly in the middle of its
   key, the rows lined up as a grid, square corners; the text larger than before (font 35: 39
   columns). Type the password, check it with "show", unlock. The boot menu before it: its cards
   and buttons span the width too.
10. **Sensors** (2026-12-13): after unlocking, turn the phone sideways in Phosh: the screen rotates
   (auto-rotate on in the quick settings); cover the top of the screen during a call: it goes dark
   (proximity); the brightness follows the room with automatic brightness on. In a terminal:
   `ssccli --sensor=accelerometer --timeout=5` prints X/Y/Z (Z about 9.8 lying flat), and
   `sudo sos-fp6-check | grep sensors` says pass.
11. **The speakers** (2026-12-13): after unlocking, Phosh's quick settings show "Internal stereo
   speakers (2x AW88261)" as the output; play music or a video (Firefox, or
   `pw-play /run/current-system/sw/share/sounds/freedesktop/stereo/bell.oga`): it comes from both
   speakers; the volume keys change it. `sudo sos-fp6-check | grep audio` says pass ("UCM:
   Mic,Speaker"). The microphone: the input is "Microphone (echo and noise cancelled)";
   `pw-record /tmp/me.wav`, talk for ~10 s holding the phone like a call, then from arm's length,
   Ctrl+C, `pw-play /tmp/me.wav`: both clear, no distortion when close, the far part a bit
   quieter, little room noise between words. With music playing aloud, record again: the music
   is mostly gone from the recording (echo cancellation). No calls over the mobile network yet
   (earpiece and modem audio are next).
12. **Phosh survives a failed app** (2026-12-13): start an app that can't start (e.g. run
   `gtk-launch` on a broken .desktop, or tap an app and kill it at once with `pkill -f <name>`
   before its window shows), wait for "failed to start", then swipe up from the bottom a few
   times: the overview opens, no restart of the session (`coredumpctl list | grep phosh` has
   nothing new).
13. **Suspend** (2026-12-13): unplugged, press the power button and leave it 10 min; it wakes on
   the power button, Wi-Fi back within seconds. `journalctl -k | grep "PM: suspend"` shows
   "entry (s2idle)" and an exit 10 min later (`-o short-precise`), not seconds.
   **USB after the power fix:** unplugged, `cat /sys/devices/platform/soc@0/a600000.usb/power/runtime_status`
   says suspended; plug the Pi's cable in: within ~10 s `ssh izelnakri@172.16.42.1` works (the
   gadget comes back), and at the unlock screen after a restart with the cable in, port 2222.
14. **Heat** (2026-12-13): during something heavy (a build: `nixos-rebuild build`), the phone gets
   warm but `journalctl -u sos-fp6-thermal` shows the fast cores stepping down from 85 °C (2.2,
   1.8, 1.4 GHz) and back below 75 °C; `cat /sys/class/thermal/thermal_zone*/temp` stays under
   ~90000. In everyday use it never acts (`scaling_max_freq` of policy7 stays 2707200).

## Round 13b (2026-12-11): encrypted storage, gestures, the dashboard

1. **The unlock prompt** at power-on: unl0kr's keyboard on the screen. Type the disk password
   (the Pi's), then the check mark. Phosh's lock screen follows (`testing`).
2. **Swipes**, two fingers across the screen:
   - right to left from Phosh: the dashboard (the Pi's MHS-screen one: clock, CPU, memory, disk,
     Wi-Fi, Bluetooth, battery). Left to right from it: back to Phosh.
   - left to right from Phosh: Waydroid (it starts, if it isn't running). Right to left from it:
     back to Phosh.
   - one-finger swipes stay Phosh's (the app drawer, the top menu).
3. **Storage:** `ls ~/Storage ~/Backups/home`. The next morning, a new `YYYY-MM-DD_Day_0300` folder
   is there. `sos-backup` takes one now; `sos-backup --list` shows them all.
4. **Two systems:** `sos-boot` says which one runs. `sos-boot sd && systemctl reboot` starts the
   card's; `sos-boot ufs` returns. Each asks for the password.
5. **Suspend:** a short press of power (blank screen), wait a few minutes, press again. The modem
   still shows in `mmcli -L` and Wi-Fi reconnects.

If the phone doesn't start after the move: hold Volume Down + Power (the bootloader), then from the
Pi `fastboot flash boot_a ~/Backups/fairphone-6/nixos/image-system-boot.img` starts the card system
as before.

## Round 13 (2026-12-11): the first daily-driver round

`make fp6-hwtest` on the phone at 04:50, after a reboot into this generation: **0 FAIL**.
display, GPU (Adreno 810, hardware), touch, Wi-Fi (2.4 GHz; 5 GHz: 1 network seen, "now-works"),
Bluetooth, the modem and SIM, cameras (front + wide), flashlight, battery, charging, vibration,
storage, USB, thermal, Phosh, Waydroid (its Google-apps image already fetched). Known (upstream):
audio, the main camera, sensors, GPS, NFC. **Yours: the SIM's PIN** (below).

**First: the SIM's PIN** (it asks; 3 tries): Phosh shows a PIN prompt, or over SSH:
`mmcli -i any --pin=<PIN>`. Then `mmcli -m any` shows your operator and signal.

**Screen, keyboard, buttons**
- [ ] The lock screen: tap the keyboard button, type `testing`, it unlocks. (The keyboard used to
      do nothing: Stevia crashed 48 times; now Stevia matches Phosh's version.)
- [ ] The power button: a press blanks the screen, another wakes it. Holding it offers power off.
- [ ] Rotate the phone: the screen follows (or note it doesn't: sensors are "known" upstream).

**Network**
- [ ] Settings › Wi-Fi: your 2.4 GHz network joins (5 GHz ones don't show yet: known upstream).
- [ ] `sudo tailscale up --hostname=izels-fp6-plus`, open its link; then from the Pi:
      `mosh izelnakri@izels-fp6-plus`.
- [ ] From the Pi on the same Wi-Fi: `ping izels-fp6-plus.local`.

**Phone**
- [ ] With the SIM in: `mmcli -m any` shows the SIM, your operator, signal.
- [ ] The IMEI: `systemctl status sos-fp6-imei` says "SIM slot 1: written", and `mmcli -m any`
      has an `imei` line (check it's there; don't copy the number anywhere).
- [ ] Enter the SIM PIN when Phosh asks: `mmcli -m any` goes to "registered", an operator name.
- [ ] `systemctl status sos-fp6-carrier`: "SIM operator …: profile …", "already active" (or
      "activating it"), "network types: allowed: 2g, 3g, 4g, 5g", "bands: all 44 on".
- [ ] VoLTE: `qmicli -p -d qrtr://0 --imsa-bind=0 --client-no-release-cid`, then with that CID
      `--imsa-get-ims-registration-status`: "registered"; `--imsa-get-ims-services-status`: voice
      and SMS "available".
- [ ] Send an SMS from Chats to another phone; it arrives. Reply; it shows in Chats.
- [ ] Call another phone from Calls: it rings, answer, then hang up from either side. Call audio
      (earpiece, microphone) isn't routed yet: note what each side hears.
- [ ] Call the phone: Phosh rings and shows the call; answer, hang up.
- [ ] Settings › Mobile Network: data on, Wi-Fi off, a web page loads in Web.
- [ ] Chatty: send an SMS to yourself, receive one. (`mmcli -m any --messaging-list-sms` too.)
- [ ] Calls: a call connects (no sound yet: the speaker and mics are "known" upstream; note if it
      rings at all).

**Android (Waydroid)**
- [ ] `journalctl -u sos-waydroid-init` says it fetched the image (once online: ~1 GB).
- [ ] `sos-waydroid-gapps-id`, register the ID, wait, `waydroid session stop`; the Play Store signs
      in and installs an app (Element X, for Matrix's extras).
- [ ] Copy text in Web, paste it in an Android app, and back.

**Apps**
- [ ] Camera (Snapshot): the front camera shows a picture.
- [ ] Fractal: sign in to Matrix (your private chats here; Chatty's Matrix uses the old olm).
- [ ] Maps, Weather, Clocks open and fit the screen.

**Docked**
- [ ] `sos-session hyprland` with a USB-C dock (screen + keyboard): Hyprland comes up;
      `sos-session phosh` brings the phone back.

Report back: what failed, and anything `make fp6-hwtest` marked FAIL or now-works.
