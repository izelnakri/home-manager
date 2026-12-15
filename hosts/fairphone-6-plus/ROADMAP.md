# Fairphone 6+: what's missing, and how each gets built

The goal: a phone with no "known" rows left in `make fp6-hwtest`. Each feature below is one of
those rows (`modules/fairphone/hwcheck.nix`). It's done when its row says **pass**, so the check
that proves a feature works is written before the work starts. Ordered by what it gives a daily
driver per hour of work.

State on 2026-12-12 (round 15): 0 FAIL. Working: display, touch, GPU (OpenGL ES + Vulkan 1.4),
CPU at full clocks, UFS (Gear 4, 1.2 GB/s), microSD, Wi-Fi 2.4 + 5 GHz with the phone's own
calibration (585 Mbit/s link), Bluetooth (LDAC/aptX/AAC/LC3, 16 devices seen), modem (DSP and
ModemManager; no SIM yet), the front and wide cameras (30/54 fps), flashlight, battery and
charging, vibration, USB (gadget and host, DisplayLink dock), Phosh, Hyprland, Waydroid with
sound.

## The development loop (fast and safe)

1. **Acceptance first.** Add or tighten the feature's row in `hwcheck.nix` (`known` → `expect`).
   `sos-fp6-check --quick` takes ~7 s; the full run, with measurements, takes ~25 s.
2. **Userspace work** (configs, daemons, UCM, Waydroid): `make fp6-deploy`, then the row. A
   `nixos-rebuild switch` takes minutes, with nothing flashed. Pure logic also gets a flake check
   (example: `checks.ath11k-board-add`, seconds).
3. **Kernel work** (drivers, device tree): build with ccache, where a retry recompiles only what
   changed. Then **boot it from RAM without flashing**: the phone's kernel has kexec
   (`CONFIG_KEXEC=y`):
   `kexec -l Image --initrd=initrd --dtb=fp6.dtb --reuse-cmdline && systemctl kexec`.
   A normal restart returns to the installed kernel, so a bad kernel costs one restart.
   *First task:* prove that kexec brings back the remoteprocs (modem, Wi-Fi, ADSP) on this SoC.
   If it doesn't, fall back to the existing guarded `boot_a` flash (the unlock system can always
   recover).
4. **Where to build.** On the Pi until the move; after it, on the phone itself (8 cores; a kernel
   rebuild with a warm ccache takes minutes). Never on the Pi without the thermal brake
   (`modules/raspberry-pi/thermal.nix`).
5. **Upstream first.** Each feature tracks the Fairphone 6 (`milos`) series on linux-arm-msm and
   pmaports `device/testing/*fairphone-fp6*`. Patches are carried in `pkgs/fairphone-fp6/kernel.nix`
   until they land, and dropped when the kernel catches up. The check's `now-works` says when.

## Features, in order

