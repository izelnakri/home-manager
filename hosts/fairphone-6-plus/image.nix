# The first-install card image (INSTALL.md, phase 1): ext4 NIXOS_FP6 on a microSD/USB stick, its
# first partition (FAT) with this generation's boot.img. From it, sos-fp6-storage puts the real
# systems on UFS and the card (modules/fairphone/storage.nix).
#   nix build .#nixosConfigurations.fairphone-6-plus-image.config.system.build.sdImage
{ config, modulesPath, ... }:
{
  imports = [ "${modulesPath}/installer/sd-card/sd-image.nix" ];
  sos.fp6.storage.root = "image";
  image.baseName = "nixos-fp6";
  sdImage = {
    rootVolumeLabel = "NIXOS_FP6";
    firmwarePartitionName = "FP6BOOT";
    # Room for boot.img (35 MB: the kernel and a 23 MB initrd) and the next one; the default
    # 30 MB stopped the first image build ("Disk full").
    firmwareSize = 128;
    compressImage = false;
    populateFirmwareCommands = ''
      cp ${config.system.build.bootImage} firmware/boot.img
    '';
    populateRootCommands = "";
  };
}
