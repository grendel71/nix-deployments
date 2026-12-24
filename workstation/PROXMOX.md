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