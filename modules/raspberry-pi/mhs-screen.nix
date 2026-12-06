# MHS SPI screen on the GPIO header (default: MHS-3.5", 480x320, ILI9486 + resistive touch) with
# a status dashboard on it: plug the screen in, boot, done.
#
#   pi4.screen.enable = true;            (on in the default image)
#   pi4.screen.model = "mhs35";          mhs35 | mhs35ips | mhs395 | mhs35b | mhs32 | mhs24
#
# Driver: the vendor's (goodtft LCD-show, newest: Mar 2024 "modify touch driver dtb") settings
# and init sequence, as a device-tree overlay for the mainline DTB. U-Boot hands Linux the
# generation's own DTB (useGenerationDeviceTree), so config.txt overlays would never apply;
# this one is merged at build time, then the kernel's fbtft driver (fb_ili9486/fb_ili9340)
# turns the panel into a plain framebuffer, /dev/fbN.
#
# It stays out of everything else's way:
# - A framebuffer is not a DRM card: Hyprland, wayvnc, Sunshine and the tty1 launcher (which
#   lists DRM cards with connectors) never see it. The DRM driver for the same chip (`ili9486`,
#   it also matches "spi:ili9486") is blacklisted, so it can't race fbtft and become a card.
# - sos-dashboard moves the text console off the panel when it starts (HDMI keeps its console).
# - The touch layer (ADS7846) is hidden from libinput, so touching the panel doesn't click on
#   the HDMI desktop.
# - Pins: SPI0 (GPIO 7-11), DC/reset GPIO 24/25 (3.2": 22/27), touch IRQ GPIO 17. Nothing
#   else in this image uses them.
#
# The dashboard (pkgs/sos-rust/crates/sos-dashboard) starts when the panel's framebuffer appears
# (udev) and runs as an unprivileged throwaway user. Logs: journalctl -u sos-dashboard.
#
# Last command per user: a zsh preexec hook writes each command line's first 200 characters
# to /run/sos-dashboard/last/<user> (RAM only, gone at reboot), which the dashboard shows under the
# user. The directory is sticky + setgid "sos-dashboard-last": the files are 0640 group sos-dashboard-last, so only
# the dashboard can read them, and the hook writes only a regular file it owns (never a file
# or symlink someone else planted). Off: pi4.screen.showCommands = false.
{ config, lib, pkgs, ... }:
let
  cfg = config.pi4.screen;
  tools = pkgs.callPackage ../../pkgs/sos-rust { };

  # Vendor values from LCD-show/usr/<model>-overlay.dtb (decompiled). init: fbtft's format,
  # 0x1000000|cmd starts a command, 0x2000000|ms sleeps, plain values are data bytes.
  mhs35Init = "0x10000f1 0x36 0x04 0x00 0x3c 0x0f 0x8f 0x10000f2 0x18 0xa3 0x12 0x02 0xb2 0x12 0xff 0x10 0x00 0x10000f8 0x21 0x04 0x10000f9 0x00 0x08 0x1000036 0x08 0x10000b4 0x00 0x10000c1 0x41 0x10000c5 0x00 0x91 0x80 0x00 0x10000e0 0x0f 0x1f 0x1c 0x0c 0x0f 0x08 0x48 0x98 0x37 0x0a 0x13 0x04 0x11 0x0d 0x00 0x10000e1 0x0f 0x32 0x2e 0x0b 0x0d 0x05 0x47 0x75 0x37 0x06 0x10 0x03 0x24 0x20 0x00 0x100003a 0x55 0x1000011 0x1000036 0x28 0x20000ff 0x1000029";
  models = {
    mhs35 = { chip = "ili9486"; speed = 115000000; dc = 24; reset = 25; touch = true; init = mhs35Init; };
    mhs35b = { chip = "ili9486"; speed = 150000000; dc = 24; reset = 25; touch = false; init = mhs35Init; };
    mhs35ips = {
      chip = "ili9486"; speed = 115000000; dc = 24; reset = 25; touch = true;
      init = "0x1000011 0x20000ff 0x1000036 0x28 0x100003a 0x55 0x10000f0 0xc3 0x10000f0 0x96 0x10000b4 0x01 0x10000b7 0xc6 0x10000c0 0x80 0x45 0x10000c1 0x13 0x10000c2 0xa7 0x10000c5 0x0a 0x10000e8 0x40 0x8a 0x00 0x00 0x29 0x19 0xa5 0x33 0x10000e0 0xd0 0x08 0x0f 0x06 0x06 0x33 0x30 0x33 0x47 0x17 0x13 0x13 0x2b 0x31 0x10000e1 0xd0 0x0a 0x11 0x0b 0x09 0x07 0x2f 0x33 0x47 0x38 0x15 0x16 0x2c 0x32 0x10000f0 0x3c 0x10000f0 0x69 0x20000ff 0x1000021 0x1000029";
    };
    mhs395 = {
      chip = "ili9486"; speed = 115000000; dc = 24; reset = 25; touch = true;
      init = "0x10000f0 0xc3 0x10000f0 0x96 0x1000036 0x68 0x100003a 0x05 0x10000b0 0x80 0x10000b6 0x20 0x02 0x10000b5 0x02 0x02 0x00 0x04 0x10000b1 0x80 0x10 0x10000b4 0x00 0x10000b7 0xc6 0x10000c5 0x5d 0x10000e4 0x31 0x10000e8 0x40 0x8a 0x00 0x00 0x29 0x19 0xa5 0x33 0x10000c2 0x10000a7 0x10000e0 0xf0 0x09 0x13 0x12 0x12 0x2b 0x3c 0x44 0x4b 0x1b 0x18 0x17 0x1d 0x21 0x10000e1 0xf0 0x09 0x13 0x0c 0x0d 0x27 0x3b 0x44 0x4d 0x0b 0x17 0x17 0x1d 0x21 0x1000036 0xec 0x10000f0 0x3c 0x10000f0 0x69 0x1000013 0x1000011 0x1000029";
    };
    mhs32 = { chip = "ili9340"; speed = 125000000; dc = 22; reset = 27; touch = true; init = null; };
    mhs24 = {
      chip = "ili9340"; speed = 125000000; dc = 24; reset = 25; touch = true;
      init = "0x10000cf 0x00 0xaa 0xe0 0x10000ed 0x67 0x03 0x12 0x81 0x10000e8 0x85 0x11 0x78 0x10000cb 0x39 0x2c 0x00 0x34 0x02 0x10000f7 0x20 0x10000ea 0x00 0x00 0x10000c0 0x21 0x10000c1 0x11 0x10000c5 0x24 0x3c 0x10000c7 0xb7 0x1000036 0x88 0x100003a 0x55 0x10000f2 0x00 0x1000026 0x01 0x10000b7 0x06 0x10000e0 0x0f 0x1b 0x19 0x0c 0x0d 0x07 0x44 0xa9 0x2f 0x08 0x0d 0x03 0x10 0x0b 0x00 0x10000e1 0x00 0x24 0x26 0x03 0x12 0x08 0x3c 0x56 0x50 0x07 0x12 0x0c 0x2f 0x34 0x0f 0x1000011 0x20000ff 0x1000029 0x100002c";
    };
  };
  m = models.${cfg.model};

  # Mainline labels (bcm2711-rpi-4-b.dtb is built with symbols): spi = SPI0, spi0_gpio7 = its
  # pins (CE1, CE0, MISO, MOSI, SCLK on GPIO 7-11). gpios: <&gpio N flags>, 1 = active low.
  overlay = ''
    /dts-v1/;
    /plugin/;

    / {
      compatible = "brcm,bcm2711";

      fragment@0 {
        target = <&spi>;
        __overlay__ {
          status = "okay";
          pinctrl-names = "default";
          pinctrl-0 = <&spi0_gpio7>;
          /* Chip selects as GPIOs (CE0 = GPIO 8: display, CE1 = GPIO 7: touch; active low).
             Without them the mainline driver converts its native chip selects by looking up
             the GPIO controller under its Pi 1-3 name ("pinctrl-bcm2835"); on the Pi 4 it's
             "pinctrl-bcm2711", so device setup defers forever: "can't setup spi0.0, status
             -517", no panel driver, a white screen (seen on the real Pi). */
          cs-gpios = <&gpio 8 1>, <&gpio 7 1>;
          #address-cells = <1>;
          #size-cells = <0>;

          display@0 {
            compatible = "ilitek,${m.chip}";
            reg = <0>;
            spi-max-frequency = <${toString m.speed}>;
            txbuflen = <32768>;
            rotate = <${toString cfg.rotate}>;
            /* The vendor's "bgr = <0>": fbtft only checks that bgr exists, so BGR is on. */
            bgr;
            fps = <30>;
            buswidth = <8>;
            regwidth = <16>;
            reset-gpios = <&gpio ${toString m.reset} 1>;
            dc-gpios = <&gpio ${toString m.dc} 0>;
            ${lib.optionalString (m.init != null) "init = <${m.init}>;"}
          };
          ${lib.optionalString m.touch ''
            touch@1 {
              compatible = "ti,ads7846";
              reg = <1>;
              spi-max-frequency = <2000000>;
              interrupt-parent = <&gpio>;
              interrupts = <17 2>; /* GPIO 17, falling edge */
              pendown-gpio = <&gpio 17 1>;
              ti,x-plate-ohms = /bits/ 16 <60>;
              ti,pressure-max = /bits/ 16 <255>;
            };
          ''}
        };
      };
    };
  '';
