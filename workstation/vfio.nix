# GPU passthrough: both GTX 1070s go to a Talos worker VM through vfio-pci.
#
# GPU A (25:00.x) sits behind a B450 chipset port with no ACS, in one IOMMU
# group with the host's NIC (enp34s0/vmbr0), SATA (both SSDs) and USB. The zen
# kernel's pcie_acs_override splits that group. The split is not enforced by
# the hardware: the GPU could in principle reach those devices by DMA.
# GPU B (26:00.x) has its own group and is the boot VGA. With both cards on
# vfio-pci the host has no console after systemd-boot (the 2700X has no iGPU).
# Runbook: workstation/PROXMOX.md, "GPU passthrough".
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.workstation.gpu;
  # GP104 GPU and its HDMI audio function. Both cards share these IDs.
  ids = [
    "10de:1b81"
    "10de:10f0"
  ];
in
{
  options.workstation.gpu.mode = lib.mkOption {
    type = lib.types.enum [
      "host"
      "vfio"
    ];
    default = "host";
    description = ''
      host: the NVIDIA driver owns both GTX 1070s (Strata / llama.cpp).
      vfio: both cards are bound to vfio-pci for passthrough to a VM.
    '';
  };

  config = lib.mkIf (cfg.mode == "vfio") {
    assertions = [
      {
        assertion = config.workstation.llama.engine == "none";
        message = "workstation.gpu.mode = \"vfio\" leaves no GPU for the host: set workstation.llama.engine = \"none\".";
      }
    ];

    # nixpkgs' zen kernel carries the ACS override patch (cached on cache.nixos.org).
    boot.kernelPackages = pkgs.linuxPackages_zen;

    boot.kernelParams = [
      "iommu=pt"
      "pcie_acs_override=downstream,multifunction"
      "vfio-pci.ids=${lib.concatStringsSep "," ids}"
      # The firmware framebuffer sits on GPU B's BAR; without this the VM
      # fails with "vfio-pci ... BAR 1: can't reserve".
      "initcall_blacklist=sysfb_init"
    ];

    # Bind in the initrd, before any GPU or HDA driver can claim the cards.
    boot.initrd.kernelModules = [
      "vfio_pci"
      "vfio"
      "vfio_iommu_type1"
    ];
    # The nvidia module blacklisted nouveau/nvidiafb; with it off, list them here
    # too, or nouveau loads after boot (vfio-pci wins the cards, but it races).
    boot.blacklistedKernelModules = [
      "nouveau"
      "nvidiafb"
      "nvidia"
      "nvidia_drm"
      "nvidia_modeset"
      "nvidia_uvm"
    ];
    # The onboard AMD audio still uses snd_hda_intel; only the GPU audio
    # functions must go to vfio-pci first.
    boot.extraModprobeConfig = "softdep snd_hda_intel pre: vfio-pci";

    # VBIOS dumps for hostpciN romfile= (see PROXMOX.md).
    systemd.tmpfiles.rules = [ "d /var/lib/vz/rom 0755 root root -" ];
  };
}
