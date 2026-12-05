# The colour palette every machine's themes use (base00..base0F, static/parrots-of-paradise.yaml):
# config.colorScheme.palette. Configs in static/ reference it as {{base0B}} and get the values
# through modules/functions/replace-color-references.nix. Shared by the omnibook
# (users/izelnakri/default.nix) and the Pi (home/pi4.nix).
{ inputs, ... }:
{
  imports = [ inputs.nix-colors.homeManagerModules.default ];

  colorScheme = inputs.nix-colors.lib.schemeFromYAML "parrots-of-paradise"
    (builtins.readFile ../static/parrots-of-paradise.yaml);
}
