{
  flake.homeModules.gtk = {
    config,
    pkgs,
    ...
  }: let
    theme-name = "Gruvbox-Green-Dark-Medium";
    theme-package = pkgs.gruvbox-gtk-theme.override {
      colorVariants = ["dark"];
      sizeVariants = ["standard"];
      themeVariants = ["green"];
      tweakVariants = ["medium" "macos"];
    };

    icon-theme-package = pkgs.gruvbox-plus-icons;
    icon-theme-name = "Gruvbox-Plus-Dark";
  in {
    # Replaces the old system-wide mechanisms (/etc/xdg settings.ini, global
    # GTK_THEME, system dconf profile): hm writes the per-user gtk-3.0/gtk-4.0
    # settings and the org/gnome/desktop/interface dconf keys.
    gtk = {
      enable = true;
      theme = {
        name = theme-name;
        package = theme-package;
      };
      iconTheme = {
        name = icon-theme-name;
        package = icon-theme-package;
      };
      colorScheme = "dark";
      # Theme gtk4 like gtk3 (the upstream default flips to null at
      # stateVersion 26.05; we want the themed behavior either way).
      gtk4.theme = config.gtk.theme;
    };

    # Nothing installed a cursor theme before this, so no `cursors` directory
    # existed anywhere on XCURSOR_PATH and clients fell back to niri's built-in
    # pointer, which ignores the output scale -- tiny on a 2.5x display. This
    # puts Adwaita's cursors in the user profile (and on XCURSOR_PATH) and
    # points GTK at them; homeModules.niri names the same theme and size so the
    # compositor-drawn pointer matches.
    home.pointerCursor = {
      enable = true;
      name = "Adwaita";
      package = pkgs.adwaita-icon-theme;
      size = 24;
      gtk.enable = true;
    };

    # Carried over for parity with the old environment.variables.GTK_THEME;
    # lands in ~/.config/environment.d/ so the whole graphical session
    # (niri runs as a user service) sees it.
    systemd.user.sessionVariables.GTK_THEME = theme-name;

    # Flatpak sandboxes can't see the profile's share/themes, so GTK in them
    # falls back to light Adwaita. Sandboxes read ~/.local/share/themes;
    # homeModules.flatpak grants them access to it and to the store it links into.
    xdg.dataFile."themes/${theme-name}".source = "${theme-package}/share/themes/${theme-name}";

    # Parity with the old module, which installed these system-wide.
    home.packages = [pkgs.gtk3 pkgs.gtk4];
  };
}
