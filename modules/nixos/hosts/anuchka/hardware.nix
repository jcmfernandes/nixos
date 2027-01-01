{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.anuchkaHardware = {
    config,
    lib,
    pkgs,
    modulesPath,
    ...
  }: {
    # Real hardware (AMD laptop), not a qemu guest. The boot modules below
    # match `nixos-generate-config --show-hardware-config` run on the machine
    # itself: one NVMe disk, no SATA controller, so none of the ahci/SCSI/
    # usb-storage baseline is reachable at initrd time.
    imports = [
      (modulesPath + "/installer/scan/not-detected.nix")
    ];

    boot.initrd.availableKernelModules = ["nvme" "xhci_pci" "usbhid"];
    # LVM, as karma.
    boot.initrd.kernelModules = ["dm-snapshot"];
    boot.kernelModules = ["kvm-amd"];
    boot.extraModulePackages = [];

    hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

    # linux-firmware 20261224 breaks this Wi-Fi card (WCN6855 hw2.1). Drop once
    # fixed: https://github.com/NixOS/nixpkgs/issues/608412
    nixpkgs.overlays = [
      (_final: prev: {
        linux-firmware = prev.linux-firmware.overrideAttrs (_old: {
          version = "20261124";
          src = prev.fetchFromGitLab {
            owner = "kernel-firmware";
            repo = "linux-firmware";
            tag = "20261124";
            hash = "sha256-7iWet8RejUgm9L2oiZkUiWoW7NvtKZ+fBaVDFgGLcnM=";
          };
        });
      })
    ];

    networking.useDHCP = lib.mkDefault true;

    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  };
}
