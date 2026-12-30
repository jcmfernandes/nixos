{self, ...}: {
  # What only a graphical host adds on top of nixosModules.jcmfernandes:
  # the device groups (input, display, GPU) and the GUI home modules.
  # Service groups (networkmanager, libvirtd) follow the service in
  # ./default.nix instead. Both lists merge with the base module's --
  # extraGroups concatenates, and each definition of
  # home-manager.users.jcmfernandes is another module whose imports are all
  # honoured.
  flake.nixosModules.jcmfernandesDesktop = {
    users.users.jcmfernandes.extraGroups = [
      "input"
      "uinput"
      "video"
      "render"
    ];

    home-manager.users.jcmfernandes.imports = [
      self.homeModules.yubikey-ssh
      self.homeModules.gpg
      self.homeModules.noctalia
      self.homeModules.which-key
      self.homeModules.kitty
      self.homeModules.niri
      self.homeModules.gtk
      self.homeModules.desktop-apps
      self.homeModules.insync
      self.homeModules.fonts
      self.homeModules.flatpak
      self.homeModules.firefox
      self.homeModules.emacs
      self.homeModules.argh
      self.homeModules.enchant
      self.homeModules.easyeffects
      self.homeModules.upsIndicator
    ];

    # Pin Firefox as the default browser; with Chromium also installed,
    # the unpinned fallback could pick either. Sioyek for PDFs. System-wide,
    # so the user's mutable ~/.config/mimeapps.list stays untouched.
    xdg.mime.defaultApplications = {
      "text/html" = "firefox.desktop";
      "x-scheme-handler/http" = "firefox.desktop";
      "x-scheme-handler/https" = "firefox.desktop";
      "application/pdf" = "sioyek.desktop";
    };

    # Secrets shared by the desktop hosts, in one file encrypted to just
    # them (see .sops.yaml). Read by claude-or (homeModules.shell) and argh.
    sops.secrets.openrouter_api_key = {
      sopsFile = "${self}/secrets/desktop.yaml";
      owner = "jcmfernandes";
    };
  };
}
