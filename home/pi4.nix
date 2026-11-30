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

  # alacritty = the omnibook's alacritty.toml (same font, colours, env, paste/new-window/
  # PageUp-Down/Ctrl+digit keys), running herdr instead of tmux, like the omnibook's Ghostty
  # (static/.config/ghostty/config: `command = herdr`, multiplexer keys left to herdr). Left
  # out, because they'd swallow keys herdr binds (static/.config/herdr/config.toml):
  # - bindings that run `tmux ...`/`sd tmux ...` (Alt+h/j/k/l/z/p/c/t/y/1-9/[/]): with herdr
  #   there's no tmux server, the key would do nothing; herdr binds the same Alt keys itself.
  # - Alt+1..9 sending Alt+F1..F9 to nvim: herdr's Alt+1..9 = switch tab (as Ghostty unbinds them).
  alacrittyToml =
    let
      omnibook = builtins.fromTOML (withColors ../static/.config/alacritty/alacritty.toml);
      runsTmux = b: (b.command.program or "") == "tmux" || (b.command.program or "") == "sd";
      altDigit = b: (b.mods or "") == "Alt" && builtins.match "Key[1-9]" (b.key or "") != null;
    in
    (pkgs.formats.toml { }).generate "alacritty.toml" (omnibook // {
      terminal = omnibook.terminal // { shell = { program = "herdr"; args = [ ]; }; };
      keyboard.bindings = lib.filter (b: !(runsTmux b || altDigit b)) omnibook.keyboard.bindings;
    });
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
  # herdr: the omnibook's config as is (a read-only copy: herdr's Settings UI saves on the
  # omnibook, where it's the repo file). Popups need lazygit/systemctl-tui/bluetui/wifui (below).
  xdg.configFile."herdr/config.toml".source = ../static/.config/herdr/config.toml;
  xdg.configFile."alacritty/alacritty.toml".source = alacrittyToml;

  home.packages = with pkgs; [
    (callPackage ../pkgs/herdr-bin.nix { }) # herdr 0.9.3 (the omnibook's version), official static binary
    # herdr's popups (prefix+alt+g/s/b/w): prebuilt from the binary cache, wifui from pkgs/
    cached.lazygit
    cached.systemctl-tui
    cached.bluetui
    (callPackage ../pkgs/wifui.nix { })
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
    gnupg # gpg (pass uses its own copy; this is for the command line)
    # brave without its Qt shim and speech-dispatcher (cross-building Qt 6 alone takes hours;
    # brave uses GTK either way).
    ((brave.override {
      qt6 = { qtbase = emptyDirectory; };
      speechd-minimal = emptyDirectory;
    }).overrideAttrs (old: {
      # Cross: nixpkgs writes the *build* machine's bash (x86) into Brave's inner launcher
      # (substituteInPlace /bin/bash ${"$"}{stdenv.shell}). The Pi can't run it, so bash
      # interprets the script itself under the wrapper's name: it computes bin/ as its folder
      # and re-runs the wrapper forever (no window, 100s of processes). Use the Pi's bash.
      postFixup = (old.postFixup or "") + ''
        sed -i '1s|^#!.*|#!${pkgs.runtimeShell}|' $out/opt/brave.com/brave/brave-browser
      '';
    }))
  ];
  # The omnibook's nvim config (static/.config/nvim). There it's a link into the repo so
  # lazy.nvim can write lazy-lock.json back; the Pi has no checkout, so: a writable copy,
  # refreshed from the repo at every deploy (plugins install on first start, needs internet).
  home.activation.nvimConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p "$HOME/.config/nvim"
    run cp -rT --no-preserve=mode,ownership ${../static/.config/nvim} "$HOME/.config/nvim"
  '';

  # ~/.local/bin: Claude Code's own installer puts `claude` there (it updates itself; the
  # managed ~/.zshrc can't be appended to, as the installer suggests).
  home.sessionPath = [ "$HOME/.local/bin" ];

  # pass needs gpg + an agent that can ask for the passphrase: in the terminal (curses), so it
  # works over SSH and the Bluetooth serial console too. Keys: ~/.gnupg (copied from the
  # omnibook, GnuPG 2.4 keyboxd layout); gpg-agent.conf is the only file written there.
  services.gpg-agent = {
    enable = true;
    pinentry.package = pkgs.pinentry-curses;
    defaultCacheTtl = 1800; # 30 min without asking again
  };

  home.sessionVariables = {
    BROWSER = "brave";
    TERMINAL = "alacritty"; # as on the omnibook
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
