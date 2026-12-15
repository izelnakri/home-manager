# Fairphone 6+: manual tests

What only a person with the phone in hand can check. First the automatic part, from the Pi with
the phone on its USB cable:

```sh
make fp6-hwtest     # every part of the hardware: pass / FAIL / known (sos-fp6-check)
```

## Round 19 (2026-12-14 evening): texts, mobile data around sleep, Claude Code on the phone

- **Texts, free:** `sudo sos-fp6-check` has five sms-* rows that send nothing: the network
  carries SMS (LTE CS+PS), the modem stores and announces every class, ModemManager has room,
  Chats listens, imsd's SMS over IMS is off (Chats reads ModemManager only). All pass.
- **Texts, end to end (one SMS, the plan's price):** `sudo sos-fp6-check --sms` texts the
  phone's own number and waits for it to come back (20:32: back in 1 s, in Chats). Run it after
  a modem, ModemManager or Chats change, not every time.
- **Sleep logic, fast:** `nix build .#checks.aarch64-linux.fp6-quiet-wake` (seconds, no phone):
  which wakes are quiet, back to sleep or not, the call guard. After a sleep, the power key:
  mobile data and Bluetooth back within ~10 s (`journalctl -t sos-fp6-sleep`).
- **Texts while asleep, quiet wakes:** `sudo sos-fp6-check --sms-sleep` (one SMS, ~9 min, the
  phone sleeps twice): a texts-check wake goes back to sleep with the screen off and mobile data
  paused; a text sent as the phone falls asleep is in Chats within 3 min. `journalctl -t
  sos-fp6-sleep` shows every wake's sources ("woke by: ...") and "quiet wake: back to sleep".
- **Calls without VoLTE:** `sudo sos-fp6-check` row call-guard passes: VoLTE registered, or the
  modem 4G/5G only (the default with imsd: then no call comes without VoLTE, and the phone isn't
  held awake for nothing; the "Calls unavailable" notice says so), or the phone held awake.
  Tested 2026-12-15: imsd stopped on 4G/5G only, 130 s: no hold. Where 2G/3G is allowed
  (SOS_VOICE=modem): stop imsd, wait 2 min (`journalctl -t sos-fp6-call-guard`: "staying
  awake"), lock, call from another phone: it rings (with no sound: MANUAL-TESTS round 17's note).
- **The screen stays dark at a timer's wake, lights for a text or a call:** lock the phone on
  battery, wait for the 3-min mark: no light; a text from another phone lights it (Phosh
  wakeup-screen-categories).
- **After a reboot, with the SIM PIN:** type the PIN at Phosh's prompt; within a minute mobile
  data is up without touching it (`journalctl -u sos-fp6-data-after-unlock`: "connecting" or "up"),
  and Chats runs in the background (`systemctl --user is-active sm.puri.Chatty-daemon`).
  `sudo sos-fp6-check`: mobile-data and sms-app pass. (2026-12-14: both failed after a reboot.)
- **Bluetooth through sleeps:** `sudo sos-fp6-check --suspend` a few times with Bluetooth on:
  bt-kept passes (2026-12-15: 5 of 5, no chip crash in the kernel log).
- **A text from abroad:** send a plain one (no link: Turkish operators drop texts from abroad
  with a link since 2026-04, BTK) from a non-Turkish number. If it doesn't arrive while `--sms`
  passes, it isn't the phone: the line or the network (2026-12-14: Vodafone TR said
  "delivered" to the sender for nine texts from a Dutch number, none came; ROADMAP).
- **Claude Code on the phone:** once, in a terminal: `claude`, then `/login`. From then
  `claude-remote-control` (a user service) keeps the phone in claude.ai/code and the Claude app
  as "izels-fp6-plus": start a session there and it runs on the phone, in
  ~/.config/home-manager. `systemctl --user status claude-remote-control` says "Connected".

## Round 18 (for 2026-12-15, before the flight): calls again, a Bluetooth headset, roaming

What changed since round 17 (round 17's results: the earpiece good; the speakerphone rough at
voice onsets; the JBL headset never took the call; a second call got "busy"):

- **The speakerphone's roughness:** imsd-media's playback gain (PLAY_GAIN 1.8) clipped loud
  syllables hard. Now through a smooth look-ahead peak limiter (5 ms, at -3 dBFS, leaving the
  amplifier's own processing headroom). Measured in `checks.fp6-call-audio` by comparing the
  played call with the same call at unity gain: at the phone's settings the difference is
  32 dB under the voice; a 4x louder far end clips 0.0 % of samples (the old hard clip: 1.4 %,
  10 dB worse distortion: the scene's check of itself).
- **The Bluetooth headset:** WirePlumber keeps the speaker the call last used as the default,
  so a headset connecting later never became the default (the speaker button's toggle moved the
  call to it for a moment only). Now `sos-fp6-headset-route` (a user service) makes a Bluetooth
  or USB headset the default speaker and microphone the moment it connects; when it goes, the
  call falls back to the phone. In `checks.fp6-call-audio`: a headset that connects mid-call
  takes the call and gives it back (and without the router the call stays on the phone: the
  check of the check).
- **A dead call after a profile change:** imsd-media starts its PipeWire helpers again when the
  session manager ends them (the round 17 silent call).
- **Unreachable after a call moved to 2G:** the modem is 4G/5G only with imsd.
- **"Calls unavailable" notice:** if VoLTE stays unregistered for 3 minutes while the phone has
  a network, a lasting notification says so (calls can't reach the phone; SMS and data still
  work), and "Calls available again" replaces it. Abroad it says "(roaming)" and suggests
  another network (Settings > Mobile Network > Network).
- **Roaming:** the IMS connection (calls and SMS) is asked for with roaming allowed (checked on
  the modem), independent of the data-roaming switch.
- **The clock follows the country** (`sos-fp6-timezone`): the time zone from the mobile
  network's country code, offline (with data roaming off, GNOME's automatic time zone can't
  locate the phone): Spain -> Europe/Madrid (the Canaries kept if set there), back home ->
  Europe/Istanbul. Countries with many zones (the US, Russia...) are left to Settings, Date &
  Time; the journal says so. `checks.fp6-timezone` (seconds).
- **Reachable again 4 s after imsd restarts** (was 64 s: its old connection's TIME_WAIT refused
  the resume; the watchdog restarts it when the network changes). Check: `sudo systemctl restart
  imsd`, then `journalctl -u imsd -n 5`: "REGISTERED" within ~5 s, no "connect failed".
- **The modem never stays lost** (`sos-fp6-modem-guard`): after suspend cycles on 2026-12-14
  ModemManager lost the running modem (a failed re-probe after a resume) and callers heard
  "busy" for 10 minutes. Now, after 1 minute without a modem while the modem runs, ModemManager
  is restarted (once per 5 minutes at most) and imsd started again. `checks.fp6-modem-guard`
  (seconds). Check: `journalctl -u sos-fp6-modem-guard` after a day: either nothing, or
  "restarting ModemManager" followed by "the modem is back".
- **Calls reach a sleeping phone at all** (2026-12-14: a suspended phone answered "busy"): three
  things took calls down at every suspend, all fixed: ModemManager removed the modem when the
  phone slept (and aborted doing it: `--test-no-suspend-resume` now); NetworkManager took the
  modem device down, which removed the shared data link and the IMS bearer on it (patched: it
  leaves modems up at suspend, as Wake-on-LAN devices); and NetworkManager's disconnect of
  mobile data disconnected every bearer, the IMS one too (patched: only its own; this also kept
  calls up when data is switched off or hits its limit). Check: `sudo sos-fp6-check --suspend`
  (30 s, all pass), and `checks.fp6-calls-survive-suspend` for the config.
- **The phone stays asleep** (`asleep` in `sos-fp6-check --suspend`): with mobile data up through
  a suspend, its traffic woke the phone within 1-6 s every time (the same IPA interrupt calls
  use: bisected by turning each device's wake off). The sleep hook now pauses mobile data for the
  sleep and keeps the IMS connection; `journalctl -t sos-fp6-sleep` shows "paused" / "back".
  Unplugged, screen off, a few minutes: `journalctl -k | grep "PM: suspend"` should show long
  sleeps; a call still rings it.
- **Mobile data off and on keeps calls** (NetworkManager patches): Settings > Mobile Network,
  data off: `ip -br link | grep qmapmux` keeps only the IMS interface, `journalctl -u imsd` shows
  no new SIGTERM; data on: it reconnects within seconds (before: it stayed in "prepare", or took
  the IMS PDN with it). The cellular switch itself turns the radio off: calls too, as expected.
- **A call rings a sleeping phone** (`sos-fp6-call-wake`, a sleep hook): in suspend the CPU
  cluster took its deepest state, where only the PDC's interrupts wake it, and the modem's aren't
  routed to it: calls waited for the next alarm. During a suspend the CPUs' deepest idle state is
  now disabled, so the cluster stays wakeable. Check: screen off, wait 2 minutes (suspended),
  call the Fairphone: it rings within a few seconds. If not, `journalctl -b | grep -i suspend`.
  (Costs some battery in suspend: compare `sos-fp6-check`'s battery over a night.)
- **Bluetooth after a hang:** bt-keepalive restarts a hung chip through rfkill (reloading its
  driver crashed this kernel on 2026-12-14 and left Bluetooth dead until a reboot).
- **`sos-fp6-check`** has new rows: `modem-bands` (all supported bands on), `modem-modes`
  (4G + 5G), `volte` (imsd registered), `modem-guard`, `tcp` (BBR: the next kernel), `call-wake`;
  `mobile-speed` wants ≥ 20 Mbit/s on 5G and ≥ 5 on 4G with a fair signal. A `sim-pin2`
  request no longer hides the network rows.

Still not there (see ROADMAP.md, "Calls: next"): a second call while in one gets "busy"
(imsd handles one call at a time; call waiting, hold and swap are the next imsd work, then
conference calls); 2G/3G calls have no sound (the reason below).

Steps (round 17's steps 1-8b, then):

12. **The JBL headset:** connect it before a call: a call starts in it (check `journalctl
    --user -u sos-fp6-headset-route`: "headset: bluez_output... -> the default speaker and
    microphone"). Connect it mid-call (call first, then switch the JBL on): the call moves to it
    within 2 s. Switch it off mid-call: back on the phone.
13. **Speakerphone at loud speech:** ask the other side to speak loudly and close to their
    phone: no crackle at their voice's onsets, at any volume step.
14. **In Madrid:** after landing, the phone on: within a few minutes the top bar shows the
    Spanish network with the roaming mark, and the clock shows Madrid's time, 2 hours behind
    Istanbul's in December (`journalctl -u sos-fp6-timezone`: "time zone Europe/Madrid: the
    network is in ES"). Call the Fairphone from another phone: it rings.
    If "Calls unavailable" appears and stays: Settings > Mobile Network > Network: choose
    another operator (Movistar, Orange, Vodafone, Digi), wait 2-3 minutes. SMS works either way.
    Mobile data abroad: off by default (Settings > Mobile Network > Data Roaming, or
    `nmcli connection modify mobile gsm.home-only no`); check your plan's roaming prices first.

### Calls on 2G/3G: why there is no sound, and what it would take

A VoLTE call's voice is IP packets: imsd receives them over the modem's data connection and
plays them through PipeWire, so it works wherever the phone has 4G/5G and the operator offers
VoLTE (in roaming: VoLTE roaming between the two operators). A 2G/3G (circuit-switched) call's
voice never leaves the modem as data: the modem hands it to the audio DSP, which needs a voice
path set up in the DSP's graph. On this chip (QCM6490, AudioReach) mainline Linux has no such
path: the older q6voice driver (being upstreamed by postmarketOS in 2026) works only on the
pre-AudioReach chips, and nobody has published an AudioReach voice graph. Making one means
reverse-engineering the vendor's voice topology and the modem's voice-session messages, with
the risk of crashing the audio DSP (which we never restart): months, not days. So the phone
stays off 2G/3G with imsd: a call there would ring with no sound. The cost: where an operator
has no VoLTE (or no VoLTE roaming agreement with the home operator), calls don't reach the
phone; the notice above says so, and another operator usually fixes it. In Spain, VoLTE
roaming partners listed in mid-2026 included Movistar (Telefónica) and Orange.

## Round 17 (2026-12-14): calls (VoLTE): sound, echo, speakerphone, a second call, a headset

The automatic part first: `nix build .#checks.aarch64-linux.fp6-call-audio` (a simulated call in
a sandbox, about 4 minutes on the phone: echo removed, no clipping, the voice's level, the
playback gain, the call through the echo canceller, a headset taking the call and giving it
back, earpiece to speakerphone mid-call: the devices remade, the echo re-learnt, the voice's
level kept, a call answered while the card's devices are remade: its audio both ways) and
`.#checks.aarch64-linux.fp6-voice` (imsd and oFono in containers: imsd restarted with
ModemManager and by its watchdog) and `.#checks.aarch64-linux.fp6-call-wake` (the screen on for
every incoming call, and for one on the modem's own line, with a notification).

The first try (2026-12-14, 06:00): steps 1 and 2 passed (2: an echo for the first seconds, then
gone; the volume's steps uneven, its top could be louder). The next call, answered right after,
had no sound either way: the card's devices were being remade when imsd-media started its
PipeWire helpers, the session manager ended them, and imsd-media never started them again
(fixed: it does now, the sandbox's scene above). Then the network moved the phone off 4G/LTE
mid-call (to 2G: SRVCC): the hang-up never reached it, and the next call found the phone
unreachable for the ~70 s VoLTE took to come back (fixed: with imsd, 4G/5G only: no 2G/3G, where
a call has no sound on this phone). Each call's sound is recorded on the phone while testing
(`~/.cache/calls7`).

Without a headset (another phone to call with; a second one for step 6):

1. Call the Fairphone: the screen comes on while it rings (asleep, locked, unlocked). Answer.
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
8. Call out from the Fairphone, talk, hang up from the Fairphone: the other phone's call ends.
8b. Two calls back to back (call again within 5 s of hanging up, answer at once): sound both ways
    from the first second.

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
