# Raspberry Pi 4 (4 GB), booted from the NixOS aarch64 SD image: the firmware
# partition chainloads U-Boot, which reads /boot/extlinux/extlinux.conf on root.
{ lib, pkgs, ... }:
{
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
    options = [ "noatime" ];
  };

  # Mainline kernel instead of nixos-hardware's linux_rpi4, which is not in the
  # binary cache. Its vc4/v3d drivers provide GPU acceleration without FKMS.
  boot.kernelPackages = pkgs.linuxPackages;

  nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
}
