{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.moonConfiguration = {
    config,
    pkgs,
    lib,
    ...
  }: let
    jcmfernandesAuthorizedKeys =
      lib.filter (s: s != "")
      (lib.splitString "\n" (lib.fileContents inputs.jcmfernandes-keys));

    # Shared source of truth for the subdomains Caddy fronts on moon. The
    # opentofu/infra stack reads the same file to provision matching CNAME
    # records at Njalla — add/remove entries here and both apply.
    domains = builtins.fromJSON (builtins.readFile ./domains.json);
    apex = "moreirafernandes.com";

    ntfyNotify = pkgs.writeShellApplication {
      name = "ntfy-notify";
      runtimeInputs = with pkgs; [curl coreutils gawk];
      text = ''
        set -eu
        subject=""
        while getopts 's:i:' opt; do
          case "$opt" in
            s) subject="$OPTARG" ;;
            i) : ;;
            *) : ;;
          esac
        done
        shift $((OPTIND - 1))

        body=$(cat)

        # If no -s (smartd mailer path), extract subject and body from RFC822-style input.
        if [ -z "$subject" ]; then
          subject=$(printf '%s\n' "$body" | awk -F': *' '/^Subject:/ {sub(/^Subject: */,""); print; exit}') || true
          body=$(printf '%s\n' "$body" | awk 'started {print} !started && /^$/ {started=1}')
        fi
        [ -z "$subject" ] && subject="moon alert"

        url=$(cat ${config.sops.secrets.ntfy_url.path})

        curl -fsS --max-time 10 --retry 3 --retry-delay 5 \
          -H "Title: $subject" \
          -H "Priority: high" \
          -H "Tags: warning" \
          --data-binary "$body" \
          "$url" >/dev/null
      '';
    };
  in {
    imports = [
      self.nixosModules.moonHardware
      self.nixosModules.moonOverlays
      self.nixosModules.base
      self.nixosModules.nix
      self.nixosModules.persistenceDefaults
      inputs.nixarr.nixosModules.default
      inputs.sops-nix.nixosModules.sops

      # The shell (zsh/oh-my-zsh/CLI tools) via the shared account; mise's
      # binary and nix-ld come from the system side.
      self.nixosModules.jcmfernandes
      self.nixosModules.mise
      inputs.home-manager.nixosModules.home-manager
    ];

    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
    };

    sops = {
      defaultSopsFile = "${self}/secrets/moon.yaml";
      age.sshKeyPaths = ["/etc/ssh/ssh_host_ed25519_key"];
      secrets = {
        luks_das_key = {};
        tailscale_authkey = {};
        restic_password = {};
        ntfy_url = {};
        caddy_env = {restartUnits = ["caddy.service"];};
        njalla_ddns_env = {restartUnits = ["njalla-ddns.service"];};
        restic_env = {
          restartUnits = [
            "restic-backups-immich.service"
            "restic-backups-state.service"
          ];
        };
        restic_immich_repo = {restartUnits = ["restic-backups-immich.service"];};
        restic_state_repo = {restartUnits = ["restic-backups-state.service"];};
        nix_remote_builder_key = {};
      };
    };

    # Offload builds to vivivi (OCI aarch64, 16 KiB pages — matches moon's
    # ABI exactly). ssh-ng over the tailnet, authenticated with a dedicated
    # ed25519 key whose private half lives in sops; vivivi's host pubkey is
    # pinned in programs.ssh.knownHosts (base module) so the daemon never
    # prompts.
    nix.distributedBuilds = true;
    nix.settings.max-jobs = 0;
    nix.buildMachines = [
      {
        hostName = "vivivi";
        systems = ["aarch64-linux"];
        protocol = "ssh-ng";
        sshUser = "nix-ssh";
        sshKey = config.sops.secrets.nix_remote_builder_key.path;
        maxJobs = 4;
        speedFactor = 4;
        supportedFeatures = ["kvm" "big-parallel" "nixos-test" "benchmark"];
      }
    ];

    # nixpkgs.overlays: see moonOverlays.

    # smartd.devices, sysctl, bootloader: see moonHardware.
    services.smartd = {
      enable = true;
      autodetect = false;
      defaults.monitored = "-a -d sat -o on -S on -n standby,q -s (S/../.././03|L/../../7/02) -W 4,40,50";
      notifications.mail = {
        enable = true;
        recipient = "root";
        mailer = "${ntfyNotify}/bin/ntfy-notify";
      };
    };

    # smartd's long self-test only checks drive media; btrfs scrub checks
    # filesystem data via checksums — the only thing that catches bit-rot.
    services.btrfs.autoScrub = {
      enable = true;
      interval = "monthly";
      fileSystems = ["/mnt/disk1" "/mnt/disk2" "/mnt/disk3"];
    };

    # btrfs-scrub-*.service only "fails" if the scrub command errors. If it
    # completes but finds corrupted/uncorrectable extents, that's logged but
    # the unit succeeds — so we post-check status and ntfy on any nonzero
    # error count. Triggered after the scheduled scrub finishes.
    systemd.services.btrfs-scrub-report = {
      description = "Report btrfs scrub errors to ntfy";
      path = [pkgs.btrfs-progs pkgs.coreutils pkgs.gawk ntfyNotify];
      serviceConfig.Type = "oneshot";
      script = ''
        for m in /mnt/disk1 /mnt/disk2 /mnt/disk3; do
          mountpoint -q "$m" || continue
          status=$(btrfs scrub status -R "$m" 2>/dev/null || true)
          errs=$(printf '%s\n' "$status" \
            | awk -F: '/_errors:/ {gsub(/ /,"",$2); sum+=$2} END {print sum+0}')
          if [ "$errs" -gt 0 ]; then
            printf '%s\n\n%s\n' "$m reported $errs scrub error(s)." "$status" \
              | ntfy-notify -s "btrfs scrub errors: $m" root
          fi
        done
      '';
    };

    systemd.timers.btrfs-scrub-report = {
      description = "Check btrfs scrub results after monthly scrub";
      wantedBy = ["timers.target"];
      # autoScrub fires at the monthly tick (1st 00:00); scrub of three ~370G
      # SMR disks finishes in well under a day. Inspect status on the 2nd.
      timerConfig = {
        OnCalendar = "*-*-02 03:00:00";
        Persistent = true;
        Unit = "btrfs-scrub-report.service";
      };
    };

    systemd.services.disk-usage-alert = {
      description = "Alert via ntfy when any btrfs branch exceeds 80% usage";
      path = [pkgs.coreutils pkgs.gawk ntfyNotify];
      serviceConfig.Type = "oneshot";
      script = ''
        threshold=80
        for m in /mnt/disk1 /mnt/disk2 /mnt/disk3; do
          [ -d "$m" ] && mountpoint -q "$m" || continue
          pct=$(df -P "$m" | awk 'NR==2 {print $5}' | tr -d '%')
          if [ "$pct" -gt "$threshold" ]; then
            printf '%s is at %s%% usage (threshold %s%%)' "$m" "$pct" "$threshold" \
              | ntfy-notify -s "Disk usage alert: $m" root
          fi
        done
      '';
    };

    systemd.timers.disk-usage-alert = {
      description = "Periodic disk usage check";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "15min";
        OnUnitActiveSec = "24h";
        Unit = "disk-usage-alert.service";
      };
    };

    # hd-idle systemd unit: see moonHardware.

    networking = {
      hostName = "moon";
      # hostId is set in hardware.nix
    };

    time.timeZone = "Europe/Lisbon";

    # Keep the journal in RAM, capped so it can't pressure the /run tmpfs.
    # `settings.Journal.*` is the 26.11 spelling; 26.05 uses these two.
    services.journald = {
      storage = "volatile";
      extraConfig = "RuntimeMaxUse=128M";
    };

    # stable 26.05 pins immich 2.7.5 and marks it insecure
    # (CVE-2026-59258, CVE-2026-82272). moon already runs 2.7.5, so this
    # allowance does not change its actual exposure, and Immich here is
    # reachable only over the tailnet -- its subdomain CNAMEs to moon's
    # tailscale IP, so there is no public path to it. Accepted pending a
    # stable backport.
    #
    # This pin is version-exact on purpose: when stable bumps immich to
    # anything else, evaluation fails naming the new version, which forces
    # a fresh decision instead of carrying the allowance forward silently.
    # Delete this the moment 26.05 ships a fixed immich.
    nixpkgs.config.permittedInsecurePackages = ["immich-2.7.5"];

    # The jcmfernandes account (shell, password, keys) comes from
    # nixosModules.jcmfernandes; moon only adds the group it needs on top.
    users.users.jcmfernandes.extraGroups = ["video"];

    # The config owns the passwords. With the nixpkgs default of true,
    # hashedPassword is applied only when a user is first created, so the
    # shared password would be silently ignored here: this account already
    # exists, created with "!". The same thing happened on vivivi.
    users.mutableUsers = false;

    users.users.root = {
      hashedPassword = "!";
      initialHashedPassword = lib.mkForce null;
      openssh.authorizedKeys.keys = jcmfernandesAuthorizedKeys;
    };

    security.sudo.wheelNeedsPassword = false;

    environment.systemPackages = with pkgs; [
      mergerfs
      smartmontools
    ];

    # crypttab generated in hardware.nix from the disks attrset.
    system.activationScripts.luksKey = lib.stringAfter ["setupSecrets"] ''
      install -d -m 700 -o root -g root /var/lib/luks-keys
      umask 277
      cp -f ${config.sops.secrets.luks_das_key.path} /var/lib/luks-keys/das.key.tmp
      mv -f /var/lib/luks-keys/das.key.tmp /var/lib/luks-keys/das.key
      chmod 400 /var/lib/luks-keys/das.key
    '';

    fileSystems = {
      "/mnt/disk1" = {
        device = "/dev/mapper/data1";
        fsType = "btrfs";
        options = ["compress=zstd:3" "noatime" "nofail"];
      };
      "/mnt/disk2" = {
        device = "/dev/mapper/data2";
        fsType = "btrfs";
        options = ["compress=zstd:3" "noatime" "nofail"];
      };
      "/mnt/disk3" = {
        device = "/dev/mapper/data3";
        fsType = "btrfs";
        options = ["compress=zstd:3" "noatime" "nofail"];
      };
      "/data" = {
        device = "/mnt/disk1:/mnt/disk2:/mnt/disk3";
        fsType = "fuse.mergerfs";
        options = [
          "defaults"
          "allow_other"
          "use_ino"
          # Path-preserving variant of pfrd: new files/dirs are only created on
          # branches that already contain the parent path. Keeps a media type
          # confined to the disks that already hold it (fewer HDD spin-ups) and
          # avoids ENOENT crashes when a branch lacks the parent dir. The
          # tmpfiles.rules below seed the library skeleton on every branch.
          "category.create=eppfrd"
          "category.action=epall"
          "moveonenospc=true"
          "x-systemd.requires-mounts-for=/mnt/disk1"
          "x-systemd.requires-mounts-for=/mnt/disk2"
          "x-systemd.requires-mounts-for=/mnt/disk3"
        ];
      };
    };

    services.openssh = {
      enable = true;
      settings.PermitRootLogin = "prohibit-password";
      hostKeys = [
        {
          type = "ed25519";
          path = "/etc/ssh/ssh_host_ed25519_key";
        }
      ];
    };

    nixarr = {
      enable = true;
      stateDir = "/state/nixarr";
      mediaUsers = ["nixos"];
      plex.enable = true;
      jellyfin = {
        enable = true;
        openFirewall = true;
      };
      sonarr.enable = true;
      radarr.enable = true;
      bazarr.enable = true;
      prowlarr.enable = true;
      audiobookshelf.enable = true;
      shelfmark.enable = true;
      seerr.enable = true;
      qbittorrent = {
        enable = true;
        extraConfig = {
          Application = {
            "FileLogger\\Age" = 1;
            "FileLogger\\AgeType" = 1;
            "FileLogger\\Backup" = true;
            "FileLogger\\DeleteOld" = true;
            "FileLogger\\Enabled" = false;
            "FileLogger\\MaxSizeBytes" = 66560;
            "FileLogger\\Path" = "/state/nixarr/qbittorrent/qBittorrent/data/logs";
          };
          BitTorrent = {
            MergeTrackersEnabled = true;
            "Session\\AddTorrentStopped" = false;
            "Session\\AnnounceToAllTrackers" = true;
            "Session\\AnonymousModeEnabled" = false;
            "Session\\DHTEnabled" = true;
            "Session\\DefaultSavePath" = "/data/media/qbittorrent";
            "Session\\DisableAutoTMMByDefault" = false;
            "Session\\DisableAutoTMMTriggers\\CategorySavePathChanged" = false;
            "Session\\DisableAutoTMMTriggers\\DefaultSavePathChanged" = false;
            "Session\\Encryption" = 1;
            "Session\\ExcludedFileNames" = "";
            "Session\\GlobalDLSpeedLimit" = 0;
            "Session\\GlobalMaxInactiveSeedingMinutes" = 5;
            "Session\\GlobalMaxRatio" = 2;
            "Session\\GlobalMaxSeedingMinutes" = 60;
            "Session\\GlobalUPSpeedLimit" = 0;
            "Session\\IgnoreSlowTorrentsForQueueing" = true;
            "Session\\LSDEnabled" = true;
            "Session\\MaxActiveDownloads" = 10;
            "Session\\MaxActiveTorrents" = 10;
            "Session\\MaxActiveUploads" = 10;
            "Session\\MaxConnections" = 500;
            "Session\\MaxConnectionsPerTorrent" = 100;
            "Session\\MaxUploads" = 20;
            "Session\\MaxUploadsPerTorrent" = 4;
            "Session\\PeXEnabled" = true;
            "Session\\Port" = 6881;
            "Session\\Preallocation" = true;
            "Session\\QueueingSystemEnabled" = true;
            # qBittorrent-managed (random per-install SSL listen port).
            "Session\\SSL\\Port" = 58724;
            "Session\\ShareLimitAction" = "Remove";
            "Session\\SlowTorrentsDownloadRate" = 2;
            "Session\\SlowTorrentsInactivityTimer" = 60;
            "Session\\SlowTorrentsUploadRate" = 2;
            "Session\\TempPath" = "/data/media/qbittorrent/.incomplete";
            "Session\\TempPathEnabled" = false;
          };
          Core = {
            AutoDeleteAddedTorrentFile = "Never";
          };
          Meta = {
            # qBittorrent's internal config-format version; bumped by qBittorrent
            # itself on upgrade. Pinning it can suppress future migrations.
            MigrationVersion = 8;
          };
          Network = {
            "Proxy\\HostnameLookupEnabled" = false;
            "Proxy\\Profiles\\BitTorrent" = true;
            "Proxy\\Profiles\\Misc" = true;
            "Proxy\\Profiles\\RSS" = true;
          };
          Preferences = {
            "Advanced\\AnnounceToAllTrackers" = true;
            "Connection\\GlobalDLLimit" = 0;
            "Connection\\GlobalUPLimit" = 0;
            "Connection\\ResolvePeerCountries" = true;
            "Downloads\\PreAllocation" = true;
            "Downloads\\SavePath" = "/data/media/qbittorrent";
            "Downloads\\ScanDirsV2" = "{/data/media/qbittorrent/.watch:0}";
            "Downloads\\TempPath" = "/data/media/qbittorrent/.incomplete";
            "Downloads\\TempPathEnabled" = true;
            "ExecutionLog\\enabled" = false;
            "General\\Locale" = "en";
            "MailNotification\\req_auth" = true;
            "WebUI\\Address" = "*";
            "WebUI\\AlternativeUIEnabled" = false;
            "WebUI\\AuthSubnetWhitelistEnabled" = false;
            "WebUI\\CSRFProtection" = false;
            "WebUI\\HostHeaderValidation" = false;
            "WebUI\\LocalHostAuth" = false;
            "WebUI\\Port" = 8085;
            "WebUI\\RootFolder" = "";
          };
          RSS = {
            "AutoDownloader\\DownloadRepacks" = true;
            # Backslashes are doubled: the .conf stores QSettings-escaped regex,
            # so each on-disk `\\` needs `\\\\` in this Nix string literal.
            "AutoDownloader\\SmartEpisodeFilter" = "s(\\\\d+)e(\\\\d+), (\\\\d+)x(\\\\d+), \"(\\\\d{4}[.\\\\-]\\\\d{1,2}[.\\\\-]\\\\d{1,2})\", \"(\\\\d{1,2}[.\\\\-]\\\\d{1,2}[.\\\\-]\\\\d{4})\"";
          };
        };
        qui.enable = true;
      };
    };

    # nixarr's audiobookshelf module sets ProtectSystem=strict but only grants
    # ReadWritePaths=[stateDir], leaving the media library read-only inside the
    # service namespace. Uploads mkdir an author folder under the library, which
    # then fails with EROFS. Grant write access to the library tree (this list
    # concatenates with the module's stateDir entry).
    systemd.services.audiobookshelf.serviceConfig.ReadWritePaths = [
      "${config.nixarr.mediaDir}/library"
    ];

    virtualisation.podman.enable = true;
    virtualisation.oci-containers = {
      backend = "podman";
      containers.byparr = {
        image = "ghcr.io/thephaseless/byparr:2.1.0@sha256:01a46a2865d9a6db5eb8ead04ec0dd33b8fbe233e8565ae70b50d4cc0af4cfb0";
        ports = ["127.0.0.1:8191:8191"];
        autoStart = true;
      };
      containers.profilarr = {
        image = "docker.io/santiagosayshey/profilarr:v1.1.4@sha256:8a514f8429cd33885166facc9eb6504fa9ded056c737609e5e8ef32ae0afb350";
        ports = ["127.0.0.1:6868:6868"];
        environment.TZ = config.time.timeZone;
        volumes = ["/state/profilarr:/config"];
        autoStart = true;
      };
    };

    # HolyArrs: one app covering Sonarr/Radarr/Lidarr/Bazarr/Prowlarr/Seerr,
    # run next to them while it's evaluated. The release binary is static
    # (CGO_ENABLED=0), so it runs as-is. Only reachable through Caddy.
    users.users.holyarrs = {
      isSystemUser = true;
      group = "media";
    };

    systemd.services.holyarrs = let
      holyarrs = pkgs.stdenvNoCC.mkDerivation rec {
        pname = "holyarrs";
        version = "1.3.1";
        src = pkgs.fetchurl {
          url = "https://github.com/HolyArrs/HolyArrs/releases/download/${version}/holyarrs_${version}_linux_arm64.tar.gz";
          hash = "sha256-MWa6RovEp3WDsOh9/KqN4GMWQF/8S0SYq5V+Dqe+h2w=";
        };
        installPhase = "install -Dm755 holyarrs $out/bin/holyarrs";
      };
    in {
      description = "HolyArrs";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      wantedBy = ["multi-user.target"];
      # Don't let it write the library into an unmounted /data on the SD card.
      unitConfig.RequiresMountsFor = ["/data"];
      environment = {
        # Default is IPs and localhost only; Caddy forwards these names.
        HOLYARRS_ALLOWED_HOSTS = "holyarrs.${apex},holyarrs.internal.${apex}";
        HOLYARRS_TRUSTED_PROXIES = "127.0.0.1";
      };
      serviceConfig = {
        User = "holyarrs";
        Group = "media";
        UMask = "0002";
        ExecStart = "${holyarrs}/bin/holyarrs -config /state/holyarrs -addr 127.0.0.1:${toString domains.holyarrs.port}";
        # In-app restarts and backup restores exit and expect a restart.
        Restart = "always";
        RestartSec = 3;
        NoNewPrivileges = true;
        LimitNOFILE = 65536;
      };
    };

    services.immich = {
      enable = true;
      host = "127.0.0.1";
      mediaLocation = "/data/photos";
    };

    # Only reachable through Caddy. The Kindle (KOReader, OPDS) can't run
    # tailscale, so it uses https://calibre.internal.<apex>/opds over the
    # LAN. calibreLibrary must already hold a metadata.db; Calibre-Web can't
    # create one.
    services.calibre-web = {
      enable = true;
      group = "media";
      listen.ip = "127.0.0.1";
      options = {
        calibreLibrary = "${config.nixarr.mediaDir}/library/books";
        enableBookUploading = true;
      };
    };

    # Only reachable through Caddy. No admin panel (no ADMIN_TOKEN). Signups
    # are open only until the accounts exist; then set SIGNUPS_ALLOWED to
    # false.
    services.vaultwarden = {
      enable = true;
      domain = "vaultwarden.${apex}";
      config = {
        ROCKET_ADDRESS = "127.0.0.1";
        ROCKET_PORT = domains.vaultwarden.port;
        SIGNUPS_ALLOWED = true;
      };
    };

    # Do at most one RDB snapshot every 15 minutes, and only if there
    # are more changes.
    services.redis.servers.immich.save = [[900 1]];

    services.restic.backups.immich = {
      initialize = true;
      repositoryFile = config.sops.secrets.restic_immich_repo.path;
      passwordFile = config.sops.secrets.restic_password.path;
      environmentFile = config.sops.secrets.restic_env.path;
      paths = [
        "/data/photos"
        "/var/backup/immich-db.sql.gz"
      ];
      exclude = [
        "/data/photos/thumbs"
        "/data/photos/encoded-video"
      ];
      backupPrepareCommand = ''
        set -eu
        install -d -m 0700 -o root -g root /var/backup
        ${pkgs.util-linux}/bin/runuser -u immich -- \
          ${pkgs.postgresql}/bin/pg_dump --clean --if-exists immich \
          | ${pkgs.gzip}/bin/gzip -9 > /var/backup/immich-db.sql.gz
      '';
      timerConfig = {
        OnCalendar = "03:30";
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
      pruneOpts = [
        "--keep-daily 14"
        "--keep-weekly 8"
        "--keep-monthly 24"
      ];
    };

    services.restic.backups.state = {
      initialize = true;
      repositoryFile = config.sops.secrets.restic_state_repo.path;
      passwordFile = config.sops.secrets.restic_password.path;
      environmentFile = config.sops.secrets.restic_env.path;
      paths = [
        "/state/nixarr"
        "/state/profilarr"
        "/state/holyarrs"
        "/var/backup/sonarr.db"
        "/var/backup/radarr.db"
        "/var/backup/prowlarr.db"
        "/var/backup/bazarr.db"
        "/var/backup/profilarr.db"
        "/var/backup/shelfmark.db"
        "/var/backup/seerr.db"
        "/var/backup/calibre-web.db"
        "/var/backup/calibre-library.db"
        "/var/backup/holyarrs.db"
        "/var/backup/holyarrs-events.db"
        "/var/lib/vaultwarden"
        "/var/backup/vaultwarden.db"
        "/data/media/library/books"
        "/var/lib/tailscale/tailscaled.state"
      ];
      exclude = [
        "/state/nixarr/plex/Plex Media Server/Cache"
        "/state/nixarr/plex/Plex Media Server/Logs"
        "/state/nixarr/plex/Plex Media Server/Crash Reports"
        "/state/nixarr/jellyfin/cache"
        "/state/nixarr/jellyfin/log"
        "/state/nixarr/sonarr/sonarr.db"
        "/state/nixarr/sonarr/sonarr.db-shm"
        "/state/nixarr/sonarr/sonarr.db-wal"
        "/state/nixarr/radarr/radarr.db"
        "/state/nixarr/radarr/radarr.db-shm"
        "/state/nixarr/radarr/radarr.db-wal"
        "/state/nixarr/prowlarr/prowlarr.db"
        "/state/nixarr/prowlarr/prowlarr.db-shm"
        "/state/nixarr/prowlarr/prowlarr.db-wal"
        "/state/nixarr/bazarr/db/bazarr.db"
        "/state/nixarr/bazarr/db/bazarr.db-shm"
        "/state/nixarr/bazarr/db/bazarr.db-wal"
        "/state/nixarr/shelfmark/users.db"
        "/state/nixarr/shelfmark/users.db-shm"
        "/state/nixarr/shelfmark/users.db-wal"
        "/state/nixarr/seerr/db/db.sqlite3"
        "/state/nixarr/seerr/db/db.sqlite3-shm"
        "/state/nixarr/seerr/db/db.sqlite3-wal"
        "/state/profilarr/data/profilarr.db"
        "/state/profilarr/data/profilarr.db-shm"
        "/state/profilarr/data/profilarr.db-wal"
        "/data/media/library/books/metadata.db"
        "/data/media/library/books/metadata.db-shm"
        "/data/media/library/books/metadata.db-wal"
        "/state/holyarrs/holyarrs.db"
        "/state/holyarrs/holyarrs.db-shm"
        "/state/holyarrs/holyarrs.db-wal"
        "/state/holyarrs/holyarrs-events.db"
        "/state/holyarrs/holyarrs-events.db-shm"
        "/state/holyarrs/holyarrs-events.db-wal"
        "/var/lib/vaultwarden/db.sqlite3"
        "/var/lib/vaultwarden/db.sqlite3-shm"
        "/var/lib/vaultwarden/db.sqlite3-wal"
        "/var/lib/vaultwarden/icon_cache"
      ];
      backupPrepareCommand = ''
        set -eu
        install -d -m 0700 -o root -g root /var/backup
        for pair in \
          sonarr:/state/nixarr/sonarr/sonarr.db \
          radarr:/state/nixarr/radarr/radarr.db \
          prowlarr:/state/nixarr/prowlarr/prowlarr.db \
          bazarr:/state/nixarr/bazarr/db/bazarr.db \
          shelfmark:/state/nixarr/shelfmark/users.db \
          seerr:/state/nixarr/seerr/db/db.sqlite3 \
          profilarr:/state/profilarr/data/profilarr.db \
          calibre-web:/var/lib/calibre-web/app.db \
          calibre-library:/data/media/library/books/metadata.db \
          holyarrs:/state/holyarrs/holyarrs.db \
          holyarrs-events:/state/holyarrs/holyarrs-events.db \
          vaultwarden:/var/lib/vaultwarden/db.sqlite3; do
          name=''${pair%%:*}
          src=''${pair#*:}
          [ -f "$src" ] || continue
          ${pkgs.sqlite}/bin/sqlite3 "$src" ".backup /var/backup/$name.db"
        done
      '';
      timerConfig = {
        OnCalendar = "04:30";
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
      pruneOpts = [
        "--keep-daily 7"
        "--keep-weekly 4"
      ];
    };

    services.caddy = {
      enable = true;
      package = pkgs.caddy.withPlugins {
        plugins = ["github.com/caddy-dns/njalla@v0.0.0-20250823094507-f709141f1fe6"];
        # Vendor hash of caddy + the plugin above. It is tied to caddy's own
        # version, not just the plugin pin, so a nixpkgs caddy bump changes
        # it: this one is for 2.11.7. A stale value fails the build with
        # "hash mismatch in fixed-output derivation" and the correct hash in
        # the "got:" line.
        hash = "sha256-N5mVPAO9s1FYSyEvMEm9YGdl1YnnmxnXHiUuA2WHr6Y=";
      };
      environmentFile = config.sops.secrets.caddy_env.path;
      # Each service answers on two names: <name>.<apex> resolves to moon's
      # tailscale IP, <name>.internal.<apex> to its LAN IP (for LAN devices
      # that can't run tailscale). A wildcard covers one label only, hence
      # one site, and one certificate, per zone.
      virtualHosts = lib.genAttrs ["*.${apex}" "*.internal.${apex}"] (site: {
        # Default per-vhost logFormat writes an access-*.log file to the SD card
        # on every request. Send access logs to stderr -> journald (RAM-backed)
        # instead, keeping them queryable via `journalctl -u caddy` at no SD cost.
        logFormat = "output stderr";
        extraConfig = let
          zone = lib.removePrefix "*." site;
          matchers =
            lib.concatStringsSep "\n        "
            (lib.mapAttrsToList (name: _: "@${name} host ${name}.${zone}") domains);
          handlers =
            lib.concatStringsSep "\n        "
            (lib.mapAttrsToList
              (name: cfg: "handle @${name} { reverse_proxy 127.0.0.1:${toString cfg.port} }")
              domains);
        in ''
          tls {
            dns njalla {env.NJALLA_TOKEN}
            # Njalla's three nameservers sync slowly; asking for validation
            # straight away gets NXDOMAIN, which resolvers then cache.
            propagation_delay 2m
          }

          ${matchers}

          ${handlers}

          handle { abort }
        '';
      });
    };

    services.tailscale = {
      enable = true;
      useRoutingFeatures = "server";
      authKeyFile = config.sops.secrets.tailscale_authkey.path;
      extraSetFlags = [
        "--advertise-routes=192.168.44.0/24"
        "--advertise-exit-node"
      ];
    };

    # Publishes moon's tailscale IPv4 to njal.la as
    # moon.hosts.moreirafernandes.com, same as karma and vivivi. The LAN IP
    # this used to publish only worked from home; the tailnet address works
    # from anywhere and, on the LAN, tailscale still finds the direct path
    # over the local link. Note every service subdomain CNAMEs here
    # (opentofu/infra/dns.tf), so they become tailnet-only.
    #
    # The LAN IP goes to moon.internal.hosts.moreirafernandes.com, which the
    # <name>.internal service subdomains CNAME to, for LAN devices that
    # can't join the tailnet.
    systemd.services.njalla-ddns = {
      description = "Update Njalla DDNS records for moon";
      after = ["network-online.target" "tailscaled-autoconnect.service"];
      wants = ["network-online.target" "tailscaled-autoconnect.service"];
      # Retry a few times, then give up until the next timer tick.
      startLimitBurst = 4;
      startLimitIntervalSec = 120;
      path = [config.services.tailscale.package pkgs.curl pkgs.iproute2 pkgs.gawk];
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = config.sops.secrets.njalla_ddns_env.path;
        Restart = "on-failure";
        RestartSec = "20s";
      };
      script = ''
        ts_ip=$(tailscale ip -4 | head -n1)
        if [ -z "$ts_ip" ]; then
          echo "Could not determine tailscale IP" >&2
          exit 1
        fi
        curl -fsS --max-time 15 --retry 3 --retry-delay 5 \
          "https://njal.la/update/?h=moon.hosts.moreirafernandes.com&k=$DDNS_KEY&a=$ts_ip&quiet"

        lan_ip=$(ip -4 -o addr show dev end0 scope global | awk '{split($4, a, "/"); print a[1]; exit}')
        if [ -z "$lan_ip" ]; then
          echo "Could not determine LAN IP" >&2
          exit 1
        fi
        curl -fsS --max-time 15 --retry 3 --retry-delay 5 \
          "https://njal.la/update/?h=moon.internal.hosts.moreirafernandes.com&k=$DDNS_KEY_INTERNAL&a=$lan_ip&quiet"
      '';
    };

    systemd.timers.njalla-ddns = {
      description = "Periodic Njalla DDNS update for moon";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "5min";
        Unit = "njalla-ddns.service";
      };
    };

    networking.firewall.allowedTCPPorts = [
      80 # Caddy: HTTP (ACME challenge / redirect to HTTPS)
      443 # Caddy: HTTPS reverse proxy
      32400 # Plex Media Server (web/API)
      6667 # soju IRC bouncer
    ];
    networking.firewall.allowedUDPPorts = [
      32410 # Plex: network discovery (GDM)
      32412 # Plex: network discovery (GDM)
      32413 # Plex: network discovery (GDM)
      32414 # Plex: network discovery (GDM)
    ];

    # soju IRC bouncer. Plaintext listener on 6667, opened on the firewall so
    # it's reachable from the LAN and the tailnet. moon has no public inbound,
    # so this isn't internet-exposed. Create users at runtime:
    # `sojuctl create-user <nick> -admin`.
    services.soju = {
      enable = true;
      listen = ["irc+insecure://:6667"];
    };

    systemd.tmpfiles.rules =
      [
        "d /data        0755 root   root   - -"
        "d /data/photos 0700 immich immich - -"
        "d /state/holyarrs 0750 holyarrs media - -"
      ]
      # Replicate the media-library skeleton onto every mergerfs branch so the
      # create policy always finds the parent dir, regardless of which branch it
      # picks. setgid (2775) so uploads inherit the "media" group.
      ++ lib.concatMap
      (disk:
        map (type: "d ${disk}/media/library/${type} 2775 root media - -")
        ["audiobooks" "books" "music" "podcasts" "movies" "shows"])
      ["/mnt/disk1" "/mnt/disk2" "/mnt/disk3"];

    system.stateVersion = config.system.nixos.release;
  };
}
