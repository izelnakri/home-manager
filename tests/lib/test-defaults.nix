# Every NixOS VM test's machines (round 13: faster, same checks): no documentation. The man pages,
# their search cache (man-db's, rebuilt for every system: minutes on the Pi for the full host
# configs), NixOS's manual and info pages are never what a test checks, and they're built for each
# test's system and copied into its VM. Imported by every runNixOSTest here (merges with a test's
# own `defaults`).
{ lib, ... }: {
  defaults = {
    documentation.enable = lib.mkForce false;
    documentation.man.enable = lib.mkForce false;
    documentation.man.cache.enable = lib.mkForce false; # (was: man.generateCaches, renamed in 26.11)
    documentation.nixos.enable = lib.mkForce false;
    documentation.info.enable = lib.mkForce false;
    documentation.doc.enable = lib.mkForce false;
  };
}
