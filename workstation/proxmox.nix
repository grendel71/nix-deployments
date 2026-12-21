# Proxmox VE on NixOS (github:SaumonNet/proxmox-nixos).
# The host keeps 192.168.1.156, now on bridge vmbr0 so guests share the LAN.
# Runbook: workstation/PROXMOX.md.
{ lib, ... }:
let
  lanIf = "enp34s0";
  hostIp = "192.168.1.156";
in
{
  services.proxmox-ve = {
    enable = true;
    ipAddress = hostIp;
    # Bridges listed in the Proxmox web UI. The OS bridge is set up below.
    bridges = [ "vmbr0" ];
  };

  # Proxmox needs a Linux bridge. NetworkManager (common/generic.nix) is off
  # here; scripted networking runs the bridge with a static address.
  networking.networkmanager.enable = lib.mkForce false;
  networking.useDHCP = false;
  networking.bridges.vmbr0.interfaces = [ lanIf ];
  networking.interfaces.vmbr0.ipv4.addresses = [
    {
      address = hostIp;
      prefixLength = 24;
    }
  ];
  networking.defaultGateway = {
    address = "192.168.1.1";
    interface = "vmbr0";
  };
}
