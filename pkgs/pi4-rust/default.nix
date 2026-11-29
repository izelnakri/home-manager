# The Pi's Rust tools (see Cargo.toml): bt-access, viture-core (+ C header), the mock VITURE SDK.
# `cargo test` (unit tests + the mock-SDK end-to-end test) runs in the build, also when
# cross-compiling to the Pi if the build machine can run aarch64 binaries; else `checks.*`.
#
# vitureSdk: directory holding VITURE's libglasses.so (XRLinuxDriver's libs), baked in as the
# default SDK path; $VITURE_SDK_PATH overrides it at runtime.
{ lib, rustPlatform, stdenv, vitureSdk ? null }:
rustPlatform.buildRustPackage {
  pname = "pi4-rust";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Cargo.toml ./Cargo.lock ./rustfmt.toml ./crates ];
  };
  cargoLock.lockFile = ./Cargo.lock;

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
    # buildRustPackage installs cdylibs/staticlibs from the release dir into lib/.
    ls $out/lib
  '';

  meta = {
    description = "Raspberry Pi 4 image tools: Bluetooth access (bt-access) and VITURE head tracking for Monado";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "bt-access";
  };
}
