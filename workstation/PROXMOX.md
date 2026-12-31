# Workstation Proxmox VE runbook

The workstation (192.168.1.156) runs Proxmox VE through
[proxmox-nixos](https://github.com/SaumonNet/proxmox-nixos), on bridge `vmbr0`
(port `enp34s0`). proxmox-nixos is experimental.

## 1. Deploy the binary cache first

Merge the `workstation: add proxmox-nixos binary cache` commit to `main` on its
own. comin switches the workstation to it. Check:

    ssh root@192.168.1.156 'nix config show | grep saumon'

## 2. Before you switch

- Router: reserve 192.168.1.156 outside the DHCP pool (the host is now static).
- Have console access (keyboard/monitor). The network moves from
  NetworkManager to a static bridge.

## 3. Try it with comin's testing branch

comin deploys `testing-workstation` with `switch-to-configuration test`, which
adds no boot entry; a reboot falls back to the last `main` generation. The
testing branch must sit on top of `origin/main`. Rebase it first. If the branch
also carries undeployed commits (such as `saguaro-eval`), they deploy too.

    git rebase origin/main workstation-proxmox-ve
    git push origin workstation-proxmox-ve:testing-workstation

Check:

    ssh root@192.168.1.156 'ip -br a show vmbr0; systemctl is-active pveproxy pvedaemon pve-cluster'
    curl -sk https://192.168.1.156:8006/ | head -c 200
    curl -s http://192.168.1.156:8080/v1/models   # strata still answers

If SSH is lost, reboot from the console. The previous generation comes back.

Set a root password for the web UI (root@pam):

    ssh root@192.168.1.156 passwd

## 4. Backups

Backups go to the existing NFS endpoint (192.168.1.231), the same one
pve (192.168.1.171) uses. Add it in the web UI (Datacenter > Storage > Add >
NFS) or with:

    ssh root@192.168.1.156 'pvesm add nfs nas-backup --server 192.168.1.231 \
      --export /mnt/grendel/subvol-400-disk-0 --path /mnt/pve/nas-backup \
      --content backup --content-dirs backup=proxmox-backups-156 \
      --options vers=4.1 --prune-backups keep-last=3'

### Restoring Talos VMs from `pve` (192.168.1.171)

`nas-pve` (`192.168.1.231:/mnt/tren/pve`) is added on the workstation as runtime
state (not in Nix):

    pvesm add nfs nas-pve --server 192.168.1.231 --export /mnt/tren/pve \
      --path /mnt/pve/nas-pve --content backup,images --options vers=4.1

Restore to `local` (directory storage; there is no LVM-thin here):

    qmrestore /mnt/pve/nas-pve/pve/<archive>.vma.zst <id> --storage local

Keep the TPM disk (`tpmstate0`): Talos may bind disk encryption to it. VMs with a
TPM need `swtpm` on PATH, which `proxmox.nix` provides. Keep the original VM off
while the copy runs (same MAC and IP).

## 5. Make it permanent

Rebase `workstation-proxmox-ve` onto `main`, merge, and push `main`. Delete
`testing-workstation` from origin.

## Rollback

Revert the proxmox commits on `main`. comin switches back to NetworkManager
DHCP. `/var/lib/vz` and `/var/lib/pve-cluster` stay on disk.
## 6. GPU passthrough (both GTX 1070s)

`workstation/vfio.nix` (`workstation.gpu.mode = "vfio"`) binds both cards to
vfio-pci at boot. The zen kernel's `pcie_acs_override=downstream,multifunction`
moves GPU A (25:00.x) out of the chipset IOMMU group it shares with the NIC and
SATA. The split is not enforced by the hardware. Strata and llama.cpp are off
(`workstation.llama.engine = "none"`). Check: `workstation/tests/vfio-eval.sh`.

The host has no display after systemd-boot. Use SSH, or PiKVM for the boot
menu. A kernel or kernel-parameter change needs a reboot: comin's `switch` and
the `testing-workstation` branch do not change the running kernel. Install it
as the boot default first (`nixos-rebuild boot --target-host root@192.168.1.156`,
or on the host: `nix-env -p /nix/var/nix/profiles/system --set <toplevel>` then
`<toplevel>/bin/switch-to-configuration boot`), then reboot. Rollback: pick the
previous generation in the systemd-boot menu.

Passing the cards to a VM (VM settings belong to the Talos repo):

    hostpci0: 0000:25:00,pcie=1
    hostpci1: 0000:26:00,pcie=1,romfile=../../../../../var/lib/vz/rom/gp104-1458-3772.rom

`romfile` is resolved inside the read-only pve-qemu store path, hence the
`../` path. Check it with `qm showcmd <vmid> | tr ',' '\n' | grep romfile` and
`ls` the printed path. The dump comes from GPU A (not the boot GPU, so
unshadowed) and fits both cards (same VBIOS 86.04.50.40.4A). To redump it:

    d=/sys/bus/pci/devices/0000:25:00.0
    echo on > $d/power/control
    nix-shell -p pciutils --run 'setpci -s 25:00.0 COMMAND=0x02'
    echo 1 > $d/rom; cat $d/rom > /var/lib/vz/rom/gp104-1458-3772.rom; echo 0 > $d/rom
    nix-shell -p pciutils --run 'setpci -s 25:00.0 COMMAND=0x00'
    echo auto > $d/power/control

Neither card has FLR. After a VM stops, the cards get a bus reset. If a card
does not come back on the next VM start, reboot the host.

To give the GPUs back to the host: `workstation.gpu.mode = "host"`,
`workstation.llama.engine = "strata"`, install as boot default and reboot.

`lvm-activate-pve.service` fails at every boot (old thin pool `pve` on `sdb`,
no thin target); this predates the passthrough change.