| # | Feature (check row) | Today | What it takes | Estimate |
|---|---|---|---|---|
| 1 | **Calls, SMS, mobile data** (`sim`, `network`, `mobile-data`, `mobile-speed`) | modem up; no SIM | Insert a SIM; the PIN once (never retried: 3 tries lock it). Then voice: VoLTE/IMS isn't in mainline ModemManager. Where 2G/3G voice is gone, calls need the IMS work (pmOS/`ims` efforts) | SIM: 15 min. VoLTE: research 2–4 h, then upstream-dependent |
| 2 | **Speaker, microphones, earpiece** (`audio`) | **Speakers and the handset microphone work** (2026-12-13). The microphone: Jorijn's WCD9378 codec driver (v2, in review; branch `mic` of `forgejo.catcrafts.net/Catcrafts/milos-linux`, 12 commits + 2 fixes as `pkgs/fairphone-fp6/patches/audio`), tuned with a voice near and far: held like a call it averages ~-29 dBFS raw, peaks under -8 (ADC1 +24 dB, TX_DEC0 +5 dB; +10 dB more clipped). PipeWire's WebRTC echo cancellation, noise suppression and gain control are the default microphone and speakers (Android does it on the ADSP, which mainline can't): -24 dBFS near, -36 at arm's length, the floor between words -66/-76. The speakers, `modules/fairphone/audio.nix`): the kernel already describes the card and both AW88261 amplifiers; only the AudioReach topology was missing (the card asked for `qcom/milos/MILOS-Fairphone-Gen6-tplg.bin` and stayed unbound). Built from Jorijn van der Graaf's fp6 branch (the newest anywhere: upstream linux-msm, alsa-ucm-conf and linux-firmware have no Fairphone 6 files yet; Luca Weiss's fp6 branch has the speaker-only version of the same), with his UCM profile. In both systems (the card is made in the unlock one). `audio` row: expected | The earpiece, headphones and call audio (not done anywhere yet). Switch to upstream's files as they land | 2-3 days |
| 3 | **Main camera, Sony IMX896** (`camera-main`) | 2 of 3 cameras | IMX896 sensor driver + CAMSS on milos (needs a newer kernel); libcamera tuning files for all three (today: no `ov13b10.yaml`/`s5kkd1.yaml`, so colors and exposure are uncalibrated) | driver: upstream-dependent; tuning: 0.5 day |
| 4 | **Sensors**: rotation, light, proximity, compass (`sensors`, `compass`) | **Works** (2026-12-13, `modules/fairphone/sensors.nix`; the compass through geoclue, `compass` row: a live heading): hexagonrpcd serves the firmware's hexagonfs with the phone's own registry (read-only from `persist`) in *both* systems (the ADSP boots in the unlock system); the blocker was the hub's registry write, refused by hexagonrpcd 0.5.0 (linux-msm/hexagonrpc#19); Luca Weiss's branch (PR #21, work in progress, pinned) answers it without writing anything. `ssccli --sensor=accelerometer` streams (Z 9.8 m/s² lying flat); iio-sensor-proxy has the accelerometer, light and proximity, once the fastrpc device carries `IIO_SENSOR_PROXY_TYPE`. `sensors` row: expected | Left: back to a hexagonrpc release once PR #21 lands; the compass (`ssc-compass`, the magnetometer is in the hub's list); `oemconfig.so` (the hub asks for it; works without). Never restart the ADSP: it also runs USB-C and charging, and doing so hung the phone (2026-12-12) | done |
| 5 | **Waydroid on the GPU** (`waydroid-gpu`) | software (SwiftShader) | Waydroid's image has Mesa 26.0.8, too old for the Adreno 810 (support arrived in 26.2). Build Mesa ≥ 26.2 for Android (bionic, NDK cross-build) and put it in Waydroid's overlay (`/var/lib/waydroid/overlay/vendor`), then set `ro.hardware.egl=mesa`, `gralloc=gbm`. A Nix derivation, built off the Pi | 1 day |
| 6 | **GPS** (`gps`) | modem offers gps-raw/nmea + A-GPS; enabling it fails without a SIM (2026-12-12: ModemManager leaves a sim-missing modem failed → "QMI protocol error: Couldn't enable location") | With the SIM: `mmcli -m any --location-enable-gps-nmea`, then geoclue's modem source (`services.geoclue2`) for apps. Still failing: QMI LOC directly (`qmicli --loc-start`), bypassing ModemManager. 2026-12-14, with the SIM: the engine was locked for phone-started sessions (`--loc-get-engine-lock`: `mi`, Android's "location off"); unlocked (`--loc-set-engine-lock=none`), the start still answers GeneralError, in ModemManager and in qmicli alike. Next: what Android's location HAL sends first (a master-client registration, QMI LOC 0x00A2-ish, not in libqmi?): trace it on Android (Fairphone's factory image, a spare) or find it in the Qualcomm loc HAL sources. Meanwhile geoclue: cell + Wi-Fi (beacondb). Test outdoors: a fix within 2 min | 0.5–1 day |
| 7 | **Wi-Fi 6 GHz, calibration upstream** (`wifi-board`) | 5 GHz fixed (round 15) | Send the `Fairphone_Gen_6` board entry to ath11k-firmware/linux-firmware (as Luma's PR describes), then drop `wifi-board.nix` | 1 h + review time |
| 8 | **NFC** (`nfc`) | none | Identify the controller from the stock DT, enable its mainline driver (nxp-nci / st-nci) in the DT, then neard. Payments aren't possible (no secure element access) | 0.5–1 day |
| 9 | **Fingerprint** | none | A proprietary sensor behind TrustZone: no mainline path. Unlock: the password, or later a Bluetooth/NFC token | not planned |
| 10 | **Battery life** (suspend) | **Suspend sleeps, ~53 mA; the SoC's deepest state not yet** (2026-12-13). Fuel-gauge charge counter, no USB, screen off: (1) the kernel's default "deep" came straight back (CPUs off and on within 1 ms), so idle suspends left the phone awake: now s2idle (`MemorySleepMode`), 93 mA, wakes on its alarm, the modem and IPA are wake sources (calls/SMS can wake it; not tried without a SIM). (2) The USB controller never powered down (DWC3 leaves runtime PM to userspace; the always-bound gadget; UCSI keeps the role "device" after an unplug) and held the CX rail at 256: the gadget is now bound only while a Type-C partner is plugged in (`usb-net.nix`), 79 → **53 mA**. CX's kernel votes are then 0, but CXSD/AOSD still count 0 (`/sys/kernel/debug/qcom_stats`): the remaining hold is outside the kernel's power domains — the remote processors' (modem, Wi-Fi, sensors, CDSP) own votes to AOSS/RPMh, or firmware. A phone that reaches CXSD sleeps at 5-15 mA | Find the remaining CX hold: suspend with the Wi-Fi and CDSP remote processors stopped one at a time (never the ADSP's), reading cxsd; the AOSS QMP debug messages; compare with Luca Weiss's milos tree and postmarketOS' FP6 notes. Then a check (`sos-fp6-check --suspend`: 60 s, cxsd, mA) | 1-2 days |
| 11 | **Phosh crash on a swipe** | **Fixed** (2026-12-13, `pkgs/fairphone-fp6/patches/phosh`): Phosh 0.54.0 segfaulted in `gtk_widget_grab_focus` ← `phosh_overview_refresh` ← `on_drag_state_changed`, twice (2026-12-11, -13), the whole session with it. The overview forgot its pointer to the focused app's card when a window closed, but not when an app failed to start or never showed a window; the next swipe up focused the freed card. Cleared there too; the refresh skips a card no longer shown | Send the patch upstream (gitlab.gnome.org/World/Phosh/phosh); drop it once a release has it | done |
| 12 | **Mobile network** (`modem`) | **Works** (2026-12-13): registered on Vodafone TR over 5G NR, mobile data on IPv4 and IPv6, a page in 0.2 s, 25 MB at ~56 Mbit/s (44 % signal). Three fixes: (1) the IMEI: `sos-fp6-imei` writes the phone's own IMEIs from `traceability` (tctd's offsets 0x24, 0x263) into the modem at every boot, as Android's `tctd` does (Fairphone's QMI service 0x2ff, message 0x30, NV item 550 per slot); (2) the refusals stored from the weeks without an IMEI ("roaming not allowed in this area" on every network type, even with the IMEI right) cleared only with a power-off and the SIM taken out and put back; (3) ModemManager 1.24.2 crashed (SIGSEGV) as each data connection started: a use-after-free in `mm-netlink.c`, patched (`modemmanager-netlink-uaf.patch`, the daemon only). (Was: "Blocked: the IMEI is missing", blamed on the factory script erasing `modemst1/2`; then blamed on Turkey's IMEI rule: wrong too, the phone is in its registration grace period.) (4) The carrier profile (`sos-fp6-carrier`, `fp6-carriers.conf`): the modem held none of its ~160 MCFG profiles; now the SIM's operator picks one (74 operators; ROW otherwise): Vodafone TR's Turkey-VoLTE: **IMS registered, VoLTE voice and SMS available**. Every network type alone works (2G GSM 0.1, 3G UMTS 0.4, 4G LTE 52/3.8, 5G NR 58/12.9, LTE+NR 129/15.9 Mbit/s down/up); every band on. **SMS both ways; calls both ways** (outgoing: rings, answered, hung up; incoming: Phosh rings, answered, hung up). ModemManager aborted at every incoming call (the modem's QMI call state 11, unknown to it): patched (`modemmanager-voice-unknown-state.patch`; upstream main still asserts). The mobile-data crash fix is now upstream's own commit 9317cbc4 (after 1.24.2, the latest release). | Call audio (the UCM profile has no Voice Call verb: modem voice through the ADSP isn't routed on mainline yet); send the voice-state and libqmi PDC patches upstream; Android 17's newer modem firmware (17.43.0; we run 16.115's MPSS c4-00192) once its factory image is published; calls and SMS while suspended, Phosh asking for PIN2 (fixed dialing) as if it were the SIM PIN; the first data connection after a ModemManager restart failed once ("CallFailed", end reason 1137), the next worked | upstream MM patch, VoLTE |

