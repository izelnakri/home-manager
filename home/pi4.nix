# Home Manager for izelnakri on the Raspberry Pi (izels-pi4): small, terminal-first, one file.
# The future home config for every machine; the omnibook keeps users/izelnakri/default.nix for
# now. Reuses the same files from static/ (tmux, colours, the `sd` scripts), so improving
# them improves both machines.
#
# Wired in flake.nix (nixosConfigurations.pi4-nas, NixOS module: deploys + images build it).
# Everything here is cross-compiled for the Pi, so: only small tools, nothing graphical
# (Hyprland, foot... are system-wide in hosts/izels-pi4/configuration.nix).
{ config, lib, pkgs, inputs, ... }:
let
  palette = (inputs.nix-colors.lib.schemeFromYAML "parrots-of-paradise"
    (builtins.readFile ../static/parrots-of-paradise.yaml)).palette;
  withColors = file: import ../modules/functions/replace-color-references.nix (builtins.readFile file) palette;
in
{
  home.username = "izelnakri";
  home.homeDirectory = "/home/izelnakri";
  home.stateVersion = "26.05";

  home.file = {
    ".tmux.conf".source = ../static/.config/tmux/tmux.conf;
    # `sd <dir> <script>`: the same script tree as the omnibook (sd diag all, sd cpu check...).
    "scripts".source = ../static/scripts;
  };
  xdg.configFile."tmux/theme.conf".text = withColors ../static/.config/tmux/theme.conf;

  home.sessionVariables = {
    EDITOR = "vim";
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

    git = {
      enable = true;
      settings = {
        user = {
          name = "Izel Nakri";
          email = "contact@izelnakri.com";
        };
        alias = {
          pu = "push";
          co = "checkout";
          cm = "commit";
        };
        diff.colorMoved = "default";
        init.defaultBranch = "main";
        pull.rebase = true;
      };
    };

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
        SD_EDITOR = "vim";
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
        vi = "vim";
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
