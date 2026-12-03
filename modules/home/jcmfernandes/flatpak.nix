{inputs, ...}: {
  flake.homeModules.flatpak = {
    imports = [inputs.nix-flatpak.homeManagerModules.nix-flatpak];

    # Apps better delivered via Flathub than nixpkgs (fresher Slack/Zoom,
    # sandboxed). nix-flatpak installs/updates these on activation, so the
    # set stays declarative -- now user-scope instead of system-scope.
    # services.flatpak.enable (the system daemon) is set in the host config.
    services.flatpak = {
      remotes = [
        {
          name = "flathub";
          location = "https://flathub.org/repo/flathub.flatpakrepo";
        }
      ];
      packages = [
        "com.spotify.Client"
        "com.slack.Slack"
        "us.zoom.Zoom"
        "com.github.tchx84.Flatseal"
        "com.discordapp.Discord"
        "org.signal.Signal"
      ];
      # Lets sandboxed GTK load the host theme linked by homeModules.gtk.
      overrides.settings.global.Context.filesystems = ["xdg-data/themes:ro" "/nix/store:ro"];
    };

    # Flatpak resolves an app's `xdg-download` permission through
    # user-dirs.dirs; without the file the sandbox gets no Downloads.
    xdg.userDirs = {
      enable = true;
      # Nothing here reads XDG_*_DIR; explicit to skip the stateVersion warning.
      setSessionVariables = false;
    };
  };
}
