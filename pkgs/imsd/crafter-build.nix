# Crafter.Build: the C++26-modules build system imsd is built with (Catcrafts, LGPL-3.0-only).
# Bootstrapped the way upstream does (build.sh: clang/libc++, `import std`, glslang linked in), with
# LLVM 23 as upstream's Flatpak (23.1.2 there). What the sandbox can't do is done beforehand:
# glslang (build.sh clones it) comes from nixpkgs' pinned source; std.cppm (build.sh assumes
# /usr/share/libc++) is libc++'s from the store (both through build.sh's overrides, our patch, sent
# upstream); -march/-mtune "native" become a portable baseline.
# At run time the wrapper hands crafter-build the same clang, lld and libc++ (it finds them on PATH
# and in CRAFTER_BUILD_LIBCXX_DIR), so what it builds is built like this. The wrapper is a derivation
# of its own: a change to it is seconds, not the ~40 min compile of crafter-build itself.
{ lib, stdenvNoCC, runCommand, fetchgit, symlinkJoin, llvmPackages_latest, cmake, python3, glslang, makeWrapper, patchelf }:
let
  llvm = llvmPackages_latest;
  # (clang-scan-deps: the module dependency scanner it runs before compiling a project; clang-tools
  # has it wrapped like the compiler, seeing the same headers.)
  toolPath = lib.makeBinPath [ llvm.libcxxClang llvm.clang-tools llvm.lld llvm.llvm ];
  # libc++ as one prefix, as crafter-build expects it (include/c++/v1, lib, share/libc++/v1/std.cppm):
  # nixpkgs splits the headers (dev) from the library and the module source (out).
  libcxxRoot = symlinkJoin { name = "libcxx-root-${llvm.libcxx.version}"; paths = [ llvm.libcxx llvm.libcxx.dev ]; };

  unwrapped = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "crafter-build-unwrapped";
    version = "6.5.0";

    src = fetchgit {
      url = "https://forgejo.catcrafts.net/Catcrafts/Crafter.Build.git";
      rev = "c14452848197399448ec6a0f1c93bcc27d6a48be"; # tag 6.5.0
      hash = "sha256-uYOmVHjn2CV3vw3z35rV/PezGMr/OeArBUVfKyT3+zE=";
    };

    nativeBuildInputs = [ llvm.libcxxClang llvm.lld llvm.llvm llvm.llvm.dev cmake python3 patchelf ];
    dontUseCmakeConfigure = true; # (build.sh runs cmake itself, for glslang)
    # _FORTIFY_SOURCE turns glibc's printf family into inline wrappers, which libc++'s std module
    # can't export ("using declaration referring to 'printf' with internal linkage").
    hardeningDisable = [ "fortify" "fortify3" ];

    env = {
      CRAFTER_BUILD_VERSION = finalAttrs.version; # (build.sh asks git otherwise)
      CRAFTER_BUILD_STD_CPPM = "${llvm.libcxx}/share/libc++/v1/std.cppm";
      CRAFTER_BUILD_GLSLANG_SRC = "${glslang.src}";
      CRAFTER_BUILD_MARCH = "armv8-a";
      CRAFTER_BUILD_MTUNE = "generic";
      # Crafter.Build-Lint includes libclang's clang-c/Index.h (it loads libclang at run time).
      NIX_CFLAGS_COMPILE = "-I${lib.getDev llvm.libclang}/include";
    };

    # Offline: libc++'s std.cppm from the store and glslang from nixpkgs' pinned source, where
    # build.sh would look in /usr and clone GitHub (ours, sent upstream: UPSTREAM.md).
    # (Was: substituteInPlace of the std.cppm path, and glslang copied over with a fake .git.)
    patches = [ ./crafter-build-offline-overrides.patch ];

    buildPhase = ''
      runHook preBuild
      sh ./build.sh
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -r bin lib share $out/
      # libc++ (and libc++abi) at run time: build.sh links them by name only.
      patchelf --add-rpath ${llvm.libcxx}/lib $out/bin/crafter-build
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      $out/bin/crafter-build --version
    '';

    inherit meta;
  });

  meta = {
    description = "Build system for C++26-modules projects (imsd's)";
    homepage = "https://forgejo.catcrafts.net/Catcrafts/Crafter.Build";
    license = lib.licenses.lgpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "crafter-build";
  };
in
# (The binary stays in `unwrapped`: it finds its module sources from its own path, share/crafter-build.)
runCommand "crafter-build-${unwrapped.version}" {
  nativeBuildInputs = [ makeWrapper ];
  passthru = { inherit llvm unwrapped; };
  inherit meta;
} ''
  makeWrapper ${unwrapped}/bin/crafter-build $out/bin/crafter-build \
    --prefix PATH : ${toolPath} \
    --set-default CRAFTER_BUILD_LIBCXX_DIR ${libcxxRoot} \
    --set-default CRAFTER_BUILD_LIBCLANG ${lib.getLib llvm.libclang}/lib/libclang.so \
    --set-default CRAFTER_BUILD_MARCH armv8-a \
    --set-default CRAFTER_BUILD_MTUNE generic
  $out/bin/crafter-build --version
''
