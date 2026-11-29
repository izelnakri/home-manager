# Home Manager for izelnakri on the Raspberry Pi (izels-pi4): small, terminal-first, one file.
# The future home config for every machine; the omnibook keeps users/izelnakri/default.nix for
# now. Reuses the same files from static/ (tmux, colours, the `sd` scripts), so improving
# them improves both machines.
#
# Wired in flake.nix (nixosConfigurations.pi4-nas, NixOS module: deploys + images build it).
# Everything here is cross-compiled for the Pi, so: lean variants where a package drags in a
# lot (brave without its Qt shim, nvim without Ruby/Python providers).
{ config, lib, pkgs, inputs, ... }:
let
  palette = (inputs.nix-colors.lib.schemeFromYAML "parrots-of-paradise"
    (builtins.readFile ../static/parrots-of-paradise.yaml)).palette;
  withColors = file: import ../modules/functions/replace-color-references.nix (builtins.readFile file) palette;
  # For the Pi (cross-built): nvim and gcc come prebuilt from the binary cache's native aarch64
  # set of the same nixpkgs (a download, no compiling; nvim doesn't even cross-compile: its
  # build loads a just-built aarch64 library into the build machine's Lua). Elsewhere (the
  # x86_64 test VM): the usual pkgs.
  cross = pkgs.stdenv.buildPlatform != pkgs.stdenv.hostPlatform;
  cached = if cross then inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system} else pkgs;
in
{
  imports = [ ./git.nix ]; # git + delta: the omnibook's, shared

  home.username = "izelnakri";
  home.homeDirectory = "/home/izelnakri";
  home.stateVersion = "26.05";

  home.file = {
    ".tmux.conf".source = ../static/.config/tmux/tmux.conf;
    # `sd <dir> <script>`: the same script tree as the omnibook (sd diag all, sd cpu check...).
    "scripts".source = ../static/scripts;
  };
  xdg.configFile."tmux/theme.conf".text = withColors ../static/.config/tmux/theme.conf;

  home.packages = with pkgs; [
    cached.neovim-unwrapped # nvim (the wrapper's Ruby/Python providers are only for remote plugins)
    # What the nvim config's plugins use: telescope (rg, fd), fzf-native/avante (make + cc),
    # mason (curl, unzip; its downloaded binaries run through nix-ld, host config).
    ripgrep
    fd
    cached.gcc
    gnumake
    unzip
    curl
    sqlite # git's *.sqlite diff driver (home/git.nix)
    pass
    # brave without its Qt shim and speech-dispatcher (cross-building Qt 6 alone takes hours;
    # brave uses GTK either way).
    (brave.override {
      qt6 = { qtbase = emptyDirectory; };
      speechd-minimal = emptyDirectory;
    })
  ];
  # The omnibook's nvim config (static/.config/nvim). There it's a link into the repo so
  # lazy.nvim can write lazy-lock.json back; the Pi has no checkout, so: a writable copy,
  # refreshed from the repo at every deploy (plugins install on first start, needs internet).
  home.activation.nvimConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p "$HOME/.config/nvim"
    run cp -rT --no-preserve=mode,ownership ${../static/.config/nvim} "$HOME/.config/nvim"
  '';

  home.sessionVariables = {
    BROWSER = "brave";
    EDITOR = "nvim";
    PAGER = "less -R";
    DIRENV_LOG_FORMAT = ""; # direnv: no "loading .envrc" chatter
  };
  # Home Manager's own manual (man home-configuration.nix): not needed here, and it's built
  # with a Python toolchain for the build machine.
  manual = {
    manpages.enable = false;
    html.enable = false;
    json.enable = false;
  };

  programs = {
    home-manager.enable = true;

    # Dev shells: `use flake` in a project's .envrc loads its toolchain on cd.
    direnv = {
      enable = true;
      enableZshIntegration = true;
      nix-direnv.enable = true;
      # (quiet via DIRENV_LOG_FORMAT below, not `silent`: that writes a TOML config, whose
      # generator pulls a Python stack into the build.)
    };
    fzf = {
      enable = true;
      enableZshIntegration = true; # Ctrl+R history, Ctrl+T files
    };
    dircolors = {
      enable = true;
      enableZshIntegration = true;
    };
    script-directory = {
      enable = true;
      settings = {
        SD_ROOT = "${config.home.homeDirectory}/scripts";
        SD_EDITOR = "nvim";
        SD_CAT = "bat";
      };
    };
    bat.enable = true;
    htop.enable = true;

    zsh = {
      enable = true;
      dotDir = config.home.homeDirectory; # ~/.zshrc, like the omnibook
      enableCompletion = true;
      defaultKeymap = "viins"; # vi keys, zsh's own (no plugin: works on any terminal)
      history = {
        size = 50000;
        save = 50000;
        ignoreDups = true;
        share = true;
      };
      shellAliases = {
        checkrepo = "git log --pretty=format: --name-only | sort | uniq -c | sort -rg | head -10";
        diff = "diff --color=auto";
        grep = "grep --color=auto";
        onport = "ps aux | grep";
        query = "nix-store -q --references ";
        SS = "sudo systemctl";
        v = "$EDITOR";
        vi = "nvim";
        vim = "nvim";
        weather = "curl http://wttr.in/";
      };
      initContent = ''
        setopt PROMPT_SUBST

        function parse_git_branch {
          git branch --no-color 2> /dev/null | sed -e '/^[^*]/d' -e 's/* \(.*\)/\ ->\ \1/'
        }
        function display_jobs_count_if_needed {
          local job_count=$(jobs -s | wc -l | tr -d " ")
          [ $job_count -gt 0 ] && echo "%B%F{yellow}%j| "
        }
        function snowflake_indicator { [ -n "$DIRENV_FILE" ] && echo " ❄"; }
        function cheat { curl cheat.sh/$argv; }

        # The omnibook's prompt, plus @host (this is usually reached remotely).
        PROMPT='%F{blue}%D{%H:%M:%S} $(display_jobs_count_if_needed)%B%F{green}%n@%m %F{blue}%~%F{cyan}$(snowflake_indicator)%F{yellow}$(parse_git_branch) %f%b'

        # Suggestions + highlighting only on real terminals: the Bluetooth serial console
        # (TERM=dumb) is a plain-text app that would show their redraws as noise.
        if [[ $TERM != dumb ]]; then
          ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE="fg=#${palette.base03},bold"
          source ${pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh
          source ${pkgs.zsh-syntax-highlighting}/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
          autoload edit-command-line; zle -N edit-command-line; bindkey '^e' edit-command-line
        fi
      '';
    };
  };
}
