# Print anything (PDF, images, text, any app's Print dialog) to any printer, by cable or wirelessly.
#
#   sos.printing.enable = true;
#
# - Wi-Fi / Ethernet printers: found by themselves (mDNS) and printed to driverless (IPP Everywhere,
#   AirPrint, Mopria: nearly every printer since ~2013). Nothing to add; they show up in every
#   Print dialog and in `lpstat -e`.
# - USB printers: driverless too when they speak IPP-over-USB (ipp-usb: most recent ones);
#   older ones through the drivers below (HP, Brother, Epson, Samsung/Xerox, Canon/Gutenprint),
#   added once in the printer settings.
# - A printer's own Wi-Fi (Wi-Fi Direct): join it like any network (`sos-wifi`), then as above.
# - Settings: GNOME Settings → Printers (GNOME); `system-config-printer` (anywhere, e.g. Hyprland).
#   Terminal: `lp file.pdf`, `lp -d <printer> -o sides=two-sided-long-edge file`, `lpstat -e`.
#   http://localhost:631 is CUPS's own page (this machine only).
#
# Security: CUPS listens on localhost only (nothing shared to the network); printers are reached
# outgoing. mDNS (UDP 5353) is the only port it needs open.
{ config, lib, pkgs, ... }:
let
  cfg = config.sos.printing;
  # Free drivers for printers that aren't driverless; only those built for this machine's CPU.
  drivers = lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) (with pkgs; [
    gutenprint # Canon, Epson, HP, Lexmark, ... (hundreds of older models)
    hplip # HP (without the binary plugin: most models don't need it)
    brlaser # Brother lasers
    epson-escpr # Epson inkjets
    epson-escpr2 # newer Epson inkjets
    splix # Samsung / Xerox (SPL)
    foo2zjs # Minolta, HP LaserJet 1000s, Oki, Samsung (ZjStream & friends)
  ]);
in {
  options.sos.printing.enable = lib.mkEnableOption "printing to any printer, by cable or wirelessly";

  config = lib.mkIf cfg.enable {
    services.printing = {
      enable = true;
      inherit drivers;
    };
    services.ipp-usb.enable = true; # USB printers (and their scanners) as driverless network devices
    services.avahi = {
      enable = true;
      nssmdns4 = true; # printer.local names
      openFirewall = true; # mDNS: finding printers
    };
    programs.system-config-printer.enable = true; # the settings app + auto-setup of USB printers
  };
}
