# The Pi's Rust tools (see Cargo.toml): bt-access, sos-dashboard, viture-core (+ C header), the mock
# VITURE SDK.
# `cargo test` (unit tests + the mock-SDK end-to-end test) runs in the build, also when
# cross-compiling to the Pi if the build machine can run aarch64 binaries; else `checks.*`.
#
# vitureSdk: directory holding VITURE's libglasses.so (XRLinuxDriver's libs), baked in as the
# default SDK path; $VITURE_SDK_PATH overrides it at runtime.
#
# withWayland: sos-dashboard --wayland (a window: the Fairphone's dashboard), off for the Pi.
{ lib, rustPlatform, stdenv, makeWrapper, fetchzip, wayland, libxkbcommon, vitureSdk ? null, withWayland ? false }:
let
  # sos-dashboard's font: JetBrains Mono's official release (fixed-output download, architecture-
  # independent). nixpkgs builds it from source (fontmake, Qt, gstreamer...), which for the
  # Pi's cross build isn't in the binary cache: hours of compiling for two font files.
  dashFonts = fetchzip {
    url = "https://github.com/JetBrains/JetBrainsMono/releases/download/v2.304/JetBrainsMono-2.304.zip";
    hash = "sha256-rv5A3F1zdcUJkmw09st1YxmEIkIoYJaMYGyZjic8jfc=";
    stripRoot = false;
  };
in
rustPlatform.buildRustPackage {
  pname = "sos-rust";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Cargo.toml ./Cargo.lock ./rustfmt.toml ./crates ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  buildFeatures = lib.optionals withWayland [ "sos-dashboard/wayland" ];
  nativeBuildInputs = [ makeWrapper ];

  env = lib.optionalAttrs (vitureSdk != null) {
    VITURE_SDK_DEFAULT_PATH = "${vitureSdk}/lib/libglasses.so";
  };

  # The mock must exist before the integration test loads it.
  preCheck = ''
    cargo build --offline -j $NIX_BUILD_CORES -p viture-sdk-mock --target-dir target
    export VITURE_MOCK_SDK=$(realpath "$(find target -name libglasses_mock.so | head -1)")
  '';
  # The pty test needs /bin/sh; the sandbox has it.

  postInstall = ''
    install -Dm644 crates/viture-core/include/viture_core.h $out/include/viture_core.h
    wrapProgram $out/bin/sos-dashboard \
      --set-default SOS_DASHBOARD_FONT ${dashFonts}/fonts/ttf/JetBrainsMono-Regular.ttf \
      --set-default SOS_DASHBOARD_FONT_BOLD ${dashFonts}/fonts/ttf/JetBrainsMono-Bold.ttf${lib.optionalString withWayland " \\
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [ wayland libxkbcommon ]}"}
    # buildRustPackage installs cdylibs/staticlibs from the release dir into lib/.
    ls $out/lib
  '';

  meta = {
    description = "Raspberry Pi 4 image tools: Bluetooth access (bt-access), the SPI screen dashboard (sos-dashboard) and VITURE head tracking for Monado";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "bt-access";
  };
}
