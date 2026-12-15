# Remote desktop streaming on the Pi: Sunshine (host) + Moonlight (client), Tailscale-only.
#
#   sos.streaming.sunshine.enable = true;   # stream this Pi's Hyprland desktop to Moonlight
#   sos.streaming.moonlight.enable = true;  # moonlight-embedded: stream another host to this Pi
#
# Reality check on a Pi 4 with the mainline kernel: there is no hardware H.264 encoder (it's only
# exposed by the vendor kernel), so Sunshine encodes in software on 4 Cortex-A72 cores: expect
# ~720p/30 fps with some latency. Fine for occasional desktop access; for coding, SSH + tmux over
# Tailscale is faster. Off by default because the cross build is large (Boost, FFmpeg, Node.js for
# the web UI: ~240 derivations, mostly from source).
#
# Use: on the Pi, Hyprland starts Sunshine. In Moonlight (laptop/phone/Quest) add host `izels-pi4`
# (Tailscale MagicDNS) and pair: open https://izels-pi4:47990 (login izelnakri / sos.password, change it
# there) and enter the PIN Moonlight shows. All Sunshine ports are open on tailscale0 only.
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.sos.streaming;
  port = 47989; # Sunshine's default base port; the others are fixed offsets from it
  ports = offsets: map (o: port + o) offsets;
  home = config.users.users.${cfg.user}.home;
  state = "${home}/.config/sunshine";
