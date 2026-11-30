# herdr 0.9.3, the same version as the omnibook (pkgs/herdr.nix builds it from source: Rust +
# Zig 0.16, heavy to cross-compile for the Pi). Upstream's release binaries are static: the
# Pi gets the official aarch64 one as is (no libraries, no compiling). x86_64 for the test VM.
{ lib, stdenvNoCC, fetchurl }:
let
  version = "0.9.3";
  bins = {
    aarch64-linux = { name = "herdr-linux-aarch64"; hash = "sha256-TeeqPiVniBLpKWDeZPfCqqG8ofD4CjxeVZg34jHh9cA="; };
    x86_64-linux = { name = "herdr-linux-x86_64"; hash = "sha256-GKjcZfHC+khYhDRDVt6hz9kRxvBs9G+njhk/QIf026c="; };
  };
  bin = bins.${stdenvNoCC.hostPlatform.system};
in
stdenvNoCC.mkDerivation {
  pname = "herdr";
  inherit version;
  src = fetchurl {
    url = "https://github.com/herdrdev/herdr/releases/download/v${version}/${bin.name}";
    inherit (bin) hash;
  };
  dontUnpack = true;
  installPhase = "install -Dm755 $src $out/bin/herdr";
  meta = {
    description = "Terminal multiplexer for coding agents (official static release binary)";
    homepage = "https://herdr.dev";
    platforms = lib.attrNames bins;
    mainProgram = "herdr";
  };
}
