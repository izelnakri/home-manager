# Fast tier (KVM, ~1-2 min): sos.printing. A second VM plays a Wi-Fi printer: CUPS's virtual
# IPP Everywhere printer (ippeveprinter), announced over mDNS like a real one. With nothing set up,
# the machine sees it (`lpstat -e`), prints a PDF to it driverless, and the printer receives the
# job. The drivers for older printers are installed, and the settings app is there.
#
#   nix build .#checks.x86_64-linux.sos-printing -L      (part of make pi4-test-fast)
{ pkgs }:
pkgs.testers.runNixOSTest {
  # VMs, not systemd-nspawn containers (tried 2026-12-14, on the phone: discovery passed in 1 s):
  # in a container the store is owned by a mapped user, and CUPS refuses its own helpers there
  # ("insecure permissions": the D-Bus notifier, retried in a tight loop; filters and backends get
  # the same check), so nothing prints. KVM on the Pi.
  imports = [ ./lib/test-defaults.nix ]; # (no documentation in the test VMs: faster, same checks)
  name = "sos-printing";

  nodes.printer = {
    # Announces the printer + its address, like a real one (before 26.11: publish = { enable = true;
    # userServices = true; }, which implied addresses).
    services.avahi = { enable = true; settings.publish = { disable-publishing = false; disable-user-service-publishing = false; publish-addresses = true; }; openFirewall = true; };
    networking.firewall.allowedTCPPorts = [ 631 ];
    systemd.services.ippeveprinter = {
      wantedBy = [ "multi-user.target" ];
      after = [ "avahi-daemon.service" ];
      # -k: keep each job's document in /var/spool/ipp (what the test checks). -K: where it keeps its
      # self-signed TLS certificate (CUPS prints over IPPS when the printer offers it, like real ones).
      serviceConfig.ExecStart = "${pkgs.cups}/bin/ippeveprinter -k -K /var/lib/ipp -d /var/spool/ipp -p 631 -f application/pdf,image/pwg-raster,image/urf \"Office Printer\"";
      serviceConfig.StateDirectory = "ipp";
      preStart = "mkdir -p /var/spool/ipp";
    };
  };

  nodes.machine = {
    imports = [ ../modules/printing.nix ];
    sos.printing.enable = true;
    environment.systemPackages = [ pkgs.ghostscript ];
  };

  globalTimeout = 1200; # the whole test, about twice a passing run (round 11; the default: 1 h)
  testScript = ''
    ${builtins.readFile ./lib/limits.py}
    start_all()
    printer.wait_for_unit("ippeveprinter.service")
    machine.wait_for_unit("cups.socket")

    with subtest("the Wi-Fi printer shows up by itself (mDNS, driverless)"):
        machine.wait_until_succeeds("lpstat -e | grep -q Office_Printer", timeout=90)

    with subtest("a PDF prints to it, nothing set up"):
        machine.succeed("gs -q -o /tmp/page.pdf -sDEVICE=pdfwrite -c '/Helvetica findfont 24 scalefont setfont 72 720 moveto (sos printing) show showpage'")
        machine.wait_until_succeeds("lpstat -v Office_Printer", timeout=120)  # the queue cups-browsed adds (what apps list)
        machine.succeed("lp -d Office_Printer /tmp/page.pdf")
        printer.wait_until_succeeds("ls /var/spool/ipp | grep -q .", timeout=90)
        machine.wait_until_succeeds("! lpstat -o | grep -q Office_Printer", timeout=90)  # the job finished

    with subtest("drivers for older printers, the settings app, USB (ipp-usb)"):
        machine.succeed("lpinfo -m | grep -qi gutenprint")
        machine.succeed("lpinfo -m | grep -qi brlaser")
        machine.succeed("command -v system-config-printer")
        machine.succeed("systemctl cat ipp-usb.service >/dev/null")
  '';
}
