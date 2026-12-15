# Home Manager for izelnakri on the Raspberry Pi (izels-pi4): small, terminal-first, one file.
# The future home config for every machine; the omnibook keeps users/izelnakri/default.nix for
# now. Reuses the same files from static/ (tmux, colours, the `sd` scripts), so improving
# them improves both machines.
#
# Wired in flake.nix (pi4Modules: izels-pi4, izels-pi4-cross and the images build it).
# Built on the Pi itself (izels-pi4) or cross-compiled from x86_64 (izels-pi4-cross, images), so:
# lean variants where a package drags in a lot (brave without its Qt shim, nvim without
# Ruby/Python providers).
{ config, lib, pkgs, inputs, ... }:
let
  palette = config.colorScheme.palette; # ./colors.nix (via ./notifications.nix)
  withColors = file: import ../modules/functions/replace-color-references.nix (builtins.readFile file) palette;
  # Cross-built (from x86_64): nvim and gcc come prebuilt from the binary cache's native aarch64
  # set of the same nixpkgs (a download, no compiling; nvim doesn't even cross-compile: its
  # build loads a just-built aarch64 library into the build machine's Lua). Built natively
  # (on the Pi, or the x86_64 test VM): the usual pkgs, already that set.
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
      terminal = omnibook.terminal // { shell = { program = lib.getExe herdr-start; args = [ ]; }; };
      keyboard.bindings = lib.filter (b: !(runsTmux b || altDigit b)) omnibook.keyboard.bindings;
    });

  herdr = pkgs.callPackage ../pkgs/herdr-bin.nix { }; # 0.9.5 (the omnibook's version), official static binary

  # The omnibook tmux session's layout ("main": tmux.conf's new-session block), in herdr: the
  # current tab becomes a 2x2 grid, top row and left column larger, the top-left pane zoomed
  # (prefix+z shows all four). Only in a tab with a single pane: it never rearranges your work.
  herdr-dev-layout = pkgs.writeShellApplication {
    name = "herdr-dev-layout";
    runtimeInputs = [ herdr pkgs.jq ];
    text = ''
      cur=$(herdr pane current | jq -r '.result.pane.pane_id // .result.pane_id')
      tab=$(herdr pane current | jq -r '.result.pane.tab_id // .result.tab_id')
      n=$(herdr pane list | jq --arg t "$tab" '[.result.panes[] | select(.tab_id == $t)] | length')
      if [ "$n" != 1 ]; then
        echo "this tab already has $n panes: new tab first (prefix+c / Alt+t)" >&2
        exit 0
      fi
      id() { jq -r '.result.pane.pane_id // .result.pane_id'; }
      bottom=$(herdr pane split --pane "$cur" --direction down --ratio 0.6 --no-focus | id)
      herdr pane split --pane "$cur" --direction right --ratio 0.55 --no-focus >/dev/null
      herdr pane split --pane "$bottom" --direction right --ratio 0.5 --no-focus >/dev/null
      herdr pane zoom --pane "$cur" >/dev/null
    '';
  };

  # alacritty's shell: herdr, and when that starts a *new* herdr server, the dev layout in its
  # first tab, like tmux's `new-session` did. Attaching to a running server changes nothing.
  herdr-start = pkgs.writeShellApplication {
    name = "herdr-start";
    runtimeInputs = [ herdr herdr-dev-layout pkgs.coreutils ];
    text = ''
      if ! herdr tab list >/dev/null 2>&1; then
        (
          for _ in $(seq 100); do sleep 0.1; herdr tab list >/dev/null 2>&1 && break; done
          sleep 0.5
          herdr-dev-layout
        ) >/dev/null 2>&1 &
      fi
      exec herdr "$@"
    '';
  };

  # herdr on the Pi = the omnibook's config.toml (static/.config/herdr) + the tmux status bar,
  # rebuilt with herdr's own status entries (bottom tab bar, right side, every N seconds), and a
  # key for the dev layout. herdr shows the entries in one colour (it drops colour codes from
  # their output): base0D, the tmux bar's; levels come as emoji (🟠/🔴, as ironbar's colours).
  herdrToml =
    let
      omnibook = builtins.fromTOML (builtins.readFile ../static/.config/herdr/config.toml);
      check = name: secs: {
        type = "command";
        command = "sh ${config.home.homeDirectory}/scripts/${name}/check";
        interval_seconds = secs;
        timeout_seconds = 3;
      };
    in
    (pkgs.formats.toml { }).generate "herdr-config.toml" (lib.recursiveUpdate omnibook {
      theme.custom.overlay1 = "#${palette.base0D}"; # the status entries' colour
      ui.tab_bar_position = "bottom";
      ui.tab_bar_right = [
        (check "wifi" 10) # WIFI <ssid> <signal%> TS | HOTSPOT n
        (check "bluetooth" 15) # BT JBL 80% Keyboard
        (check "disk" 60) # the omnibook's tmux bar from here on: disk, cpu, mem
        (check "cpu" 5) # CPU 43% [1.80 GHz], CAPPED (hot) / LOW-V (power supply); the top bar's too
        (check "temp" 10) # 52C (🟠 from 70C, 🔴 HOT from 80C)
        (check "memory" 10)
        { type = "zoom"; }
        { type = "datetime"; format = "%a %d, %m.%y %H:%M"; } # tmux bar's date
      ];
      keys.command = omnibook.keys.command ++ [
        {
          key = "prefix+alt+4";
          type = "shell";
          command = lib.getExe herdr-dev-layout;
          description = "dev layout: 2x2 grid (tmux main)";
        }
      ];
    });
