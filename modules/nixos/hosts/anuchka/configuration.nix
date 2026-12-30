{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.anuchkaConfiguration = {
    config,
    pkgs,
    ...
  }: {
    imports = [
      self.nixosModules.anuchkaHardware

      self.nixosModules.base
      self.nixosModules.nix
      self.nixosModules.persistenceDefaults
      self.nixosModules.desktop
      self.nixosModules.secureboot
      self.nixosModules.laptop
      self.nixosModules.yubikey
      self.nixosModules.mise
      self.nixosModules.jcmfernandes
      self.nixosModules.jcmfernandesDesktop

      # disko
      inputs.disko.nixosModules.disko
      self.diskoConfigurations.anuchka

      inputs.sops-nix.nixosModules.sops
      inputs.home-manager.nixosModules.home-manager
    ];

    # Swap Caps Lock and Left Ctrl on the builtin keyboard: Ctrl sits under
    # the little finger, Caps Lock moves out of the way. karma keeps the
    # default (Caps Lock as an extra Esc).
    preferences.xkbOptions = "ctrl:swapcaps";

    sops = {
      defaultSopsFile = "${self}/secrets/anuchka.yaml";
      age.sshKeyPaths = ["/etc/ssh/ssh_host_ed25519_key"];
      secrets = {
        tailscale_authkey = {};
        njalla_ddns_env = {restartUnits = ["njalla-ddns.service"];};
      };
    };

    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
    };

    nix.settings.experimental-features = ["nix-command" "flakes"];

    boot = {
      kernelPackages = pkgs.linuxPackages_latest;

      # Let unprivileged users bind from port 80 up (kernel default is 1024).
      # The work dev stack's front proxy binds 127.0.0.1:80/443 under rootless
      # podman; without this it crash-loops on "bind: permission denied". Ports
      # 1-79 stay privileged, and nothing here is LAN-reachable anyway: the
      # firewall trusts tailscale0 only.
      kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = 80;

      loader = {
        # UEFI-only: systemd-boot installs the removable ESP fallback
        # (EFI/BOOT/BOOTX64.EFI), so the disk boots without a machine-local
        # NVRAM entry.
        systemd-boot.enable = true;
        systemd-boot.configurationLimit = 10;
        efi.canTouchEfiVariables = false;
      };
    };

    # 32 GiB swapfile. NixOS creates it with `btrfs filesystem mkswapfile`
    # (NOCOW, uncompressed) so swapon works on the btrfs root. Not sized for
    # hibernate.
    swapDevices = [
      {
        device = "/swapfile";
        size = 32 * 1024; # MiB
      }
    ];

    networking = {
      hostName = "anuchka";
      networkmanager.enable = true;

      # 4G dongle as backup uplink. Wi-Fi's metric is 600; NetworkManager adds
      # 20000 to links that fail the connectivity check.
      networkmanager.settings = {
        # Pinned in /etc/hosts below, as DNS follows the default route: a lookup
        # would fail on both links when Wi-Fi's uplink dies. HTTPS, so portals
        # can't spoof it.
        connectivity = {
          uri = "https://one.one.one.one/cdn-cgi/trace";
          response = "fl=";
          interval = 60;
        };
        # As ethernet, the dongle would default to 100 and beat Wi-Fi.
        connection-4g = {
          match-device = "driver:rndis_host,driver:cdc_ether";
          "ipv4.route-metric" = 700;
          "ipv6.route-metric" = 700;
        };
      };
      # Fixed IP, as the dongle's DMZ targets an address and its MAC (hence DHCP
      # lease) changes on every plug. Also matches USB-tethered phones.
      networkmanager.ensureProfiles.profiles."4g" = {
        connection = {
          id = "4g";
          type = "ethernet";
          autoconnect-priority = 10;
        };
        match.driver = "rndis_host;cdc_ether;";
        ipv4 = {
          method = "manual";
          address1 = "192.168.8.100/24,192.168.8.1";
          dns = "192.168.8.1;";
        };
        ipv6.method = "auto";
      };
      # Both families: each is checked separately.
      hosts = {
        "1.1.1.1" = ["one.one.one.one"];
        "2606:4700:4700::1111" = ["one.one.one.one"];
      };

      # Tailnet-only access, like karma. A roaming laptop lives on hostile
      # LANs, so nothing must be reachable from them: tailscale0 is the only
      # trusted interface, so SSH/etc. are reachable over the tailnet while
      # the LAN NIC stays fully closed. SSH's own firewall hole is disabled
      # below (services.openssh.openFirewall = false) so port 22 isn't opened
      # on the LAN. The NixOS firewall is the only network layer (disk is
      # LUKS-encrypted; Secure Boot is staged via the secureboot module --
      # see this host's README to arm it).
      firewall.trustedInterfaces = ["tailscale0"];
    };

    # Ship /etc/hosts as a mutable copy instead of the default symlink into the
    # store: a work project's local dev stack uses `sudo hostctl add domains
    # ...` to point its service names at 127.0.0.1, and hostctl edits
    # /etc/hosts in place. NixOS's etc module only symlinks entries whose mode
    # is "symlink" (the default); any other mode makes it a root-owned copy
    # under /etc that root can write. Upstream's networking module sets only
    # `hosts.source`, so this needs no mkForce.
    #
    # Caveat: setup-etc.pl re-copies every non-symlink entry unconditionally on
    # each activation, so `nixos-rebuild switch` and every boot wipe whatever
    # hostctl wrote. Re-add the domains after a rebuild.
    environment.etc.hosts.mode = "0644";

    # Flip the 4G dongle (Huawei E3372-325) from storage to network mode.
    hardware.usb-modeswitch.enable = true;

    virtualisation.libvirtd.enable = true;
    programs.virt-manager.enable = true;
    virtualisation.podman = {
      enable = true;
      dockerCompat = true;
      defaultNetwork.settings = {
        dns_enabled = true;
      };
    };

    # Silence the "Executing external compose provider ..." banner podman
    # prints on every `podman compose` / `docker compose` invocation. Handing
    # off to podman-compose is the intended setup here, so the notice is pure
    # noise on top of each command's output.
    virtualisation.containers.containersConf.settings.engine.compose_warning_logs = false;

    # Don't journal every health_status event. The dev stack's containers
    # health-check every ~2s, ~400 MiB/day, filling journald's shared cap
    # and vacuuming system logs (kernel, Wi-Fi) within a day.
    virtualisation.containers.containersConf.settings.engine.healthcheck_events = false;

    # Resolve unqualified image names against docker.io only. The NixOS default
    # is ["docker.io" "quay.io"], and with more than one candidate podman's
    # enforcing short-name mode stops to ask which registry to pull from --
    # once per image, so a compose file full of short names (redis:..,
    # postgres:.., neo4j:..) turns every cold start into a quiz. Images that
    # really do live elsewhere should carry their registry in the reference.
    virtualisation.containers.registries.settings.unqualified-search-registries = ["docker.io"];

    # Trust the local mkcert development CA, so that the dev stacks' local
    # https endpoints verify. `mkcert -install` normally appends the CA to the
    # system trust store, but on NixOS /etc/ssl is generated from the store
    # and the install is silently lost, leaving curl/OpenSSL to reject every
    # request with "unable to get local issuer certificate". Adding it here
    # puts it in the generated /etc/ssl/certs/ca-certificates.crt instead.
    #
    # Only the public certificate lives in this repo; the CA key stays in
    # ~/.local/share/mkcert/rootCA-key.pem. That key can mint a certificate for
    # *any* host this machine then trusts, so it must not leak -- an acceptable
    # trade on a single-user desktop, not on a shared box. Regenerating the CA
    # (`mkcert -uninstall`, or wiping that directory) invalidates the copy here:
    # re-copy rootCA.pem and rebuild.
    security.pki.certificateFiles = [./mkcert-rootCA.pem];

    services = {
      openssh.enable = true;
      # Don't punch port 22 in the LAN-facing firewall; SSH is reachable only
      # over the trusted tailscale0 interface (see networking.firewall above).
      openssh.openFirewall = false;
      flatpak.enable = true;
      udisks2.enable = true;
      printing.enable = true;
      tailscale = {
        enable = true;
        authKeyFile = config.sops.secrets.tailscale_authkey.path;
      };
    };

    # Publishes anuchka's tailscale IPv4 to njal.la as
    # anuchka.hosts.moreirafernandes.com. Mirrors karma's pattern: we don't
    # want the LAN/public IP in DNS, just the tailnet address.
    systemd.services.njalla-ddns = {
      description = "Update Njalla DDNS record for anuchka";
      after = ["network-online.target" "tailscaled-autoconnect.service"];
      wants = ["network-online.target" "tailscaled-autoconnect.service"];
      # Retry a few times, then give up until the next timer tick.
      startLimitBurst = 4;
      startLimitIntervalSec = 120;
      path = [config.services.tailscale.package pkgs.curl];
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
          "https://njal.la/update/?h=anuchka.hosts.moreirafernandes.com&k=$DDNS_KEY&a=$ts_ip&quiet"
      '';
    };

    systemd.timers.njalla-ddns = {
      description = "Periodic Njalla DDNS update for anuchka";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "5min";
        Unit = "njalla-ddns.service";
      };
    };

    programs = {
      appimage.enable = true;
      zsh.enable = true;
    };

    environment.systemPackages = with pkgs; [
      usbutils
    ];

    xdg.portal.extraPortals = [pkgs.xdg-desktop-portal-gtk];
    xdg.portal.enable = true;

    users.users.root.hashedPassword = "!";

    # Like karma, sudo requires a password here (the default). anuchka is a
    # GUI laptop that roams hostile LANs, so an unlocked session left
    # unattended must not grant instant root -- the password keeps a session
    # compromise from immediately escalating.

    system.stateVersion = "26.05";
  };
}
