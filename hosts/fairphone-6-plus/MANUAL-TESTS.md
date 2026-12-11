# Fairphone 6+: manual tests

What only a person with the phone in hand can check. First the automatic part, from the Pi with
the phone on its USB cable:

```sh
make fp6-hwtest     # every part of the hardware: pass / FAIL / known (sos-fp6-check)
```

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
