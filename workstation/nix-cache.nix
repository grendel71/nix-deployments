# Binary cache for github:SaumonNet/proxmox-nixos. Without it the host
# compiles about 870 Proxmox derivations. Deploy this before proxmox.nix.
{
  nix.settings = {
    substituters = [ "https://cache.saumon.network/proxmox-nixos" ];
    trusted-public-keys = [ "proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM=" ];
  };
}