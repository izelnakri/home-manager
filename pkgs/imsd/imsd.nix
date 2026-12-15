# imsd: VoLTE in userspace (Catcrafts, GPL-3.0-only). SIP + IMS-AKA over the modem's ims PDN, kernel
# IPsec (ip xfrm), and the call's audio as RTP through PipeWire (pw-play/pw-record) — the Fairphone 6's
# only working call-audio path on Linux: its modem's own VoLTE has no route to the speaker yet.
# Built with crafter-build as upstream does, its nine unit-test suites run in checkPhase. All five
# programs: imsd (the daemon), imsd-media (the per-call RTP leg, which imsd finds beside itself),
# imsd-pcscf (reads the network's P-CSCF list from the modem), imsd-ofonod (GNOME Calls' backend: it
# owns org.ofono), imsd-dialerd. The packaging scripts and policies are upstream's, with store paths.
{ lib, stdenvNoCC, fetchgit, callPackage, pkg-config, glib, glibc, makeWrapper, patchelf
, modemmanager, libqmi, iproute2, nftables, pipewire, systemd, coreutils, gnused, gawk, gnugrep
, vo-amrwbenc, opencore-amr
, crafter-build ? callPackage ./crafter-build.nix { }
}:
let
  products = [ "media" "dialerd" "ofonod" "pcscf" ]; # (+ the default: imsd)
  # What imsd and its scripts run: execvp'd by name (ip, mmcli, qmicli, pw-play/pw-record) or
  # called by ims-pdn-up.sh (nft, systemctl, journalctl, sed, awk, …).
  runtimePath = lib.makeBinPath [ modemmanager libqmi iproute2 nftables pipewire systemd coreutils gnused gawk gnugrep ];
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "imsd";
  version = "1.2.7";

  src = fetchgit {
    url = "https://forgejo.catcrafts.net/Catcrafts/imsd.git";
    rev = "c3b7d01d433b5aca7e50cc5468dc11cd5646c44c"; # tag v1.2.7
    hash = "sha256-jeIOOb+bBZhx7dwZd9vGPQsSPvfNCep1gHp8UUb0eZQ=";
  };

  # An IPv4 ims PDN where the carrier grants no IPv6 one (Vodafone TR: cause 33 to IPv6): the
  # bring-up falls back to it, the daemon and imsd-pcscf take its family. For upstream: UPSTREAM.md.
  # imsd-media drops to the seat's user itself (sudo forked the audio helpers out of reach of the
  # teardown: every call left its pw-record running). PW_PLAY_TARGET/PW_RECORD_TARGET: a call
  # through the echo canceller by name (modules/fairphone/voice.nix). pw-record/pw-play started
  # again when they exit mid-call (the card's devices remade at a call's start: a call answered
  # then had no audio, 2026-12-14). PLAY_GAIN through a peak limiter (was a hard clip: speakerphone
  # crackled on loud syllables). The ims bearer with roaming allowed (calls abroad, data roaming off).
  # No TIME_WAIT on the SIP flow at exit (every restart was 64 s unreachable: EADDRNOTAVAIL).
  patches = [ ./imsd-ipv4-ims-pdn.patch ./imsd-media-helpers-without-sudo.patch ./imsd-media-pipewire-targets.patch
              ./imsd-media-restart-pw-helpers.patch ./imsd-media-play-limiter.patch ./ims-pdn-up-allow-roaming.patch
              ./imsd-no-time-wait-at-exit.patch ];

  nativeBuildInputs = [ crafter-build pkg-config makeWrapper patchelf ];
  buildInputs = [ glib ];
  hardeningDisable = [ "fortify" "fortify3" ]; # (crafter-build.nix: `import std` and glibc's fortify)

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/cache
    crafter-build
    for p in ${toString products}; do crafter-build -- --product=$p; done
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    crafter-build test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/libexec
    for n in imsd ${lib.concatMapStringsSep " " (p: "imsd-${p}") products}; do
      f=$(ls -t bin/$n-*/$n | head -n1)   # bin/<name>-<target>-<march>-<mtune>-<id>/<name>
      [ -n "$f" ] || { echo "no $n built"; exit 1; }
      install -Dm755 "$f" $out/bin/$n
    done
    # libc++ and GLib at run time (crafter-build links them by name only, no rpath); imsd-media also
    # dlopen()s the AMR codecs by soname: their directories too.
    for f in $out/bin/*; do patchelf --add-rpath ${lib.makeLibraryPath [ crafter-build.llvm.libcxx glib ]} $f; done
    patchelf --add-rpath ${lib.makeLibraryPath [ vo-amrwbenc opencore-amr ]} $out/bin/imsd-media
    # (Kept as set: the fixup's --shrink-rpath drops every directory no DT_NEEDED library is in,
    # the dlopen()ed codecs' with them: the first call on the phone had no audio, "AMR-WB decoder
    # unavailable", 2026-12-13. dontPatchELF below.)
    for n in imsd imsd-pcscf imsd-ofonod imsd-dialerd; do
      wrapProgram $out/bin/$n --prefix PATH : ${runtimePath}
    done

    cd packaging
    install -Dm755 ims-pdn-up.sh imsd-handover.sh imsd-ofono-restart-calls.sh -t $out/libexec
    install -Dm644 net.catcrafts.IMS1.conf -t $out/share/dbus-1/system.d
    install -Dm644 org.ofono.conf $out/share/dbus-1/system.d/imsd-ofono.conf
    install -Dm644 net.catcrafts.IMS1.policy -t $out/share/polkit-1/actions
    install -Dm644 imsd.service imsd-ofonod.service -t $out/lib/systemd/system
    install -Dm644 90_imsd-ofono.gschema.override imsd-dialerd.desktop -t $out/share/imsd
    substituteInPlace $out/libexec/*.sh $out/lib/systemd/system/*.service \
      --replace-quiet /usr/libexec/imsd-pcscf $out/bin/imsd-pcscf \
      --replace-quiet /usr/libexec/ $out/libexec/ \
      --replace-quiet /usr/bin/ $out/bin/
    for s in $out/libexec/*.sh; do
      wrapProgram $s --prefix PATH : ${runtimePath}
    done
    runHook postInstall
  '';

  dontPatchELF = true; # (the rpaths above are complete; shrinking them loses the codecs')

  # The installed programs load (every library found: a missing GLib rpath once stopped imsd and
  # imsd-ofonod on the phone), imsd-media finds the codecs it dlopen()s (their sonames in its own
  # RUNPATH, where dlopen looks: lost once, a call without audio) and runs its self-test (RTP
  # payload pack/depay round trips; it loads no codec).
  doInstallCheck = true;
  installCheckPhase = ''
    for f in $out/bin/.*-wrapped $out/bin/imsd-media; do   # every program's libraries resolve
      if ${lib.getBin glibc}/bin/ldd $f | grep 'not found'; then echo "$f: a library missing"; exit 1; fi
    done
    rp=$(patchelf --print-rpath $out/bin/imsd-media)
    for so in $(grep -aoE 'lib(vo-amrwbenc|opencore-amr[nw]b)\.so\.[0-9]+' $out/bin/imsd-media | sort -u); do
      found=; IFS=:; for d in $rp; do [ -e "$d/$so" ] && found=$d; done; unset IFS
      [ -n "$found" ] || { echo "imsd-media: $so (dlopen) in none of its RUNPATH: $rp"; exit 1; }
      echo "imsd-media: $so in $found"
    done
    [ "$(grep -aoE 'lib(vo-amrwbenc|opencore-amr[nw]b)\.so\.[0-9]+' $out/bin/imsd-media | sort -u | wc -l)" = 3 ]
    $out/bin/imsd-media --selftest
  '';

  passthru = { inherit crafter-build; };

  meta = {
    description = "Userspace IMS/VoLTE client: calls with audio through PipeWire, GNOME Calls via oFono";
    homepage = "https://forgejo.catcrafts.net/Catcrafts/imsd";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "imsd";
  };
})
