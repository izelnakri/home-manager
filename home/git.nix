# git + delta, shared by the omnibook (users/izelnakri/default.nix) and the Pi (home/pi4.nix):
# one place to change them for both. (Moved verbatim from users/izelnakri/default.nix.)
{ ... }:
{
  programs = {
    delta = {
      enable = true;
      enableGitIntegration = true;
      options = {
        features = "decorations line-numbers";
        decorations = {
          hunk-header-style = "omit";
          line-numbers-left-format = "";
          line-numbers-right-format = "{np:^4}";
          file-style = "#EFAA32 #0d372d bold";
          file-decoration-style = "";
          hunk-header-decoration-style = "";
          navigate = true;
          hyperlinks = true;
          paging = "always";
          pager = "bat";
          # maybe add pager
          # tabs [maybe, default: 8]
        };
      };
    };

    git = {
      enable = true;

      attributes = [ "*.sqlite diff=sqlite3" ];
      settings = {
        user = {
          name = "Izel Nakri";
          email = "contact@izelnakri.com";
        };
        alias = {
          pu = "push";
          co = "checkout";
          cm = "commit";
          # git review <target> [base] (base...target, base defaults to origin/main), or git review A..B
          review = ''!f() { git fetch -q origin; case "$1" in *..*) r="$1" ;; *) r="''${2:-origin/main}...''${1:-HEAD}" ;; esac; git difftool -y --tool=omnidiff "$r"; }; f'';
        };
        difftool = {
          prompt = false;
          omnidiff.cmd = ''omnidiff "$LOCAL" "$REMOTE"'';
        };
        diff = {
          colorMoved = "default";
          sqlite3 = {
            binary = true;
            textconv = "echo .dump | sqlite3";
          };
        };
      };
      # signing = {
      #   # key = "";
      #   signByDefault = true;
      # };
      # commit = {

      # };
      # TODO: enable signed commits
    };
  };
}
