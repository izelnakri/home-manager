# Fairphone 6 / 6+ NixOS integration

This directory currently defines an AArch64 NixOS userspace configuration.
It is not a flashable image.

## Hardware foundation to investigate

The community Catcrafts `fp6-img` project is the starting point for the
Fairphone-specific Linux kernel and boot integration:

https://forgejo.catcrafts.net/Catcrafts/fp6-img

Before adapting it, pin a specific revision and audit its install scripts,
kernel source/config, DTBs/DTBO, firmware extraction, partition handling,
boot image format, initramfs and modem-NV handling. Do not assume its image
can be replaced by a generic NixOS SD image.

## Flake target

```sh
nix eval .#nixosConfigurations.fairphone-6-plus.pkgs.stdenv.hostPlatform.system
nix build .#nixosConfigurations.fairphone-6-plus.config.system.build.toplevel
```

This builds/evaluates an AArch64 NixOS system closure only. It does not create
a bootable Fairphone image.

## Required next work

1. Pin and audit the upstream FP6 Linux project.
2. Package the exact device kernel, config, DTBs and required firmware.
3. Reproduce the boot/rootfs layout expected by the device boot chain.
4. Adapt the installer safely, preserving modem NV, EFS and calibration data.
5. Keep recovery on the internal display; DisplayLink must remain optional
   userspace functionality, never an initramfs/boot dependency.
6. Validate on a fully backed-up device before attempting daily use.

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
