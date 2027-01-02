{
  flake.homeModules.easyeffects = {
    lib,
    pkgs,
    ...
  }: let
    # The convolver kernels the presets reference by "kernel-name". Presets
    # only store the name; the .irs binary must sit in the irs data dir or
    # the convolver silently loads nothing. Linked per-file (not as a
    # directory) so ~/.local/share/easyeffects/irs stays writable for
    # IRs imported through the app.
    irsNames = [
      "Bowers & Wilkins PX7 S3 (ANC on, position 1) minimum phase 48000Hz.irs"
      "results_oratory1990_harman_over-ear_2018_Sony WH-1000XM3_Sony WH-1000XM3 minimum phase 48000Hz.irs"
    ];

    # Easy Effects' virtual sink (easyeffects_sink) is the PipeWire default
    # output, so it is the sink the volume keys and noctalia's volume widget
    # read and change. Out of the box that sink ignores its own volume/mute
    # state (monitor.channel-volumes = false): changing it changes nothing
    # audible, and the bar shows its stale value while the keys silently
    # fall back to the hidden hardware volume.
    #
    # Easy Effects' "Activate monitor channel volumes" preference flips
    # monitor.channel-volumes to true on both its virtual devices, making the
    # virtual sink's volume and mute state the real ones the hardware obeys.
    # There is no CLI flag for it, so write it into the app-managed KConfig
    # file before the daemon starts (kwriteconfig merges just this key; the
    # rest of the file -- device selection, window geometry -- stays
    # unmanaged mutable state).
    monitorChannelVolumes = lib.getExe (pkgs.writeShellApplication {
      name = "easyeffects-monitor-channel-volumes";
      runtimeInputs = [pkgs.kdePackages.kconfig];
      text = ''
        kwriteconfig6 \
          --file "''${XDG_CONFIG_HOME:-$HOME/.config}/easyeffects/db/easyeffectsrc" \
          --group Audio \
          --key activateMonitorChannelVolumes true
      '';
    });
  in {
    # HM-managed systemd user service; auto-loads BW at startup. Device
    # selection, window geometry, and the rest of the db/*rc runtime state
    # stay mutable and unmanaged -- only the output effect chains and the
    # monitor-channel-volumes setting above are declarative here.
    # (programs.dconf.enable, which the daemon needs, is set system-wide in
    # features/desktop.nix.)
    services.easyeffects = {
      enable = true;
      preset = "BW";
      extraPresets = {
        BW = builtins.fromJSON (builtins.readFile ./easyeffects/BW.json);
        XM3 = builtins.fromJSON (builtins.readFile ./easyeffects/XM3.json);
      };
    };

    # Apply the setting before every start, so a config change (or a wiped
    # ~/.config/easyeffects) cannot silently bring the broken behaviour back.
    systemd.user.services.easyeffects.Service.ExecStartPre = monitorChannelVolumes;

    # Filenames contain spaces/&/parens, so source is the store dir path
    # coerced to a string plus the name (a bare Nix path literal cannot hold
    # spaces).
    xdg.dataFile = lib.listToAttrs (map (n:
      lib.nameValuePair "easyeffects/irs/${n}" {
        source = "${./easyeffects/irs}/${n}";
      })
    irsNames);
  };
}