## After the move to the phone

The phone becomes its own build machine: `nixos-rebuild switch --flake .#fairphone-6-plus` on
the phone, with ccache for its kernel (no Pi, no flashing). Items 2–5 then iterate at kernel
rebuild + kexec speed.

## The next kernel build (config only, 2026-12-14)

Ready, not built: the phone reset itself (no log saved, 86 °C with its fast cores capped) while
compiling the kernel with 8 jobs, the day before a trip. Build it on the Pi (`--max-jobs 1
--cores 4`) or on the phone with fewer jobs, `fastboot boot` it once, then flash:
- **BBR + fq** (`CONFIG_TCP_CONG_ADVANCED`, `CONFIG_TCP_CONG_BBR`, `CONFIG_DEFAULT_BBR`,
  `CONFIG_NET_SCH_FQ`, `CONFIG_NET_SCH_FQ_CODEL`, `CONFIG_NET_SCH_DEFAULT` + `CONFIG_DEFAULT_FQ`):
  the phone runs cubic + pfifo_fast; router.nix's `tcp_congestion_control = bbr` fails silently
  on this kernel. `sos-fp6-check`'s `tcp` row says "now-works" once it's in.
- **`CONFIG_PM_QOS_CPU_SYSTEM_WAKEUP`**: `/dev/cpu_wakeup_latency`, the kernel's own way to keep
  the CPU cluster wakeable in suspend (a limit of 5000 µs: `cluster_sleep_0`, not
  `cluster_sleep_1`, where only the PDC wakes it). Then the `sos-fp6-call-wake` sleep hook
  (deepest CPU idle state disabled during suspend) can go, if the limit lets calls in as well.
