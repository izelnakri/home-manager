# XR on the phone (round 15), the Pi's modules: VITURE glasses as a screen with head tracking
# (../raspberry-pi/xr-glasses.nix: XRLinuxDriver; SUPER+G in the dock's Hyprland), and Stardust XR,
# the 3D desktop, through Monado (../raspberry-pi/stardust.nix: `xr-stardust`).
# The phone's GPU runs Monado's compositor where the Pi's couldn't: turnip (Adreno 810) has Vulkan
# 1.4 with every extension it uses (external memory/semaphores/fences, DMA-BUF, DRM modifiers,
# timeline semaphores, direct-mode displays: checked on the phone, round 15).
# The glasses reach the phone as the Pi's do: through the dock's HDMI and VITURE's HDMI adapter
# (no DisplayPort over the phone's USB-C in mainline yet).
{ ... }:
{
  imports = [
    ../raspberry-pi/xr-glasses.nix
    ../raspberry-pi/stardust.nix
  ];
  sos.xrGlasses.enable = true;
  sos.stardust.enable = true;
}
