# The Fairphone 6's kernel: milos-mainline (Fairphone's mainline Linux for the SM7635 "milos" SoC,
# maintained by Fairphone's Luca Weiss, being upstreamed), the tag postmarketOS ships
# (linux-postmarketos-qcom-milos 7.3.7), with its config (./kernel.config: postmarketOS's, and this
# repo's changes marked "sos:"). Built with clang/LLVM as postmarketOS does: the config is theirs,
# the one that boots on the phone, and its kernel CFI needs clang.
#
# Imported, not callPackage'd: linuxPackagesFor overrides it with linuxManualConfig's own arguments.
# (The boot image gzips its Image: modules/fairphone/fp6.nix, sos-fp6-bootimg.)
{ linuxManualConfig, fetchFromGitHub, llvmPackages, buildPackages, writeShellScript, ccache
, useCcache ? false # (modules/fairphone/fp6.nix: sos.fp6.kernelCcache)
, extraConfig ? "" # (sos.fp6.kernelExtraConfig: tests/fp6-host.nix adds QEMU's devices)
, wakeOnTexts ? false # (sos.fp6.kernelWakeOnTexts: ./patches/wake)
}:
let
  llvm = llvmPackages;
  host = buildPackages.llvmPackages; # (the build machine's: the kernel's helper programs)
  clang = "${llvm.clang-unwrapped}/bin/clang";
  # The compiler cache (hosts/izels-pi4: programs.ccache, in the build sandbox): only where its
  # directory is there and writable, so the same package builds anywhere else, just uncached.
  cachedClang = writeShellScript "fp6-clang" ''
    if [ -w /var/cache/ccache ]; then
      export CCACHE_DIR=/var/cache/ccache CCACHE_UMASK=007 CCACHE_COMPRESS=1 CCACHE_MAXSIZE=8G
      export CCACHE_SLOPPINESS=random_seed,time_macros CCACHE_BASEDIR="$NIX_BUILD_TOP"
      exec ${ccache}/bin/ccache ${clang} "$@"
    fi
    exec ${clang} "$@"
  '';
in
linuxManualConfig {
  version = "7.3.7-milos";
  modDirVersion = "7.3.7"; # (make kernelrelease: no LOCALVERSION, LOCALVERSION_AUTO off)
  src = fetchFromGitHub {
    owner = "milos-mainline";
    repo = "linux";
    rev = "v7.3.7-milos";
    hash = "sha256-3TEUbjctFC53cEjLRmDfAJ/+Jq84BmURiSh5vwKsDWc=";
  };
  # The microphone's codec (WCD9378): Jorijn van der Graaf's driver (v2, in review upstream) and
  # its device-tree nodes (the SoundWire buses, the codec, the capture dai-link), the 12 commits of
  # his milos-linux "mic" branch and two fixes from his combined-stable (a reset when probed again;
  # q6dsp-lpass-clocks' drvdata), cherry-picked onto v7.3.7-milos (all apply clean, 2026-12-13).
  # Not his card renames: our UCM and topology use milos-mainline's name. ROADMAP.md #2.
  # Then, with wakeOnTexts, ./patches/wake: texts and calls outside IMS wake the phone (QRTR data
  # from QMI's WMS and voice services; ROADMAP.md, "Calls and texts on every network").
  kernelPatches = map (f: { name = builtins.baseNameOf f; patch = f; })
    (map (n: ./patches/audio + "/${n}") (builtins.attrNames (builtins.readDir ./patches/audio))
    ++ (if wakeOnTexts then map (n: ./patches/wake + "/${n}") (builtins.attrNames (builtins.readDir ./patches/wake)) else [ ]));
  # The phone's config; a test VM's appends lines (the last of a symbol wins; `make oldconfig`
  # gives the rest of what they enable its default).
  configfile = if extraConfig == "" then ./kernel.config
    else builtins.toFile "kernel-vm.config" (builtins.readFile ./kernel.config + extraConfig);
  # The config read at evaluation (NixOS's kernel option checks): a file in this repo, so a plain
  # read, nothing built to evaluate.
  allowImportFromDerivation = true;
  stdenv = llvm.stdenv;
  # Every tool named (the last of each on make's command line wins over nixpkgs' own): LLVM=1 alone
  # found no ld.lld/llvm-ar (llvmPackages.stdenv links with GNU binutils), and the helper programs
  # (scripts/basic/fixdep) went to the build machine's GCC, which failed: "cannot find 'ld'".
  extraMakeFlags = [
    "LLVM=1"
    # The bare clang for the kernel itself: it builds freestanding, and the Nix wrapper adds
    # -nostdlibinc, which the kernel's -Werror rejects ("argument unused during compilation").
    # Was: "CC=${llvm.clang}/bin/clang"
    "CC=${if useCcache then cachedClang else clang}"
    "LD=${llvm.lld}/bin/ld.lld"
    "AR=${llvm.llvm}/bin/llvm-ar"
    "NM=${llvm.llvm}/bin/llvm-nm"
    "OBJCOPY=${llvm.llvm}/bin/llvm-objcopy"
    "OBJDUMP=${llvm.llvm}/bin/llvm-objdump"
    "READELF=${llvm.llvm}/bin/llvm-readelf"
    "STRIP=${llvm.llvm}/bin/llvm-strip"
    "HOSTCC=${host.clang}/bin/clang"
    "HOSTCXX=${host.clang}/bin/clang++"
    "HOSTLD=${host.lld}/bin/ld.lld"
    "HOSTAR=${host.llvm}/bin/llvm-ar"
    # With LLVM=1 the kernel links its helpers with -fuse-ld=lld: where clang finds ld.lld (its Nix
    # wrapper only knows GNU ld). The wrapped one, which records where libraries are: with the bare
    # one, certs/extract-cert ran without libcrypto ("cannot open shared object file"), 87 min in.
    # Was: "HOSTLDFLAGS=-B${host.lld}/bin"
    "HOSTLDFLAGS=-B${host.bintools}/bin"
  ];
}