in
{
  options.pi4.screen = {
    enable = lib.mkEnableOption "the MHS SPI screen on the GPIO header, with the sos-dashboard dashboard";
    model = lib.mkOption {
      type = lib.types.enum (lib.attrNames models);
      default = "mhs35";
      description = ''
        Which MHS board (printed on its back): mhs35 = MHS-3.5" (most common), mhs35ips,
        mhs395 = 3.95", mhs35b (no touch), mhs32 = 3.2", mhs24 = 2.4".
      '';
    };
    rotate = lib.mkOption {
      type = lib.types.enum [ 0 90 180 270 ];
      default = 90;
      description = "Panel rotation: 90 = landscape (480x320), 270 = landscape flipped, 0/180 = portrait.";
    };
    name = lib.mkOption {
      type = lib.types.str;
      default = "izels-pi4";
      description = "Name shown at the top of the dashboard.";
    };
    showCommands = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Show each logged-in user's last shell command (zsh) on the dashboard.";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.deviceTree.overlays = [
      {
        name = "mhs-screen-${cfg.model}";
        filter = "bcm2711-rpi-4-b.dtb";
        dtsText = overlay;
      }
    ];

    # The DRM driver for the same chip also matches the panel's SPI id: keep it from binding
    # (it would make the panel a DRM card that Hyprland's launcher picks up). fbtft drives it.
    boot.blacklistedKernelModules = [ "ili9486" ];
    # Its driver in the initrd: the panel is set up ~3 s after the kernel starts (it showed the
    # boot's progress then, the console) instead of staying white until the system's own module
    # loading at ~16 s. Both chips' drivers: only the one for this panel binds.
    boot.initrd.kernelModules = [ "spi_bcm2835" "fb_ili9486" "fb_ili9340" ];

    services.udev.extraRules = ''
      # SPI panel framebuffer appears -> start the dashboard on it.
      SUBSYSTEM=="graphics", KERNEL=="fb[0-9]*", ATTR{name}=="fb_ili9486|fb_ili9340", TAG+="systemd", ENV{SYSTEMD_WANTS}+="sos-dashboard.service"
      # The panel's touch layer: not an input for the HDMI desktop.
      SUBSYSTEM=="input", ATTRS{name}=="ADS7846 Touchscreen", ENV{LIBINPUT_IGNORE_DEVICE}="1"
    '';

    environment.systemPackages = [ tools ]; # sos-dashboard --print --once: the same data as text

    users.groups.sos-dashboard-last = { }; # readers of users' last commands (the dashboard)
    systemd.tmpfiles.rules = lib.mkIf cfg.showCommands [
      "d /run/sos-dashboard 0755 root root -"
      # 3733: sticky (only your own file) + setgid (files get group sos-dashboard-last); not listable.
      "d /run/sos-dashboard/last 3733 root sos-dashboard-last -"
    ];
    programs.zsh.interactiveShellInit = lib.mkIf cfg.showCommands ''
      # sos-dashboard: your last command on the Pi's screen (first 200 chars, RAM only).
      _sos_dashboard_preexec() {
        local f=/run/sos-dashboard/last/$USERNAME
        [[ -d /run/sos-dashboard/last && ! -L $f ]] || return 0
        if [[ ! -e $f ]]; then
          ( umask 027; : >| $f ) 2>/dev/null || return 0
        fi
        [[ -f $f && -O $f ]] || return 0 # someone else's file: never write into it
        print -r -- "''${1[1,200]}" >| $f 2>/dev/null
      }
      autoload -Uz add-zsh-hook && add-zsh-hook preexec _sos_dashboard_preexec
    '';

    systemd.services.sos-dashboard = {
      description = "Status dashboard on the SPI screen (${cfg.model})";
      after = [ "dbus.service" "systemd-logind.service" ];
      # Started by udev when the panel shows up; nothing to do without one.
      serviceConfig = {
        ExecStart = "${tools}/bin/sos-dashboard --name ${lib.escapeShellArg cfg.name}";
        Restart = "on-failure";
        RestartSec = 5;
        # Devices on the Pi's own hotspot count as "hotspot" in the remote rows (remote.nix).
        Environment = lib.optional ((config.sos.hotspot.address or null) != null) "SOS_DASHBOARD_HOTSPOT=${config.sos.hotspot.address}";
        DynamicUser = true;
        SupplementaryGroups = [ "video" "sos-dashboard-last" ]; # /dev/fbN, users' last commands
        # Read-only view of the system; it only writes to the framebuffer.
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateNetwork = false; # reads interface addresses
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_NETLINK" ];
        SystemCallArchitectures = "native";
        MemoryDenyWriteExecute = true;
        LockPersonality = true;
        RestrictRealtime = true;
        Nice = 10;
      };
    };
  };
}
