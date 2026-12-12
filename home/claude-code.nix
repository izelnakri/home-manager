# Claude Code from Anthropic's own installer, not nixpkgs: it ships several times a week, faster
# than any nixpkgs pin follows. Shared by every machine (home/pi4.nix, users/izelnakri).
#
#   ~/.local/bin/claude                       → ~/.local/share/claude/versions/<newest>
#
# - Missing (a fresh home, a new machine): the next switch installs the newest with the official
#   script (https://claude.ai/install.sh: downloads the binary for this machine and checks its
#   checksum). Offline: says so, and the switch goes on.
# - Up to date: Claude Code updates itself while it runs; a daily timer (`claude update`) also
#   keeps it current when it hasn't been opened in a while.
# The binary is a regular dynamically linked Linux program: it runs through nix-ld
# (programs.nix-ld.enable, on in both hosts).
{ config, lib, pkgs, ... }:
let
  claude = "${config.home.homeDirectory}/.local/bin/claude";
  path = lib.makeBinPath (with pkgs; [ curl bash coreutils gnugrep gnused gawk gzip gnutar ]);
  install = pkgs.writeShellScript "claude-code-install" ''
    export PATH=${path}:$PATH
    [ -x ${claude} ] && exit 0
    echo "claude-code: installing the newest Claude Code (claude.ai/install.sh)"
    curl -fsSL https://claude.ai/install.sh | bash \
      || echo "claude-code: install failed (offline?); the next switch or the daily timer tries again" >&2
  '';
  update = pkgs.writeShellScript "claude-code-update" ''
    export PATH=${path}:$PATH
    if [ -x ${claude} ]; then exec ${claude} update; else exec ${install}; fi
  '';
in
{
  home.sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
  # Mouse wheel and touchpad: 4x the lines per notch in Claude Code's fullscreen view (round 11:
  # scrolling crawled). A multiplier, up to 20; 3 is vim's step. Its wheel acceleration (fast spins
  # go further) stays on, the default. https://code.claude.com/docs/en/fullscreen ("Mouse wheel
  # scrolling"); `/scroll-speed` tries other values live. The rest of the chain: Hyprland's
  # scroll_factor (wheel 1.5, touchpad 2.0), herdr's mouse_scroll_lines.
  home.sessionVariables.CLAUDE_CODE_SCROLL_SPEED = "4";

  # (|| true: never fail a switch over a download)
  # In the background (round 13b): a ~60 s download inside the activation held the Fairphone's
  # Phosh back at every start. Missing: the update service installs it; the switch never waits.
  home.activation.claudeCode = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    # run ${install} || true
    if [ ! -x ${claude} ]; then
      run ${pkgs.systemd}/bin/systemctl --user start --no-block claude-code-update.service 2>/dev/null \
        || echo "claude-code: not installed; the daily timer installs it" >&2
    fi
  '';

  systemd.user.services.claude-code-update = {
    Unit.Description = "Claude Code: update to the newest version";
    Service = { Type = "oneshot"; ExecStart = "${update}"; };
  };
  systemd.user.timers.claude-code-update = {
    Unit.Description = "Claude Code: daily update";
    Timer = { OnCalendar = "daily"; Persistent = true; RandomizedDelaySec = "1h"; };
    Install.WantedBy = [ "timers.target" ];
  };
}
