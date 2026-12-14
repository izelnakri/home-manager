# PipeWire for the Fairphone 6's daemon (services.pipewire.package, ../../modules/fairphone/audio.nix)
# and its call-audio test: nixpkgs' with WebRTC's adaptive level control in the echo canceller
# (webrtc.agc2_adaptive), on the Pi's lean build (../pipewire-lean.nix). Only the daemon: apps
# keep linking nixpkgs' (same version), nothing else rebuilds. For upstream (hosts/fairphone-6-plus/UPSTREAM.md).
{ callPackage, pipewire }:
(callPackage ../pipewire-lean.nix { inherit pipewire; }).overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./patches/pipewire/0001-aec-webrtc-agc2-adaptive.patch ];
})
