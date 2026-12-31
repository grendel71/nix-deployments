#!/usr/bin/env bash
# Evaluates the workstation NixOS config and checks the GPU passthrough
# (vfio-pci + ACS override) settings. Evaluation only.
# Usage (from the repo root): workstation/tests/vfio-eval.sh
set -euo pipefail
# shellcheck source=workstation/tests/lib.sh
source "$(dirname "$0")/lib.sh"

check "gpu mode is vfio" workstation.gpu.mode '. == "vfio"'
check "inference engine off" workstation.llama.engine '. == "none"'
check "zen kernel (ACS override patch)" boot.kernelPackages.kernel.modDirVersion 'test("-zen")'
check "kernel params" boot.kernelParams '
  index("iommu=pt") != null
  and index("pcie_acs_override=downstream,multifunction") != null
  and index("vfio-pci.ids=10de:1b81,10de:10f0") != null
  and index("initcall_blacklist=sysfb_init") != null'
check "vfio in initrd" boot.initrd.kernelModules \
  'index("vfio_pci") != null and index("vfio") != null and index("vfio_iommu_type1") != null'
check "host nvidia driver blacklisted" boot.blacklistedKernelModules \
  'index("nvidia") != null and index("nvidia_drm") != null and index("nvidia_modeset") != null and index("nvidia_uvm") != null'
check "nouveau and nvidiafb blacklisted" boot.blacklistedKernelModules \
  'index("nouveau") != null and index("nvidiafb") != null'
check "nvidia driver off" hardware.nvidia.enabled '. == false'
check "nvidia not a video driver" services.xserver.videoDrivers 'index("nvidia") == null'
check "vfio-pci before snd_hda_intel" boot.extraModprobeConfig \
  'contains("softdep snd_hda_intel pre: vfio-pci")'
check "rom dir" systemd.tmpfiles.rules 'index("d /var/lib/vz/rom 0755 root root -") != null'
check "proxmox still on" services.proxmox-ve.enable '. == true'

exit "$fail"
