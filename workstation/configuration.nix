{
  modulesPath,
  lib,
  pkgs,
  config,
  ...
}@args:
{
  imports = [
    ./base.nix
    ./nvidia.nix
    ./vfio.nix
    ./llama.nix
    ./nix-cache.nix
    ./proxmox.nix
  ];

  # Matches the installed node (UEFI, systemd-boot on its existing ESP).
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  system.stateVersion = "26.05";

  # Strata and llama.cpp stay configured but off: the GPUs are being freed for
  # passthrough to a Talos worker VM. Set back to "strata" to serve again.
  workstation.llama.engine = "none";

  # Both GTX 1070s are bound to vfio-pci for a Talos worker VM (vfio.nix).
  # To give them back to the host: "host" here and an engine above.
  workstation.gpu.mode = "vfio";

  networking.hostName = "workstation";

  # The node is 192.168.1.156, static on bridge vmbr0 (enp34s0), set up in
  # proxmox.nix. NetworkManager from common/generic.nix is off on this host.

  sops.age.keyFile = "/etc/nixos/age.agekey";

  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
    };
  };

  security.sudo.wheelNeedsPassword = false;

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfsl37+JcWrenYNk12EMKzFWTqBQC9i2j6OlGF20W/5 blau@blau-pc"
  ];

  users.users.blau = {
    isNormalUser = true;
    home = "/home/blau";
    description = "blau";
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfsl37+JcWrenYNk12EMKzFWTqBQC9i2j6OlGF20W/5 blau@blau-pc"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFnx/ZGyG6ED/Pe1SUWEDeGhuAl5PV6thdet6Pu9p55z blau@blau-pc"
    ];
  };
}