in
{
  imports = [
    ./git.nix # git + delta: the omnibook's, shared
    ./notifications.nix # mako + notify-send: the omnibook's, shared (started in hyprland.lua)
    ./ironbar.nix # the top bar + wlogout: the omnibook's, shared (started in hyprland.lua)
    ./claude-code.nix # Claude Code from its own installer, kept current (not the nixpkgs pin)
  ];

  # gh: GitHub from the command line (PRs, reviews; also git's https credentials for github.com).
  # The login is ~/.config/gh/hosts.yml (`gh auth login` once; kept in /home).
  programs.gh = {
    enable = true;
    package = cached.gh;
    settings.git_protocol = "ssh";
  };

  # ironbar from nixpkgs (0.19, prebuilt for aarch64), not the omnibook's pinned flake input (0.16.1:
  # Rust + GTK4 would compile on the Pi for an hour). Same config files, checked on the Pi with 0.19.
  programs.ironbar.package = cached.ironbar;
  # Back by itself if it ever crashes (the omnibook restarts it from start.sh).
  systemd.user.services.ironbar.Service = {
    Restart = "on-failure";
    RestartSec = 2;
  };

  home.username = "izelnakri";
  home.homeDirectory = "/home/izelnakri";
  home.stateVersion = "26.05";

  home.file = {
    ".tmux.conf".source = ../static/.config/tmux/tmux.conf;
    # `sd <dir> <script>`: the same script tree as the omnibook (sd diag all, sd cpu check...).
    "scripts".source = ../static/scripts;
  };
  xdg.configFile."tmux/theme.conf".text = withColors ../static/.config/tmux/theme.conf;
  # herdr: the omnibook's config + the Pi's status bar and dev-layout key (herdrToml above; a
  # read-only copy: edit static/.config/herdr/config.toml or herdrToml, then rebuild).
  # Popups need lazygit/systemctl-tui/bluetui/wifui (below).
  xdg.configFile."herdr/config.toml".source = herdrToml;
  xdg.configFile."alacritty/alacritty.toml".source = alacrittyToml;

  home.packages = with pkgs; [
    herdr # 0.9.5 (the omnibook's version), official static binary
    herdr-dev-layout # the tmux 2x2 layout in the current tab (also prefix+alt+4)
    # herdr's popups (prefix+alt+g/s/b/w): prebuilt from the binary cache, wifui from pkgs/
    cached.lazygit
    cached.systemctl-tui
    cached.bluetui
    (callPackage ../pkgs/wifui.nix { })
    cached.neovim-unwrapped # nvim (the wrapper's Ruby/Python providers are only for remote plugins)
    # What the nvim config's plugins use: telescope (rg, fd), fzf-native/avante (make + cc),
    # mason (curl, unzip; its downloaded binaries run through nix-ld, host config),
    # nvim-treesitter (tree-sitter + cc: it compiles its parsers), nvim-dap (delve: Mason would
    # build it with Go). Checked by installing everything into an empty home (README "Neovim").
    ripgrep
    fd
    cached.gcc
    gnumake
    unzip
    curl
    cached.tree-sitter
    cached.delve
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
          # Vim's keys, as on the omnibook: zsh-vi-mode (text objects ci" daw, surround, the
          # cursor's shape per mode, visual mode, yank to the clipboard). Initialized right here
          # (sourcing), so the keys bound below (fzf's, the suggestion's) stay bound; it would
          # otherwise set its keymaps later, over them. (Was: zsh's own viins only, round 7:
          # none of the above, which the omnibook's hands expect.)
          ZVM_INIT_MODE=sourcing
          # Each new command line in insert mode (round 11). The plugin's default keeps the last one:
          # after a command run from normal mode (Esc ... Enter) the next prompt was in normal mode,
          # so typing `echo` ran e (end of word) and ch (change left): the line began "o".
          ZVM_LINE_INIT_MODE=i # ($ZVM_MODE_INSERT; set before the plugin, which reads it)
          source ${pkgs.zsh-vi-mode}/share/zsh-vi-mode/zsh-vi-mode.plugin.zsh
          zvm_vi_yank() { zvm_yank; printf '%s' "$CUTBUFFER" | wl-copy -n 2>/dev/null; zvm_exit_visual_mode; }
          for m in viins vicmd; do
            bindkey -M $m '^R' fzf-history-widget
            bindkey -M $m '^T' fzf-file-widget
          done
          autoload edit-command-line; zle -N edit-command-line; bindkey '^e' edit-command-line
          # Ctrl+F takes the grey suggestion, as on the omnibook (zsh-vi-mode keeps emacs'
          # forward-char there; plain viins has nothing on ^F). Ctrl+K/J: history search by
          # what's typed, also the omnibook's.
          bindkey -M viins '^F' autosuggest-accept
          bindkey -M vicmd '^F' autosuggest-accept
          bindkey -M viins '^K' up-line-or-search
          bindkey -M viins '^J' down-line-or-search
          bindkey -M vicmd '^K' up-line-or-search
          bindkey -M vicmd '^J' down-line-or-search
        fi
      '';
    };
  };
}
