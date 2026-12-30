_: {
  # argh, an agent harness that editors attach to (~/own_devel/argh). As a
  # service for the reason claude-daemon is one (see shell.nix): spawned by the
  # first editor, it would live and die with emacs.service. The binary and
  # ~/.config/argh/argh.toml are managed by hand; without the binary the unit
  # is skipped.
  flake.homeModules.argh = {
    systemd.user.services.argh = {
      Unit = {
        Description = "argh agent server";
        ConditionPathExists = "%h/.local/bin/argh";
        # Keep trying while a server that an editor spawned holds the lock.
        StartLimitIntervalSec = 0;
      };
      Service = {
        ExecStart = "%h/.local/bin/argh serve";
        Restart = "always";
        RestartSec = 2;
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
