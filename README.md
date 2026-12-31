# Introduction
Nix Deployments

Deploy with `./bootstrap.sh`. Enter the node IP, `registry` as the config path, and `registry` as the configuration name.

Workstation runs Proxmox VE (proxmox-nixos); see [workstation/PROXMOX.md](workstation/PROXMOX.md).

The `pikvm` host serves the PiKVM console for the MT-VIKI switch at https://10.0.0.147 (rack Wi-Fi) and https://192.168.1.165 (Ethernet, DHCP address), with a self-signed certificate. Phones: open `/m/` on either address (source in `pikvm/touch`). Log in as `admin`; the password is in `secrets/pikvm.yaml`:
`sops -d --extract '["kvmd-admin-password"]' secrets/pikvm.yaml`. Test changes by pushing to `testing-pikvm` first.
