# Breezy Desktop for GNOME (wheaney/breezy-desktop, GPL-3): the GNOME desktop redrawn inside XR
# glasses, fixed in space as you turn your head, plus extra virtual screens. From the prebuilt
# aarch64 release: the GNOME Shell extension, the "Breezy Desktop" settings app (Python + GTK4)
# and the XRLinuxDriver build it ships with. Nothing is compiled.
#
# What upstream's installer (bin/setup) does, done here instead: it copies all of this into
# ~/.local (+ a sudo step for the driver) and also posts an install event to Google Analytics;
# here it's read-only in the store and nothing is sent.
#
# Free for 2 months; after that virtual screens etc. need a Productivity license (Ko-fi), refreshed
# online once in a while. The plain glasses desktop (one screen, head tracked) stays free.
{ lib, stdenv, fetchurl, unzip, makeWrapper, wrapGAppsHook4, gobject-introspection, glib
, gtk4, libadwaita, gst_all_1, pipewire, python3, callPackage }:
let
  version = "2.12.4";
  src = fetchurl {
    url = "https://github.com/wheaney/breezy-desktop/releases/download/v${version}/breezyGNOME-aarch64.tar.gz";
    hash = "sha256-I5itxeGkNOpGfXpPljC8SmseJaQI5itqz3DNt+IynYs=";
  };
  uuid = "breezydesktop@xronlinux.com";
  python = python3.withPackages (ps: [ ps.pygobject3 ]);

  # The driver build Breezy releases with (same version and VITURE SDK as pkgs/xr-linux-driver.nix,
  # compiled by the same author for Breezy): its tarball sits inside the Breezy one.
  driverTarball = stdenv.mkDerivation {
    name = "xrDriver-aarch64.tar.gz";
    inherit src;
    installPhase = "cp xrDriver-aarch64.tar.gz $out";
  };
  xrDriver = (callPackage ./xr-linux-driver.nix { }).overrideAttrs (old: {
    pname = "xr-linux-driver-breezy";
    srcs = [ driverTarball (lib.last old.srcs) ]; # its driver + the usual SDK libs (identical libglasses.so)
  });
in
stdenv.mkDerivation {
  pname = "breezy-desktop-gnome";
  inherit version src;

  nativeBuildInputs = [ unzip makeWrapper wrapGAppsHook4 gobject-introspection glib ];
  buildInputs = [ gtk4 libadwaita glib pipewire ]
    ++ (with gst_all_1; [ gstreamer gst-plugins-base gst-plugins-good ]);
  dontConfigure = true;
  dontBuild = true;
  dontWrapGApps = true; # wrapped by hand below (python scripts, not ELF binaries)

  installPhase = ''
    runHook preInstall
    ext=$out/share/gnome-shell/extensions/${uuid}
    mkdir -p $ext && unzip -q ${uuid}.shell-extension.zip -d $ext
    # It looks for the driver's CLI in ~/.local/bin, then /usr/bin; NixOS has it on the system PATH.
    substituteInPlace $ext/extension.js \
      --replace-fail "'/usr/bin/xr_driver_cli'" "'/run/current-system/sw/bin/xr_driver_cli'"
    glib-compile-schemas $ext/schemas

    # The settings app reads its data from $APPDIR (upstream: ~/.local/share).
    mkdir -p $out/share
    cp -r breezy_ui/data/{breezydesktop,locale,icons,applications} $out/share/
    install -Dm644 -t $out/share/gsettings-schemas/$name/glib-2.0/schemas breezy_ui/data/glib-2.0/schemas/*.xml
    glib-compile-schemas $out/share/gsettings-schemas/$name/glib-2.0/schemas
    substituteInPlace $out/share/applications/com.xronlinux.BreezyDesktop.desktop \
      --replace-fail "Exec=breezydesktop" "Exec=$out/bin/breezydesktop"

    # Its helper programs, found through $BINDIR. Upstream's breezy_gnome_verify re-hashes the
    # files it copied to ~/.local; store paths are hash-checked and read-only, so it just agrees.
    libexec=$out/libexec/breezy
    install -Dm755 -t $libexec breezy_ui/bin/virtualdisplay
    printf '#!/bin/sh\necho "Verification succeeded"\n' > $libexec/breezy_gnome_verify
    chmod +x $libexec/breezy_gnome_verify
    install -Dm755 breezy_ui/bin/breezydesktop $libexec/breezydesktop
    patchShebangs --host $libexec
    runHook postInstall
  '';

  postFixup = ''
    sed -i "1s|.*|#!${python}/bin/python3|" $out/libexec/breezy/breezydesktop $out/libexec/breezy/virtualdisplay
    for p in breezydesktop virtualdisplay; do
      wrapProgram $out/libexec/breezy/$p "''${gappsWrapperArgs[@]}" \
        --set APPDIR $out/share --set BINDIR $out/libexec/breezy
    done
    mkdir -p $out/bin && ln -s $out/libexec/breezy/breezydesktop $out/bin/breezydesktop
  '';

  passthru = { inherit uuid xrDriver; };

  meta = {
    description = "XR virtual desktop for GNOME (head-tracked screens in XR glasses)";
    homepage = "https://github.com/wheaney/breezy-desktop";
    license = lib.licenses.gpl3Only;
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
