# herdr 0.9.5, the omnibook's version (nixpkgs 26.11 builds it from source: Rust +
# Zig 0.16, heavy to cross-compile for the Pi). Upstream's release binaries are static: the
# Pi gets the official aarch64 one as is (no libraries, no compiling). x86_64 for the test VM.
{ lib, stdenvNoCC, fetchurl }:
let
  version = "0.9.5";
  bins = {
    aarch64-linux = { name = "herdr-linux-aarch64"; hash = "sha256-F9dTby2lCFlSNoDvJ53/ysjkojX05G/o2mwuxEFBiXw="; };
    x86_64-linux = { name = "herdr-linux-x86_64"; hash = "sha256-FNnovItKngEY13wyJm921GHwm0A0LrI3UpYL2J9Zkp0="; };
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
