{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.karmaHardware = {
    config,
    lib,
    pkgs,
    modulesPath,
    ...
  }: {
    imports = [
      (modulesPath + "/installer/scan/not-detected.nix")
    ];

    boot.initrd.availableKernelModules = ["nvme" "ahci" "xhci_pci_prom21" "xhci_pci" "thunderbolt" "usbhid"];
    boot.initrd.kernelModules = ["dm-snapshot"];
    boot.kernelModules = ["kvm-amd"];
    boot.extraModulePackages = [];

    # The ASM4242 USB4 controller sometimes fails to wake from runtime
    # suspend ("not ready 65535ms after resume; giving up"), and the
    # machine hangs minutes later. Keep it and its functions awake.
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x1b21", ATTR{device}=="0x2421|0x2423|0x2425|0x2426", ATTR{power/control}="on"
    '';

    networking.useDHCP = lib.mkDefault true;

    hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  };
}
