# The kernel's log kept through a reset (pstore/ramoops): when a boot panics or hangs until the
# hardware watchdog resets the Pi, the next boot finds that boot's last kernel messages in
# /var/lib/systemd/pstore (systemd-pstore saves them; `sos-crash-log` prints the newest).
#
# Why: a system that dies before it mounts its disk leaves no journal. Seen on the encrypted USB
# drive: the main system started with kexec (since replaced by soft-reboot) and was never heard of again, on the Pi only (the VM
# test of the same hand-over passes). The Pi's firmware leaves RAM as it was across a reset (not
# across a power cut: wait for the watchdog, ~3 min at most, before pulling the plug).
#
# 2 MiB at 176 MiB, where the Raspberry Pi firmware's own ramoops overlay puts it; reserved in the
# device tree, so no kernel (nor kexec) uses it for anything else.
{ lib, pkgs, ... }:
let
  sos-crash-log = pkgs.writeShellApplication {
    name = "sos-crash-log";
    runtimeInputs = with pkgs; [ coreutils findutils ];
    text = ''
      # The kernel log of the newest boot that ended in a reset or panic (sudo: root's files).
      dir=/var/lib/systemd/pstore
      newest=$(find "$dir" -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d" " -f2-)
      [ -n "$newest" ] || { echo "No crash log: no boot has ended in a panic or a watchdog reset since."; exit 0; }
      echo "== $newest ($(date -r "$newest" '+%F %T'))"
      tail -n "''${1:-80}" "$newest"
    '';
  };
in
{
  hardware.deviceTree.overlays = [
    {
      name = "sos-ramoops";
      filter = "bcm2711-rpi-4-b.dtb";
      dtsText = ''
        /dts-v1/;
        /plugin/;
        / {
          compatible = "brcm,bcm2711";
          fragment@0 {
            target-path = "/reserved-memory";
            __overlay__ {
              ramoops@b000000 {
                compatible = "ramoops";
                reg = <0x0 0x0b000000 0x200000>; /* #address-cells 2, #size-cells 1 */
                record-size = <0x40000>;  /* a panic's log */
                console-size = <0x100000>; /* everything printed, up to the reset */
                pmsg-size = <0x40000>;
              };
            };
          };
        };
      '';
    }
  ];
  # A module here (CONFIG_PSTORE_RAM=m): loaded first thing in the initrd, it gets the whole log
  # from the kernel's start (the console replays its buffer).
  boot.initrd.kernelModules = [ "ramoops" ];
  environment.systemPackages = [ sos-crash-log ];
}
