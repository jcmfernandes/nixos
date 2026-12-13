{inputs, ...}: {
  flake.homeModules.shell = {
    config,
    osConfig,
    lib,
    pkgs,
    ...
  }: let
    nix-check-bin = pkgs.writeShellApplication {
      name = "nix-check-bin";
      text = ''
        $EDITOR "$(nix build "$1" --no-link --print-out-paths)/bin"
      '';
    };
    claude-code = inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;
    blacksmith-cli = inputs.blacksmith-cli.packages.${pkgs.stdenv.hostPlatform.system}.blacksmith-cli;
    claude-agents-scoped = inputs.claude-agents-scoped.packages.${pkgs.stdenv.hostPlatform.system}.claude-agents-scoped;
  in {
    # Plain zsh as the login shell; hm owns ~/.zshrc and ~/.zshenv directly
    # (the ZDOTDIR-redirect wrapper from modules/wrappedPrograms/ is gone).
    programs.zsh = {
      enable = true;
      # Keep the dotfiles at ~/ and silence the upstream default-change
      # warning.
      dotDir = config.home.homeDirectory;
      # No theme set: the prompt comes from starship (below), which runs
      # after oh-my-zsh's init and overrides any OMZ prompt.
      oh-my-zsh = {
        enable = true;
        # oh-my-zsh comes from the personal fork (flake input `ohmyzsh`)
        # rather than nixpkgs' pin: its master is upstream plus the fixes
        # carried locally while they wait upstream -- currently the mise
        # plugin's completion job, which prompted on the terminal and left
        # ghostel panes without a visible cursor. Everything else about the
        # nixpkgs derivation (the $ZSH rewrite, disabled auto-update, the
        # unfunctioned self-updaters) still applies; only the source moves.
        package = pkgs.oh-my-zsh.overrideAttrs (_: {
          src = inputs.ohmyzsh;
          version = inputs.ohmyzsh.shortRev;
        });
        # The plugin list from dotfiles2 (the admin machine), minus two:
        # starship (hm's starship module injects the init itself) and z
        # (programs.zoxide below replaces it). Plugins for tools karma does
        # not ship are kept on purpose: they are inert without the tool and
        # keep the list in sync with the admin machine. The mise plugin
        # activates mise when the host installs it (see
        # modules/nixos/features/mise.nix).
        plugins = [
          "git"
          "cp"
          "gh"
          "sudo"
          "gpg-agent"
          "extract"
          "mise"
          "direnv"
          "tmux"
          "colored-man-pages"
          "history-substring-search"
          "fzf"
          "web-search"

          # emacs (lol)
          "emacs"

          # containers & infra
          "docker"
          "docker-compose"
        ];
        # Auto-sourced *.zsh drop-in dir; the ghostel/emacs integration
        # below lands there.
        custom = "${config.xdg.configHome}/omz";
        extraConfig = ''
          COMPLETION_WAITING_DOTS="true"
          HIST_STAMPS="yyyy-mm-dd"
        '';
      };
      # Claude Code through OpenRouter. --settings layers on top of the user
      # settings; the picker lists only these models. The key is read from the
      # sops secret at call time, so it never sits in the shell environment.
      # Only defined on hosts that declare the secret.
      initContent = lib.mkIf (osConfig.sops.secrets ? openrouter_api_key) ''
        claude-or() {
          ANTHROPIC_BASE_URL="https://openrouter.ai/api" \
          ANTHROPIC_AUTH_TOKEN="$(< ${osConfig.sops.secrets.openrouter_api_key.path})" \
          ANTHROPIC_API_KEY="" \
          claude --settings '{
            "modelPicker": {
              "replaceBuiltInOptions": true,
              "options": [
                { "model": "qwen/qwen3.8-flash", "label": "qwen/qwen3.8-flash" },
                { "model": "z-ai/glm-5.3", "label": "z-ai/glm-5.3" },
                { "model": "deepseek/deepseek-v4.1-flash", "label": "deepseek/deepseek-v4.1-flash" }
              ]
            }
          }' "$@"
        }
      '';
    };

    # Prompt (gruvbox powerline config carried over from dotfiles2).
    programs.starship.enable = true;
    xdg.configFile."starship.toml".source = ./shell/starship.toml;

    # Smarter cd; the module wires the zsh init the bare package lacked.
    programs.zoxide.enable = true;

    home.sessionPath = ["$HOME/bin"];

    # nano, as a default: homeModules.emacs overrides both with emacsclient on
    # hosts that run the emacs daemon. Headless hosts keep this --
    # nix-check-bin above shells out to $EDITOR.
    home.sessionVariables.EDITOR = lib.mkDefault (lib.getExe pkgs.nano);
    home.sessionVariables.VISUAL = lib.mkDefault (lib.getExe pkgs.nano);

    # Point Docker-API clients (testcontainers, Docker SDKs, act, IDE docker
    # plugins) at rootless podman's socket -- they'd otherwise probe
    # /var/run/docker.sock, which doesn't exist here (dockerCompat only ships
    # the `docker` CLI shim, and dockerSocket is off). The CLI shim and
    # podman-compose talk to podman directly and ignore this.
    # Set twice on purpose: home.sessionVariables reaches interactive shells,
    # systemd.user.sessionVariables reaches GUI apps started by the user
    # manager. Both expand $XDG_RUNTIME_DIR at read time, so no uid is baked in.
    home.sessionVariables.DOCKER_HOST = "unix://$XDG_RUNTIME_DIR/podman/podman.sock";
    systemd.user.sessionVariables.DOCKER_HOST = "unix://\${XDG_RUNTIME_DIR}/podman/podman.sock";

    # Have Node (and so Claude Code) trust the system CA store on top of its
    # bundled roots, so local dev stacks' mkcert-signed https endpoints verify
    # (the hosts add the mkcert CA through security.pki). Set twice, as above.
    home.sessionVariables.NODE_USE_SYSTEM_CA = "1";
    systemd.user.sessionVariables.NODE_USE_SYSTEM_CA = "1";

    # The CLI toolchain, previously baked into the wrapped shell's PATH;
    # the per-user profile now carries it.
    home.packages = with pkgs; [
      ###
      ### nix tooling
      # Search NixOS/home-manager option and nixpkgs function docs from the CLI.
      manix
      # TUI for browsing flake outputs and config attrsets as a tree.
      nix-inspect
      # Nix helper: nicer rebuild diffs, generation cleanup, search.
      nh
      # Open a freshly built derivation's bin/ in $EDITOR (defined above).
      nix-check-bin

      ###
      ### dev environments & containers
      # Reproducible per-project dev shells (this repo's .envrc uses it).
      devenv
      # docker-compose-style workflows on top of podman.
      podman-compose

      ###
      ### version control
      # TUI frontend for git.
      lazygit
      # GitHub CLI.
      gh
      # Blacksmith CLI: CI logs, job metrics, caches, testboxes. Auto-updated
      # via the blacksmith-cli flake.
      blacksmith-cli

      ###
      ### build systems
      gnumake
      cmake

      ###
      ### shell navigation & search
      # Fuzzy finder for anything line-based (files, history, pids).
      fzf
      # Modern ls replacement.
      eza
      # Modern find replacement.
      fd
      # Fast recursive grep.
      ripgrep

      ###
      ### system & processes
      # Symlink-farm manager; deploys hand-managed dotfiles (e.g. ~/.emacs.d
      # from a dotfiles checkout) without hm involvement.
      stow
      # Fancier resource monitor.
      btop
      # Kill processes by name.
      killall
      # System info splash for the terminal.
      fastfetch
      # Disk usage as a readable tree (du replacement).
      dust
      # Identify what a file actually is.
      file

      ###
      ### archives
      unzip
      zip
      p7zip

      ###
      ### network & remote
      # Non-interactive downloader.
      wget
      # Mount remote directories over ssh.
      sshfs
      # Doesn't need an explanation.
      openssl
      # OpenPGP encryption/signing (gpg, gpg-agent).
      gnupg
      # DNS lookups (dig, nslookup).
      dnsutils

      ###
      ### media & images
      # Convert/resize/manipulate images from the CLI.
      imagemagick
      # Audio/video transcoding swiss army knife (also provides ffplay).
      ffmpeg-full
      # Download video/audio from the web.
      yt-dlp

      ###
      ### editing
      # nano for life.
      nano
      # Parser toolkit CLI; editors use it for grammars.
      tree-sitter
      # Document converter.
      pandoc
      # JSON processor.
      jq
      # jq wrapper for YAML/XML/TOML.
      yq

      ###
      ### agentic coding harnesses
      # Auto-updated via the claude-code-nix flake.
      claude-code
      # `claude agents` listing one repository's sessions, worktrees included.
      claude-agents-scoped
    ];

    # Claude Code's background-session supervisor, run as the service
    # `claude daemon install` would write (install is gated off upstream).
    # Otherwise the first `claude` spawns it on demand into its own cgroup --
    # usually emacs.service -- and it and its sessions die with that unit.
    # Unit name and `--origin service` match upstream's, so the CLI treats it
    # as the installed service: on-demand daemons yield to it, and it never
    # idles out. A new claude-code store path changes ExecStart, so a rebuild
    # restarts it on the new version; a service daemon is never replaced by a
    # newer client.
    systemd.user.services."com.anthropic.claude-daemon" = {
      Unit = {
        Description = "Claude Daemon";
        After = ["network-online.target"];
        StartLimitIntervalSec = 60;
        StartLimitBurst = 10;
      };
      Service = {
        ExecStart = "${claude-code}/bin/claude daemon run --origin service";
        Restart = "always";
        RestartSec = 1;
        # Upstream's unit keeps the default control-group mode. Background
        # sessions live in this cgroup; process mode lets them outlive a
        # daemon restart, and the successor re-adopts them.
        KillMode = "process";
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
