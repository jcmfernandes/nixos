{inputs, ...}: {
  flake.nixosModules.mise = {pkgs, ...}: let
    # Stable lags mise by months; unstable tracks it closely. `usage` comes
    # along so the completion helper matches the mise calling it.
    unstable = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};

    # Upstream's static musl release, until nixpkgs passes 2026.11.6. Drop
    # this and go back to unstable.mise once it does. Zsh completions come
    # from oh-my-zsh's mise plugin, so only the binary and man page are kept.
    mise = let
      inherit (pkgs.stdenv.hostPlatform) system;
      arch = {
        x86_64-linux = "x64";
        aarch64-linux = "arm64";
      };
      hash = {
        x86_64-linux = "sha256-Y/EbOXNBFh2jV4kN90Rgbq5HNPit+pJT/+/GwQZZBCQ=";
        aarch64-linux = "sha256-4y7isUsVduyTTh+vcRsIfyo4uFQEz0fNo4i8XSKUiYY=";
      };
    in
      pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
        pname = "mise";
        version = "2026.12.6";
        src = pkgs.fetchurl {
          url = "https://github.com/jdx/mise/releases/download/v${finalAttrs.version}/mise-v${finalAttrs.version}-linux-${arch.${system}}-musl.tar.gz";
          hash = hash.${system};
        };
        installPhase = ''
          install -Dm755 bin/mise $out/bin/mise
          install -Dm644 man/man1/mise.1 $out/share/man/man1/mise.1
        '';
      });
  in {
    # mise: polyglot per-project tool/runtime version manager. The interactive
    # shell activates it via `mise activate zsh` (homeModules.shell).
    #
    # `usage` is a hard runtime dependency of mise's shell completions --
    # mise shells out to it to render them, and without it every completion
    # attempt errors with "usage CLI not found".
    environment.systemPackages = [mise unstable.usage];

    # Force mise to fetch precompiled binaries instead of building from source.
    # Source builds of node/python shell out to a bootstrap `python`, which
    # NixOS does not provide on PATH, so they fail. This keeps mise on the
    # FHS-linked prebuilt path that nix-ld below makes runnable.
    environment.sessionVariables = {
      MISE_NODE_COMPILE = "0";
      MISE_PYTHON_COMPILE = "0";
    };

    # mise installs mostly precompiled, FHS-linked binaries (node, go, the
    # standalone Python/Ruby builds, ...). nix-ld provides the dynamic loader
    # at the FHS path plus common libraries so those binaries run on NixOS.
    # Add to `libraries` if a specific tool reports a missing .so.
    programs.nix-ld.enable = true;
    programs.nix-ld.libraries = with pkgs; [
      zlib
      openssl
      stdenv.cc.cc.lib
    ];
  };
}