in
{
  options.sos.streaming = {
    sunshine.enable = lib.mkEnableOption "the Sunshine streaming host (Tailscale-only)";
    moonlight.enable = lib.mkEnableOption "the moonlight-embedded streaming client";
    sunshine.lan = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also accept Moonlight on the local network (it then finds the Pi by itself, no
        Tailscale). Off by default: on shared networks (campus Wi-Fi) anyone there could reach
        the streaming web UI; change its password (izelnakri / sos.password) before turning this on.
      '';
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = "izelnakri";
      description = "Desktop user that runs Sunshine (needs virtual input devices).";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.sunshine.enable {
      services.sunshine = {
        enable = true;
        autoStart = false; # no graphical-session.target without UWSM: Hyprland starts it (exec-once)
        # capSysAdmin = true; # KMS capture fallback; its static (musl) cap wrapper needs a whole
        # musl cross toolchain. Hyprland's wlr-screencopy (capture = "wlr") doesn't need it.
        capSysAdmin = false;
        # The web UI is plain HTML/JS, identical on every platform: reuse the cached x86 build
        # instead of cross-building it with an aarch64 Node.js.
        # No tray icon (headless Pi, streamed): drops Qt 6, the only thing it's built for.
        package = pkgs.sunshine.overrideAttrs (old: {
          ui = inputs.nixpkgs.legacyPackages.${pkgs.stdenv.buildPlatform.system}.sunshine.ui;
          cmakeFlags = old.cmakeFlags ++ [
            (lib.cmakeBool "SUNSHINE_ENABLE_TRAY" false)
            # Cross: FindPython doesn't look for the build machine's interpreter; glad's generator
            # needs it (with Jinja2 + setuptools, like nativeBuildInputs) at configure time.
            (lib.cmakeFeature "Python_EXECUTABLE"
              "${pkgs.buildPackages.python3.withPackages (ps: [ ps.jinja2 ps.setuptools ])}/bin/python3")
          ];
          buildInputs = lib.filter (p: !(lib.hasPrefix "qt" (p.pname or ""))) old.buildInputs;
          nativeBuildInputs = lib.filter (p: !(lib.hasInfix "wrap-qt" (p.name or ""))) old.nativeBuildInputs
            ++ [ pkgs.buildPackages.makeWrapper ];
          qtWrapperArgs = [ ];
        });
        openFirewall = false; # would open every interface; see tailscale0 below
        settings = {
          sunshine_name = "izels-pi4";
          # Writable state (the generated config itself lives in the read-only Nix store).
          file_state = "${state}/sunshine_state.json";
          credentials_file = "${state}/sunshine_state.json";
          capture = "wlr"; # Hyprland's wlr-screencopy
          # No HW encoder on the mainline Pi 4 kernel: tune x264 for latency over quality.
          encoder = "software";
          sw_preset = "superfast";
          sw_tune = "zerolatency";
          min_threads = 4;
          # Reachable only via tailscale0 (firewall below), so the web UI may answer non-LAN origins.
          origin_web_ui_allowed = "wan";
        };
        applications.apps = [ { name = "Desktop"; } ];
      };

      # Same ports the module would open, but only on the tailnet (+ the LAN with sunshine.lan).
      networking.firewall.interfaces.tailscale0 = {
        allowedTCPPorts = ports [ (-5) 0 1 21 ];
        allowedUDPPorts = ports [ 9 10 11 13 21 ];
      };
      networking.firewall.allowedTCPPorts = lib.mkIf cfg.sunshine.lan (ports [ (-5) 0 1 21 ]);
      networking.firewall.allowedUDPPorts = lib.mkIf cfg.sunshine.lan (ports [ 9 10 11 13 21 ]);

      # The streaming web UI with a real certificate, tailnet-only: https://izels-pi4.<tailnet>.ts.net
      # (no browser warning, unlike https://izels-pi4:47990's self-signed one). Needs HTTPS
      # enabled once in the Tailscale admin console (DNS → HTTPS Certificates); until then this
      # only logs a hint. The serve config persists in tailscaled's state.
      systemd.services.sunshine-tailscale-serve = {
        description = "Sunshine web UI on the tailnet over HTTPS (tailscale serve)";
        after = [ "tailscaled.service" ];
        wants = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ config.services.tailscale.package ];
        # In the background (round 11): as a oneshot, the boot (multi-user.target) waited for it, up to
        # 5 min offline or before Tailscale is logged in, and forever in pi4-host's VM (no tailnet).
        # Was: Type = "oneshot"; RemainAfterExit = true;
        serviceConfig.Type = "simple";
        script = ''
          for _ in $(seq 60); do tailscale status --peers=false >/dev/null 2>&1 && break; sleep 5; done
          timeout 60 tailscale serve --bg --https=443 https+insecure://localhost:${toString (port + 1)} ||
            echo "not served yet: enable HTTPS certificates in the Tailscale admin console (DNS page)"
        '';
      };

      # `sos-moonlight-pair 1234`: pair a Moonlight client with the PIN it shows, from SSH or the
      # Bluetooth serial console; no web UI login. Asks for the streaming password (sos.password).
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "sos-moonlight-pair" ''
          pin=''${1:?usage: sos-moonlight-pair PIN [device-name]  (the PIN Moonlight shows)}
          name=''${2:-moonlight}
          if ${lib.getExe pkgs.curl} -fsS -k -u ${cfg.user} -X POST https://localhost:${toString (port + 1)}/api/pin \
              -d "{\"pin\":\"$pin\",\"name\":\"$name\"}" | grep -Eq '"status": ?"?true'; then # (Boost JSON: "status": "true")
            echo "paired: Moonlight on $name can stream izels-pi4 now"
          else
            echo "not paired: wrong PIN/password, or Sunshine isn't running (journalctl --user -u sunshine)" >&2
            exit 1
          fi
        '')
      ];

      # Virtual mouse/keyboard for the remote client.
      users.users.${cfg.user}.extraGroups = [ "uinput" "input" ];

      # Start with the user session and retry until Hyprland's Wayland socket exists (Hyprland's
      # exec-once `dbus-update-activation-environment --systemd WAYLAND_DISPLAY ...` exports it).
      # Kept here, not in the Hyprland config, so enabling streaming doesn't touch other images.
      systemd.user.services.sunshine = {
        wantedBy = [ "default.target" ];
        startLimitIntervalSec = lib.mkForce 0; # retry indefinitely
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = lib.mkForce "10s";
        };
      };

      systemd.user.services.sunshine.serviceConfig.ExecStartPre = [
        # Started with the user session, usually before Hyprland: without its Wayland socket
        # Sunshine stays up with no capture ("Unable to find display or encoder") and never
        # retries. Fail instead, so Restart= tries again every 10 s until Hyprland is up.
        # ($$: the shell expands it, not systemd.)
        ("${pkgs.bash}/bin/sh -c 'test -n \"$$WAYLAND_DISPLAY\" && test -S \"$$XDG_RUNTIME_DIR/$$WAYLAND_DISPLAY\" "
          + "|| { echo waiting for Hyprland; exit 1; }'")
        # Web UI credentials on first start (pairing a Moonlight client needs the web UI): your
        # user and sos.password (passwords.nix; first start only: changing it later is in the web UI).
        ("-" + pkgs.writeShellScript "sunshine-first-credentials" ''
          mkdir -p ${state}
          test -s ${state}/sunshine_state.json || ${lib.getExe config.services.sunshine.package} \
            credentials_file=${state}/sunshine_state.json --creds ${cfg.user} ${lib.escapeShellArg config.sos.password}
        '')
      ];
    })

    (lib.mkIf cfg.moonlight.enable {
      # moonlight-embedded: made for the Raspberry Pi; far lighter than moonlight-qt (no Qt 6).
      # Lean deps: headless FFmpeg (the one Sunshine uses) and SDL without ibus (input methods:
      # its cross build fails), JACK and X11, none of which a fullscreen stream client needs.
      environment.systemPackages = [
        (pkgs.moonlight-embedded.override {
          ffmpeg = pkgs.ffmpeg-headless;
          SDL2 = pkgs.sdl2-compat.override {
            # (its own test suite timed out on a busy Pi: nixpkgs' sdl3 is tested by Hydra already)
            sdl3 = (pkgs.sdl3.override { ibusSupport = false; jackSupport = false; x11Support = false; })
              .overrideAttrs { doCheck = false; };
          };
        })
      ];
    })
  ];
}
