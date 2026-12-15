# Patches to send upstream

Every patch this repo carries for the Fairphone 6, where it goes, and how to send it. Each file is
`git format-patch` output made on the upstream project's own tree (author, subject, the reason in
the body), so `git am` applies it there as it is. The Nix build applies the same file to the
release it packages, except where upstream's main has moved too far from that release: then the
file next to the Nix code is the backport (made on the release tag, the same commit message) and
`modules/fairphone/upstream/` holds the one to send. When upstream merges one, drop it here at the next release (`(Was: …)` in the
Nix file) and mark it below.

| Patch | Upstream | Made on | Status |
|---|---|---|---|
| `modules/fairphone/upstream/modemmanager-voice-unknown-state.patch`: don't abort on a QMI call state ModemManager doesn't map (state 11, every incoming call on the FP6). The Nix build: its backport to 1.24.2, `modules/fairphone/modemmanager-voice-unknown-state.patch` | [ModemManager](https://gitlab.freedesktop.org/mobile-broadband/ModemManager) (freedesktop GitLab, merge request) | main 2c0ecd7 (2026-11-17); backport on tag 1.24.2 | **ready to send** |
| `modules/fairphone/libqmi-pdc-load-config-free.patch`: `qmicli --pdc-load-config` freed mmap'd memory (SIGSEGV every load) | [libqmi](https://gitlab.freedesktop.org/mobile-broadband/libqmi) (freedesktop GitLab, merge request) | main 1cad485 (2026-11-14); applies to 1.38.0 | **ready to send** |
| `modules/fairphone/libqmi-ims-set-services.patch`: `qmicli --ims-set-ims-services-enabled-setting` (the setter for the IMS service's 0x008f, which only had a getter): turns the modem's own VoLTE off for an IMS stack in the host | [libqmi](https://gitlab.freedesktop.org/mobile-broadband/libqmi) (freedesktop GitLab, merge request) | main 1cad485 (2026-11-14); applies to 1.38.0 | **ready to send** |
| `pkgs/imsd/imsd-ipv4-ims-pdn.patch`: an IPv4 ims PDN where the carrier grants no IPv6 one (Vodafone TR answers IPv6 with cause 33): the bring-up's fallback, the daemon and imsd-pcscf in that family, tests | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** once a call works on it |
| `pkgs/imsd/imsd-media-helpers-without-sudo.patch`: imsd-media drops to the seat's user in the helper's own child (sudo can't relay the teardown's SIGKILL: every call left its pw-record running) | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** (calls with audio on it, 2026-12-14) |
| `pkgs/imsd/imsd-media-pipewire-targets.patch`: `PW_PLAY_TARGET`/`PW_RECORD_TARGET` (a call past callaudiod's raw defaults, through an echo canceller), streams with media.role Communication | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** |
| `pkgs/imsd/imsd-media-restart-pw-helpers.patch`: pw-record/pw-play started again when they exit mid-call (the session manager ends a stream with no device; callaudiod remakes the card's devices at a call's start: a call answered then had no audio) | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** (checks.fp6-call-audio's scene) |
| `pkgs/imsd/imsd-media-play-limiter.patch`: PLAY_GAIN through a smooth look-ahead peak limiter (5 ms, -3 dBFS) in place of a hard clip (speakerphone crackled on loud syllables) | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** (checks.fp6-call-audio's loud scene) |
| `pkgs/imsd/ims-pdn-up-allow-roaming.patch`: the ims bearer asked for with `allow-roaming=yes` (calls and SMS abroad with data roaming off) | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** |
| `pkgs/imsd/imsd-no-time-wait-at-exit.patch`: the SIP flow drained and closed with SO_LINGER 0 at exit (a restart resumed into EADDRNOTAVAIL for 64 s) | [imsd](https://forgejo.catcrafts.net/Catcrafts/imsd) (Catcrafts Forgejo, pull request) | tag v1.2.7 (c3b7d01) | **ready to send** |
| `pkgs/fairphone-fp6/patches/ucm/0001-fp6-voice-call-verb.patch`: a Voice Call verb for the Fairphone (Gen. 6): earpiece and speakerphone on the top speaker (the amplifier's receiver/voice profiles), 17-27 dB less echo at the microphone | [alsa-ucm-conf](https://github.com/alsa-project/alsa-ucm-conf) (GitHub pull request), on top of Jorijn's FP6 profile (not upstream yet: send it with or after that) | Catcrafts fp6 branch (b57f2a0) | **ready to send** |
| `pkgs/fairphone-fp6/patches/callaudiod/0001-speaker-voice-profiles.patch`: the speakerphone by Voice Call profile where PipeWire makes one per device (same-PCM earpiece and speaker) | [callaudiod](https://gitlab.com/mobian1/callaudiod) (GitLab merge request) | 0.1.10 (applies to main 6180000) | **ready to send** |
| `pkgs/fairphone-fp6/patches/callaudiod/0002-keep-other-card-default.patch`: the card's devices made the defaults only when no other card's are (a Bluetooth or USB headset keeps a call) | [callaudiod](https://gitlab.com/mobian1/callaudiod) (GitLab merge request, with 0001) | 0.1.10 | **ready to send** |
| `pkgs/fairphone-fp6/patches/pipewire/0001-aec-webrtc-agc2-adaptive.patch`: `webrtc.agc2_adaptive`, WebRTC's adaptive digital level control in the echo canceller (in place of AGC1's slow digital mode: a talker from the ear to the table came out 14 dB quieter) | [PipeWire](https://gitlab.freedesktop.org/pipewire/pipewire) (GitLab merge request) | 1.6.11 | **ready to send** |
| `pkgs/imsd/crafter-build-offline-overrides.patch`: `CRAFTER_BUILD_STD_CPPM`, `CRAFTER_BUILD_GLSLANG_SRC` for offline/distribution builds | [Crafter.Build](https://forgejo.catcrafts.net/Catcrafts/Crafter.Build) (Catcrafts Forgejo, pull request) | tag 6.5.0 (c144528) | **ready to send** |
| `pkgs/fairphone-fp6/patches/phosh/0001-overview-dangling-activity.patch`: overview kept a dangling pointer to a destroyed activity | [Phosh](https://gitlab.gnome.org/World/Phosh/phosh) (GNOME GitLab, merge request) | Phosh's tree | **ready to send** (needs a GNOME GitLab login) |
| `modules/fairphone/modemmanager-netlink-uaf.patch`: netlink use-after-free at every data connect | ModemManager | upstream's own commit 9317cbc4 (2026-10-04), after 1.24.2 | **upstream**: drop with ModemManager 1.26 |
| `pkgs/fairphone-fp6/patches/audio/*` (WCD9378 codec, SoundWire, LPASS clocks) | the Linux kernel (linux-sound) | Jorijn van der Graaf's series, v2 in review | **his**, in review: follow, don't send |

Not patches, things upstream could know (open an issue if they matter to others):
- imsd's `ims-pdn-up.sh` opens its firewall ports only in an `inet filter` table (postmarketOS's);
  NixOS's is `inet nixos-fw`, so `modules/fairphone/voice.nix` opens them declaratively.
- imsd's GNOME Calls bridge has no hold, call waiting, multiparty or transfer
  (`org.ofono.Error.NotImplemented`), no SRVCC (handover to 2G/3G mid-call) and no VoWiFi; SIM
  `EF_ECC` emergency numbers aren't read (112/911 built in): upstream's to-do, not ours to patch
  blind.

## Sending one

Check it still applies to upstream's main first (it may have moved on):

    git clone https://gitlab.freedesktop.org/mobile-broadband/ModemManager.git && cd ModemManager
    git am ../home-manager/modules/fairphone/upstream/modemmanager-voice-unknown-state.patch
    meson setup build && meson compile -C build && meson test -C build

(libqmi the same: `meson test -C build`; Crafter.Build: `./build.sh`, then `bin/crafter-build test`;
imsd: `crafter-build test`, with crafter-build from `pkgs/imsd/crafter-build.nix`.)

**freedesktop GitLab** (ModemManager, libqmi) and **GNOME GitLab** (Phosh), with `glab` logged in
to that host (`glab auth login --hostname gitlab.freedesktop.org`):

    glab repo fork mobile-broadband/ModemManager --clone=false
    git remote add fork https://gitlab.freedesktop.org/<you>/ModemManager.git
    git switch -c voice-unknown-state && git push fork voice-unknown-state
    glab mr create --repo mobile-broadband/ModemManager --head <you>/ModemManager \
      --source-branch voice-unknown-state --fill

`--fill` takes the title and description from the commit. ModemManager and libqmi don't require a
`Signed-off-by:`; add one (`git commit --amend -s`) if a maintainer asks. The commits carry a
`Co-Authored-By:` line for the AI assistance; keep it or drop it as the project prefers.

**Catcrafts Forgejo** (Crafter.Build, imsd): fork on the web (or `tea repo fork`), push a branch,
open the pull request from it (`tea pr create --repo Catcrafts/Crafter.Build --head <branch>`).

## Tests that cover them here

- ModemManager voice patch: an incoming call on the phone reaches Calls (MANUAL-TESTS.md, calls);
  the journal shows `unhandled QMI call state 11: skipped`, then the call rings.
- libqmi PDC patch: `sos-fp6-carrier` loads a profile (`journalctl -u sos-fp6-carrier`: "loading
  it into the modem", then "activating it"); tests/fp6-carrier.nix for the choice.
- Crafter.Build patch: the Nix build of crafter-build itself (offline, LLVM 23), and imsd's nine
  test suites through it (`pkgs/imsd/imsd.nix`, checkPhase).

## Linux net/qrtr: wake for texts and calls (written 2026-12-15; compiles clean, not yet booted)

pkgs/fairphone-fp6/patches/wake/0001-net-qrtr-wake-the-system-for-data-from-chosen-services.patch.
QMI over glink-smem doesn't wake a suspended Qualcomm phone: a text or a circuit-switched call
waits in the modem. The patch reports a wakeup for QRTR data from chosen services' ports
(qrtr.wake_services=, default WMS and voice). Before sending (netdev, linux-arm-msm; Cc the QRTR
maintainers): build it (sos.fp6.kernelWakeOnTexts = true), test with `sos-fp6-check --sms-sleep`
and the 3-min timer stopped, measure wakes per hour asleep, and check the remote's servers come
back after a modem restart (BYE / NEW_SERVER).

## gnome-settings-daemon: no panel at a resume the system marks quiet

modules/fairphone/gsd-power-quiet-resume.patch: gsd-power turns the panel on at every resume
(handle_resume_actions → enable_monitors), so a phone woken by a timer lights its screen for 15 s.
Ours skips that when a file named by GSD_POWER_QUIET_RESUME_FILE exists. For upstream, a cleaner
shape: logind/systemd could expose the wake reason (or a "quiet" flag) and gsd honour it.