- **`hci_qca` use-after-free** (a patch, upstreamable): `qca_close` removes its `ibs` debugfs
  folder after `hci_unregister_dev` already removed the adapter's, so reloading `hci_uart`
  oopses (`down_write` ← `debugfs_remove`). bt-keepalive power-cycles through rfkill meanwhile.
  **Bluetooth dead until a reboot after a suspend** (2026-12-14 19:54, seen once): the chip,
  busy paging the Pi, missed the kernel's suspend commands (0x0c01, 0x0c1a: -110); hci_qca
  crashed it for a dump (memdump timeout) and every power-on after timed out; bt-keepalive's
  rfkill cycle doesn't reset it. The patch above makes the driver reload its recovery; then
  bt-keepalive can rebind instead. `sos-fp6-check` (bluetooth) catches it. Why rfkill can't
  revive it: the chip's power comes through the PMU it shares with Wi-Fi (pwrseq-qcom_wcn), held
  up by Wi-Fi. Meanwhile the sos-fp6-bt sleep hook powers Bluetooth off for a sleep with nothing
  connected (the kernel then sends the chip nothing at suspend), and `--suspend`'s bt-kept row
  checks it comes back. To prove after a reboot: a series of suspends with Bluetooth on.
- **Battery and wakes (2026-12-15, modules/fairphone/sleep.nix):** 10-12 %/h on battery; the
  previous boot slept 14 min of 11.5 h. Found: gnome-settings-daemon turned the panel on at every
  resume (screen on 0.06 s after the wake, off 15 s later; not with gsd-power paused), so each wake
  (imsd's keepalive every 30 min) lit the screen. Done: a sleep hook names the wakeup sources of
  every wake ("woke by: ..." in the journal); a timer's wake (RTC + timer machinery) is quiet: the
  patched gsd-power leaves the panel off, sos-fp6-quiet-wake takes the texts in and puts the
  phone back to sleep. Measured 2026-12-15 03:20-05:00 on battery: ~4.2 %/h (from 10-12),
  asleep 79 %; then each quiet wake ~6 s shorter (the return of data and Bluetooth waits for the
  wake's kind). Next: the kernel wake (below) removes the 3-min timer, ~20 wakes an hour.
- **Calls and texts on every network wake the phone (kernel, the long-term fix).** Now: a VoLTE
  call wakes it (IPA: `device_init_wakeup` + `dev_pm_set_wake_irq`); a text, or a call over
  2G/3G/LTE fallback (roaming without VoLTE, imsd down), doesn't: QMI over glink, whose
  interrupt is `IRQF_NO_SUSPEND` with no wakeup (drivers/rpmsg/qcom_glink_smem.c). A text sent
  0.3 s before a suspend stayed in the modem until the alarm (85 of 90 s). Waking on every glink
  interrupt is out: 270 in 526 s, mostly asleep (~30/min). Design: in net/qrtr, when a packet
  arrives from a port the remote announced (NEW_SERVER) for a chosen service (qrtr.wake_services=,
  default WMS 0x05 and voice 0x09), a hard `pm_wakeup_ws_event()` on a "qrtr" wakeup source.
  Written: pkgs/fairphone-fp6/patches/wake (applies to v7.3.7-milos and compiles without a
  warning with the phone's config and clang: net/qrtr/af_qrtr.o, 2026-12-15), behind
  `sos.fp6.kernelWakeOnTexts` (off: the kernel is unchanged until it's built and tested; the
  glink handler runs in hard IRQ context during s2idle, as the 270 counted show, so the event
  is raised where the message lands). Then send it to netdev / linux-arm-msm (UPSTREAM.md). Bridges until
  then: sos-fp6-sms-poll (a 3-min wake: a text waits <= 3 min; measured 140-166 s) and
  sos-fp6-call-guard (no VoLTE registration for 90 s with 2G/3G allowed: the phone stays awake,
  so a 2G/3G call rings; with imsd the modem is 4G/5G only and it never holds: tested both ways).
- **Calls on every network the modem and antennas support** (the long-term goal): 4G/5G with
  VoLTE work, at home and roaming where the operators have VoLTE roaming. 2G/3G calls need a
  voice path in the audio DSP (AudioReach), which mainline lacks (MANUAL-TESTS, "Calls on
  2G/3G"); until then the modem stays 4G/5G with imsd. VoWiFi (calls over Wi-Fi: IMS over an
  ePDG IPsec tunnel) would cover places without VoLTE roaming and is the nearer win: imsd
  already speaks IMS, the tunnel is strongSwan with the SIM's EAP-AKA. Tests for each: a call
  per network type (sos-fp6-check rows by RAT), the sleeping phone ringing, minutes per %
  battery on a call. Tests for the kernel: `--sms-sleep` with the 3-min timer off
  must receive within ~10 s; a call with imsd stopped and the guard off must ring a sleeping
  phone; wakes per hour asleep (the hook's log) must stay near imsd's 2 + the texts received.
- **Exact wake reasons** need CONFIG_PM_SLEEP_DEBUG (`/sys/power/pm_debug_messages`,
  `pm_wakeup_irq`), missing from this kernel: for the next kernel build. Then the occasional
  1-5 s wake (`--suspend`: asleep) can be named.
- **bt-keepalive polls with `bluetoothctl show` every 20 s** (an Adv Monitor client each time):
  a D-Bus property read (org.bluez.Adapter1.Powered) is enough; with its test's fakes.
- **iio-sensor-proxy's SSC light sensor crashes it** (2026-12-14 17:41, once): SIGSEGV with
  `ssc_light_set_polling` -> `ssc_sensor_light_open_sync` (libssc's synchronous wait runs a nested
  main loop; a GObject signal arrived in it). Restarted on failure now (sensors.nix); the fix is
  upstream's: an asynchronous open, or no signal handling while waiting. Next: reproduce with
  `monitor-sensor --light` claims in a loop and send the trace upstream.
- **Texts from abroad** (2026-12-14): six from a Dutch number never reached the modem (no WMS
  event), while a domestic text and one to the phone's own number arrive in 1-5 s. Not the
  phone (sos-fp6-check's sms-* rows: all pass); next: the sender's delivery reports, and
  Vodafone TR (international SMS on this line). SMS over IMS (imsd's SMS_OVER_IMS=1) changed
  nothing, and puts texts where Chats doesn't look: off. imsd never refused a text the network
  sent over IMS in any boot in the journal (sos-fp6-check: sms-ims-lost), so the network didn't
  try that route either. Evening: the sender's phone reports each "delivered", and the same
  Dutch number reaches another Turkish line. Eight texts, none reached this phone by any
  route: none over LTE, none over IMS even with SMS over IMS advertised (30 min), none stored on
  the modem or the SIM (ModemManager restarted to read the storage again). So Vodafone TR accepts
  them (the delivered report is its acknowledgement) and doesn't deliver them to this line: a
  question for Vodafone (a block on texts from abroad, a forward), not the phone. Not BTK's
  2026-04 rule against texts from abroad with a link: a plain text without one (23:03) didn't
  arrive either (watched 10 min). A free regression test of the phone's side, tests/fp6-sms-receive.nix
  (an emulated AT modem on a USB gadget, the real ModemManager: +31, UCS-2, two-part, company
  and national senders, a broken PDU), is written but not wired: on the Pi 4 udev runs no rules on
  the gadget's ttyACM0, and each try costs an 8-minute VM boot; to finish on an x86 host.
- **ModemManager's quick suspend** (a patch, upstreamable): `mm_iface_modem_count_bearers()`
  checks active bearers against the non-multiplexed limit, 0 on IPA (every bearer multiplexed),
  and aborts; every suspend went through it. Count against both limits, then use
  `--test-quick-suspend-resume` (modem kept, terse: only call/SMS indications while asleep:
  less power than `--test-no-suspend-resume`, today's).
- **The SIM PIN prompt shown twice after a boot** (gnome-settings-daemon's wwan plugin): the
  modem, busy right after a boot, took ~40 s to accept the PIN; the prompt timed out and asked
  again ("3 tries left", its button dead once the SIM unlocked). No tries are lost; waiting 30 s
  clears it. Fix: on a timeout, re-read the lock before asking again.
- **`sim-pin2`** (not a kernel item): ModemManager reports it as `unlock-required` on this SIM;
  harmless (PIN2 guards fixed dialing), `sos-fp6-check` now ignores it.

## Calls: next (from the first manual round, 2026-12-14)

- **The earpiece louder at the top, its volume steps even.** The amplifier is at its maximum
  (0 dB, receiver profile) and the call's digital gain (PLAY_GAIN 1.8) already reaches full scale
  on loud speech (a real call: peaks at 0 dBFS, 0.02 % clipped): louder needs a limiter in the
  call's playback, then +3-4 dB. The limiter is in now (imsd-media, 2026-12-14: 5 ms look-ahead,
  -3 dBFS, measured in `checks.fp6-call-audio`): next, PLAY_GAIN 2.5 at the earpiece with the
  same distortion scene, and per-route gain (the speakerphone needs less).
  The steps: the earpiece has no hardware volume in the UCM profile, so the volume keys move
  PipeWire's software volume on a cubic curve (1.6 dB a step at the top, 10+ near the bottom):
  even steps in dB over the useful range. Both with a scene in `checks.fp6-call-audio`.
- **The echo in a call's first seconds** (heard at the earpiece, gone after a few seconds): the
  canceller re-learns the echo path at each call (the card's profile changes it). A tap of the
  raw microphone for the call recorder (the smart filter catches its recorder too), then measure
  the first seconds on the phone and tune (AEC3's initial state, a start-of-call ramp). The
  same after switching to the speakerphone: `checks.fp6-call-audio` measures 6.5-46 dB of echo
  removed in the first 2 s after the switch, run to run, once -3.6 (40-48 dB after that); the
  scene reports it without checking it: the check comes back with the fix.
- ~~**VoLTE back faster after a drop**~~ (done 2026-12-14): the 70 s weren't the IPv6 request
  (the modem gets the IPv4 PDN in 0.3 s): imsd's restart resumed from the same port into its own
  TIME_WAIT (EADDRNOTAVAIL, 6 retries 10 s apart). Fixed in imsd (`imsd-no-time-wait-at-exit.patch`):
  a restart is reachable again in 4 s (was 64 s, measured on the phone before and after).
- **Call waiting, hold, swap; then conference calls** (round 17: a second call got "busy").
  imsd's engine holds one `CallMachine` (`std::optional call_`) and answers any INVITE during a
  call with 486; oFono's HoldAndAnswer/SwapCalls/CreateMultiparty are stubs. The plan: a map of
  calls by Call-ID; a second INVITE answered 180 Ringing and announced as "waiting" (Phosh's
  call UI shows answer/decline for it); hold = re-INVITE with `a=sendonly` (RFC 3264/6337) and
  the media stopped for that call; swap = hold one, resume the other; imsd-media one RTP session
  per call, only the active one to PipeWire. Conference: the IMS conference factory URI (3GPP TS
  24.147: INVITE to the factory, REFER each party in). A scene per step in `checks.fp6-voice`
  with a SIP peer (two INVITEs, the re-INVITE's SDP checked), and upstream to imsd. About a week
  of work; after the trip.
- **2G/3G calls with sound** (MANUAL-TESTS.md round 18): an AudioReach voice graph for the
  modem's circuit-switched voice; research first (the vendor topology, the modem's voice
  service). Until then imsd keeps the modem on 4G/5G.
