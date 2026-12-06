# U-Boot's part of "the next start from another disk, once" (sos-boot-disk.nix writes the request).
# The Pi's firmware always starts the SD card's U-Boot when a card is in (EEPROM BOOT_ORDER), and
# U-Boot then boots in its boot_targets order: the SD card, then USB. Before that, this looks for
# sos-next.txt on the SD card's first partition (FAT: where U-Boot keeps its own settings too):
# "sos_next=usb" puts USB first for this start, and the file is emptied right away (one newline),
# so the start after is the usual one again, even if this one fails.
#
# Returns U-Boot's CONFIG_PREBOOT string: `base` (the board's own preboot) first. No double
# quotes in it (it is a Kconfig string). Only sos_next is read from the file, and it only ever
# goes into boot_targets.
{ flagDev ? "mmc 0:1", base ? "pci enum; usb start;" }:
let file = "sos-next.txt"; in
builtins.concatStringsSep " " [
  base
  "if load ${flagDev} \${scriptaddr} ${file}; then"
  "env import -t \${scriptaddr} \${filesize} sos_next;"
  "if env exists sos_next; then"
  "echo sos: this start from \${sos_next}, once;"
  "setenv boot_targets \${sos_next} \${boot_targets};"
  "mw.b \${scriptaddr} 0x0a 1;"
  "fatwrite ${flagDev} \${scriptaddr} ${file} 1;"
  "setenv sos_next;"
  "fi;"
  "fi;"
]
