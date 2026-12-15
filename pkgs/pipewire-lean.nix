# The Pi's (and the Fairphone's) PipeWire: nixpkgs' without the network, X11, FireWire and Vulkan
# extras neither uses (each pulls more cross-built dependencies). Bluetooth audio stays on.
# (modules/raspberry-pi/audio.nix; pkgs/fairphone-fp6/pipewire.nix builds on it.)
{ pipewire }:
pipewire.override {
  vulkanSupport = false;
  zeroconfSupport = false;
  raopSupport = false;
  rocSupport = false;
  x11Support = false;
  ffadoSupport = false;
}
