# XRLinuxDriver (wheaney/XRLinuxDriver, GPL-3) + VITURE's closed SDK (libglasses.so), from the
# prebuilt release (no compilation: patchelf only). aarch64 (Pi) and x86_64 (laptops).
{ lib, stdenv, fetchurl, autoPatchelfHook, makeWrapper, libevdev, json_c, curl, openssl, libusb1
, wayland, systemd, coreutils, gnugrep, gnused, gawk, util-linux, jq, procps }:
let
  version = "2.11.9";
  release = "https://github.com/wheaney/XRLinuxDriver/releases/download/v${version}";
  hashes = {
    aarch64 = { driver = "sha256-wdDpldzMzrt52FjV20ubR9dSqskY7gGcEZ4rvgDxTAI="; libs = "sha256-XRW0ps9lawMwb2MhFCtb9jCGkvvbhABTrlHz7fjHmzg="; };
    x86_64 = { driver = "sha256-FlVgITW7Imievj2LDfOJLc05p4sEJAwwmOYqzLz/Xx8="; libs = "sha256-bger4PQd4A+6NjhFic0bh43Eem2NOX9l8TUZqCfo+8I="; };
  };
  arch = stdenv.hostPlatform.parsed.cpu.name;
  h = hashes.${arch} or (throw "xr-linux-driver: no prebuilt release for ${arch}");
in
stdenv.mkDerivation {
  pname = "xr-linux-driver";
  inherit version;
  srcs = [
    (fetchurl { url = "${release}/xrDriver-${arch}.tar.gz"; hash = h.driver; })
    (fetchurl { url = "${release}/xrDriver-libs-${arch}.tar.gz"; hash = h.libs; })
  ];
  sourceRoot = ".";
  nativeBuildInputs = [ autoPatchelfHook makeWrapper ];
  # libudev from the system's systemd (already built) instead of the separate systemdLibs.
  buildInputs = [ libevdev json_c curl openssl libusb1 wayland (lib.getLib systemd) stdenv.cc.cc.lib ]
    ++ lib.optional stdenv.hostPlatform.isx86_64 stdenv.cc.cc.lib; # libatomic for libGlassSDK
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 xr_driver/bin/xrDriver $out/bin/xrDriver
    # libglasses = VITURE One/Pro/Lite SDK (also what Monado's VITURE driver loads).
    # libGlassSDK = RayNeo's SDK, linked by the x86_64 xrDriver only.
    # libcarina_vio + OpenCV are only for the 6DoF VITURE Beast camera tracking (100 MB): left out.
    install -Dm755 xr_driver_lib/libglasses.so $out/lib/libglasses.so
    if [ -e xr_driver_lib/libGlassSDK.so ]; then
      install -Dm755 xr_driver_lib/libGlassSDK.so $out/lib/libGlassSDK.so
    fi
    install -Dm755 xr_driver/bin/xr_driver_cli $out/libexec/xr_driver_cli
    makeWrapper $out/libexec/xr_driver_cli $out/bin/xr_driver_cli \
      --prefix PATH : ${lib.makeBinPath [ coreutils gnugrep gnused gawk util-linux systemd jq curl procps ]}
    install -Dm644 -t $out/lib/udev/rules.d xr_driver/udev/70-*.rules
    runHook postInstall
  '';
  meta = {
    description = "User-space driver for XR glasses (VITURE, XREAL, Rokid, RayNeo): head tracking";
    homepage = "https://github.com/wheaney/XRLinuxDriver";
    license = [ lib.licenses.gpl3Only lib.licenses.unfreeRedistributable ];
    platforms = [ "aarch64-linux" "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
