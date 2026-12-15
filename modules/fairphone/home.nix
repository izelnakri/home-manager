# Home Manager on the phone, built with the system as on the Pi (flake.nix: pi4Modules): izelnakri's
# home is the Pi's (home/fp6.nix imports home/pi4.nix), minus what Phosh does itself. Here rather
# than in flake.nix, so the phone's VM test (tests/fp6-host.nix) builds the same.
{ inputs, ... }:
{
  imports = [ inputs.home-manager.nixosModules.home-manager ];
  home-manager = {
    useGlobalPkgs = true; # the phone's pkgs + overlays
    useUserPackages = true;
    backupFileExtension = "before-home-manager";
    extraSpecialArgs = { inherit inputs; };
    users.izelnakri = import ../../home/fp6.nix;
  };
}
