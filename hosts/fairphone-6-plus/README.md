# Fairphone 6 / 6+ NixOS integration

A NixOS device now (2026-12-09): the mainline kernel postmarketOS ships for it (milos-mainline
v7.3.7-milos), Fairphone's firmware and an Android boot image per generation. **INSTALL.md** has the
steps, the safety rules (never switch the A/B slot) and what works.

| file | what |
|---|---|
| `configuration.nix` | the phone: Phosh, Waydroid, SSH over the cable, root on microSD/USB (phase 1) |
| `../../modules/fairphone/fp6.nix` | `sos.fp6`: kernel, firmware, device tree, boot image, the installer |
| `../../pkgs/fairphone-fp6/` | `kernel.nix` + `kernel.config`, `firmware.nix`, `pil-squasher.nix`, `tools.nix` |
| `../../tests/fp6-boot.nix` | the boot image and the flash guard on stand-ins (`checks.<sys>.fp6-boot`) |

```sh
nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.bootImage   # boot.img
nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.sdImage     # the root
nix build .#checks.aarch64-linux.fp6-boot -L
```

Sources: postmarketOS's port (pmaports `device/testing/device-fairphone-fp6`,
`linux-postmarketos-qcom-milos`, `firmware-fairphone-fp6`; wiki.nura.eco "Fairphone (Gen. 6)"),
[Phoronix: Fairphone 6 Linux patches](https://www.phoronix.com/news/Fairphone-6-Linux),
[forum: postmarketOS on Fairphone 6](https://forum.fairphone.com/t/postmarketos-on-fairphone-6/121763).
(The earlier plan, auditing Catcrafts' `fp6-img`, is replaced by postmarketOS's maintained port.)

Do not relock the bootloader with an unsupported custom image.

## External displays and XR glasses (VITURE One): findings, 2026-12-02

What to expect before planning a "phone + glasses" setup on this device:

- **No video over USB-C.** The FP6's port is USB 2.0 without DisplayPort Alt Mode (spec sheet
  and community reports; the SoC can do DP, the board/bottom module doesn't route it). So the
  VITURE (which needs DP Alt Mode) can't plug in directly, and USB-C hubs/docks like the "Wave"
  hub give no picture either. Check on stock Android first: glasses or a USB-C hub + monitor.
  ([forum: USB 2 / no desktop mode](https://forum.fairphone.com/t/fp6-discussion-about-usb-2-and-missing-desktop-mode/119714))
- **External screen = DisplayLink.** The Acasis DS0602 (DL6950, 2x HDMI) works over USB 2.0 with
  the evdi kernel module + DisplayLinkManager (aarch64), exactly like the Pi
  (modules/raspberry-pi/displaylink.nix is the reference). Keep it optional userspace (see 5. above).
- **Glasses = DisplayLink HDMI → VITURE's HDMI adapter (HDMI → USB-C DP) → glasses**, the same
  chain as the Pi; one adapter serves both. Head tracking needs the glasses' USB data too: the
  Pi's driver (modules/raspberry-pi/xr-glasses.nix, XRLinuxDriver) reached the IMU only once
  the glasses are fully powered (on the Pi's USB 2.0 alone: "open_imu failed, USB execution
  error").
- **3D desktop (Monado + Stardust XR, Matthew Croughan's setup):** needs a Vulkan driver with
  Monado's compositor features. Adreno 710 (SM7635 "Milos") mainline display bring-up is at
  RFC stage (late 2025) and Turnip (Mesa's Adreno Vulkan) support for it is unconfirmed: verify
  `vulkaninfo` (turnip) + Monado's required extensions on the device before building on it.
  For comparison: an unofficial Stardust port on the Raspberry Pi 5 crashes because Monado needs
  a Vulkan feature that GPU lacks; the Pi 4 is weaker still. Until then: Stardust on an x86 GPU
  machine, the phone/Pi as windows in it (VNC/Moonlight).
- **Streaming its screen (Sunshine → Moonlight/Quest):** the SoC has a hardware H.264/H.265
  encoder (Qualcomm "Iris"). Stock Android uses it (scrcpy encodes on the phone). Mainline's
  `qcom-iris` V4L2 driver is mostly decode, for newer chips (SM8550...); encode on SM7635 is
  unconfirmed. Before relying on it: `v4l2-ctl --list-devices` for an encoder node, and compare
  CPU load of a software 1080p30 vs 1080p60 encode (ffmpeg/Sunshine). Software encoding on the
  A720/A520 cores: 1080p30 likely, 1080p60 tight (battery, heat).
  ([Linux 6.15 iris](https://www.phoronix.com/news/Linux-6.15-Media-Subsystem))
  ([Milos display RFC](https://lkml.iu.edu/hypermail/linux/kernel/2512.2/07496.html),
  [Monado getting started](https://monado.freedesktop.org/getting-started.html),
  [Stardust on Pi 5 attempt](https://github.com/Resident-Fortress/StarDustXR))
