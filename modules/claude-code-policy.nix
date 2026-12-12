# Claude Code's managed settings, the same on every machine (omnibook, izels-pi4, izels-fp6-plus):
# what it may never touch, your secrets. /etc/claude-code/managed-settings.json outranks a user's
# ~/.claude/settings.json, so these rules can't be loosened by accident (preferences stay in
# the user's file: home/claude-code.nix). Nothing sensitive in here: paths and command patterns.
#
# A guardrail, not a wall: Claude Code runs as you, with your file permissions. The wall would
# be a separate user without access to ~ (or Claude Code's sandbox).
_:
let
  secrets = [ "~/.ssh" "~/.gnupg" "~/.password-store" ];
  files = tool: map (d: "${tool}(${d}/**)") secrets;
  printers = [ "cat" "head" "tail" "less" "more" "xxd" "base64" "od" "strings" ];
in
{
  environment.etc."claude-code/managed-settings.json".text = builtins.toJSON {
    permissions.deny = files "Read" ++ files "Edit"
      ++ builtins.concatMap (p: map (d: "Bash(${p} ${d}/*)") secrets) printers
      ++ map (d: "Bash(grep * ${d}/*)") secrets
      ++ map (d: "Bash(sed * ${d}/*)") secrets
      ++ [
        "Bash(pass *)"
        "Bash(gpg --export-secret-keys *)"
        "Bash(gpg --export-secret-subkeys *)"
        "Bash(gpg -d *)"
        "Bash(gpg --decrypt *)"
      ];
  };
}
