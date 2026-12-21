# Workstation → Proxmox VE on NixOS Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the `workstation` NixOS host (192.168.1.156) into a Proxmox VE hypervisor using `github:SaumonNet/proxmox-nixos`. No Proxmox Backup Server: backups use the existing NFS endpoint (192.168.1.231), added as storage in the runbook.

**Architecture:** The flake gets the `proxmox-nixos` input. The workstation host imports its `proxmox-ve` module and overlay. A new `workstation/proxmox.nix` turns on PVE and swaps NetworkManager DHCP for a static Linux bridge `vmbr0` on `enp34s0`, which PVE guests need. A short runbook covers the human steps (cache-first deploy, comin testing branch, NFS backup storage, rollback). No VMs are declared.

**Tech Stack:** NixOS 26.05 flake, proxmox-nixos (PVE 9.2.10, binary cache `cache.saumon.network/proxmox-nixos`), comin (GitOps deploy from `origin/main`), bash, jq.

---

## Context the implementer needs

- Repo: `nix-deployments`. Hosts are `nixosConfigurations.{registry,proxy,workstation}` in `flake.nix`. The comin module on each host pulls `origin/main` and switches to it automatically. **Never push.** A push to `main` deploys to live machines.
- The workstation also hosts the LLM that runs this agent (Qwen on port 8080, `strata.service`). **Do not ssh to 192.168.1.156 or 192.168.1.171. Do not run `nixos-rebuild`. Do not reboot anything. Do not use sudo.** This plan only changes code and checks it by evaluation.
- `common/generic.nix` sets `networking.networkmanager.enable = true` for every host. The workstation overrides it with `lib.mkForce false`.
- The workstation config already sets `nix.settings.substituters` to include `https://cache.nixos-cuda.org` (in `workstation/llama.nix`). Our lists merge with it.
- On the dev laptop the user is not a trusted Nix user, so extra substituters get ignored, and a full local `nix build` of the toplevel would compile about 870 Proxmox derivations. **Do not build the toplevel.** Evaluate `drvPath` instead, and check the binary cache with `curl` (Task 6).
- `jq` and `nix` are available. For shellcheck, use `nix shell nixpkgs#shellcheck -c shellcheck <files>`.
- Do NOT set up Proxmox Backup Server or declare any VMs.

## File structure

| File | Status | Responsibility |
|---|---|---|
| `flake.nix` | modify | add `proxmox-nixos` input; add module + overlay to `nixosConfigurations.workstation` |
| `flake.lock` | modify | lock `proxmox-nixos` (via `nix flake lock`) |
| `workstation/nix-cache.nix` | create | proxmox-nixos binary cache (separately deployable first) |
| `workstation/proxmox.nix` | create | PVE enablement, vmbr0 bridge networking |
| `workstation/configuration.nix` | modify | import the two new modules; fix the stale DHCP comment |
| `workstation/tests/proxmox-eval.sh` | create | evaluation-only assertions on the workstation config |
| `workstation/PROXMOX.md` | create | runbook: deploy order, testing branch, NFS backup storage, rollback |
| `README.md` | modify | one-line pointer to the runbook |

---

### Task 0: Set up the branch

- [ ] **Step 1: Confirm you are in your isolated worktree with a clean tree**

Run: `git status --short && git rev-parse --abbrev-ref HEAD`
Expected: no file lines. Note the branch name.

- [ ] **Step 2: Create the work branch**

Run: `git switch -c workstation-proxmox`
Expected: `Switched to a new branch 'workstation-proxmox'`

- [ ] **Step 3: Copy this plan into the worktree and commit it**

```bash
mkdir -p docs/superpowers/plans
cp /home/blau/Projects/nix/deployments/docs/superpowers/plans/2026-12-20-workstation-proxmox-ve.md docs/superpowers/plans/
git add docs/superpowers/plans/2026-12-20-workstation-proxmox-ve.md
git commit -m "docs: plan for workstation proxmox ve"
```

---

### Task 1: Binary cache for proxmox-nixos (deployable on its own)

This lands first so that comin on the workstation downloads the Proxmox packages from the cache instead of compiling them.

**Files:**
- Create: `workstation/tests/proxmox-eval.sh`
- Create: `workstation/nix-cache.nix`
- Modify: `workstation/configuration.nix` (imports list)

- [ ] **Step 1: Write the failing test**

Create `workstation/tests/proxmox-eval.sh`:

```bash
#!/usr/bin/env bash
# Evaluates the workstation NixOS config and checks the Proxmox VE settings.
# Evaluation only: nothing is built or deployed.
# Usage (from the repo root): workstation/tests/proxmox-eval.sh
set -euo pipefail
cfg='.#nixosConfigurations.workstation.config'
fail=0

# check <description> <option path under config> <jq filter that must output true>
check() {
  local desc="$1" attr="$2" filter="$3" json
  if ! json=$(nix eval --accept-flake-config --json "$cfg.$attr" 2>/dev/null); then
    echo "FAIL $desc: $attr does not evaluate"
    fail=1
    return
  fi
  if [ "$(jq -c "$filter" <<<"$json")" = "true" ]; then
    echo "PASS $desc"
  else
    echo "FAIL $desc: $attr = $json"
    fail=1
  fi
}

check "proxmox cache substituter" nix.settings.substituters \
  'index("https://cache.saumon.network/proxmox-nixos") != null'
check "proxmox cache key" nix.settings.trusted-public-keys \
  'index("proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM=") != null'

exit "$fail"
```

Run: `chmod +x workstation/tests/proxmox-eval.sh && git add workstation/tests/proxmox-eval.sh`
(Flakes only see files that git tracks, so new files must be `git add`ed before you evaluate.)

- [ ] **Step 2: Run the test and confirm it fails**

Run: `workstation/tests/proxmox-eval.sh`
Expected: two `FAIL` lines, exit code 1.

- [ ] **Step 3: Minimal implementation**

Create `workstation/nix-cache.nix`:

```nix
# Binary cache for github:SaumonNet/proxmox-nixos. Without it the host
# compiles about 870 Proxmox derivations. Deploy this before proxmox.nix.
{
  nix.settings = {
    substituters = [ "https://cache.saumon.network/proxmox-nixos" ];
    trusted-public-keys = [ "proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM=" ];
  };
}
```

In `workstation/configuration.nix`, change the imports list to:

```nix
  imports = [
    ./base.nix
    ./nvidia.nix
    ./llama.nix
    ./nix-cache.nix
  ];
```

Run: `git add workstation/nix-cache.nix`

- [ ] **Step 4: Run the test and confirm it passes**

Run: `workstation/tests/proxmox-eval.sh`
Expected: `PASS proxmox cache substituter`, `PASS proxmox cache key`, exit code 0.

- [ ] **Step 5: Commit**

```bash
git add workstation/tests/proxmox-eval.sh workstation/nix-cache.nix workstation/configuration.nix
git commit -m "workstation: add proxmox-nixos binary cache"
```

---

### Task 2: proxmox-nixos input, PVE enablement, bridge networking

**Files:**
- Modify: `flake.nix`, `flake.lock`
- Create: `workstation/proxmox.nix`
- Modify: `workstation/configuration.nix`
- Modify: `workstation/tests/proxmox-eval.sh`

- [ ] **Step 1: Add the failing checks**

In `workstation/tests/proxmox-eval.sh`, insert these lines right before the final `exit "$fail"`:

```bash
check "proxmox ve enabled" services.proxmox-ve.enable '. == true'
check "proxmox ip" services.proxmox-ve.ipAddress '. == "192.168.1.156"'
check "vmbr0 visible in proxmox" services.proxmox-ve.bridges '. == ["vmbr0"]'
check "networkmanager off" networking.networkmanager.enable '. == false'
check "vmbr0 enslaves enp34s0" networking.bridges.vmbr0.interfaces '. == ["enp34s0"]'
check "vmbr0 static address" networking.interfaces.vmbr0.ipv4.addresses \
  '. == [{"address":"192.168.1.156","prefixLength":24}]'
check "default gateway" networking.defaultGateway.address '. == "192.168.1.1"'
check "strata still on 8080" networking.firewall.allowedTCPPorts 'index(8080) != null and index(8006) != null'
```

- [ ] **Step 2: Run the test and confirm the new checks fail**

Run: `workstation/tests/proxmox-eval.sh`
Expected: the two cache checks PASS. The new checks FAIL (`services.proxmox-ve.enable does not evaluate`, and so on). Exit code 1.

- [ ] **Step 3: Add the flake input and modules**

In `flake.nix`:

1. After the line `inputs.sops-nix.inputs.nixpkgs.follows = "nixpkgs";` add:
```nix
  # Proxmox VE on NixOS. Do NOT add `inputs.nixpkgs.follows`: upstream only
  # supports its own pinned nixpkgs-stable, and the binary cache matches it.
  inputs.proxmox-nixos.url = "github:SaumonNet/proxmox-nixos";
```
2. In the `outputs` argument set, add `proxmox-nixos,` after `sops-nix,`.
3. In `nixosConfigurations.workstation`'s `modules` list, right after `sops-nix.nixosModules.sops`, add:
```nix
          proxmox-nixos.nixosModules.proxmox-ve
          { nixpkgs.overlays = [ proxmox-nixos.overlays.x86_64-linux ]; }
```

Run: `nix flake lock`
Expected: `• Added input 'proxmox-nixos'` (plus its sub-inputs).

- [ ] **Step 4: Create `workstation/proxmox.nix`**

```nix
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
```

In `workstation/configuration.nix`:
- add `./proxmox.nix` to imports (after `./nix-cache.nix`).
- replace the comment
```nix
  # The node gets 192.168.1.156 via DHCP on enp34s0 (NetworkManager,
  # enabled in common/generic.nix); no static config so it stays reachable.
```
with
```nix
  # The node is 192.168.1.156, static on bridge vmbr0 (enp34s0), set up in
  # proxmox.nix. NetworkManager from common/generic.nix is off on this host.
```

Run: `git add workstation/proxmox.nix`

- [ ] **Step 5: Run the test and confirm it passes**

Run: `workstation/tests/proxmox-eval.sh`
Expected: 10 PASS lines, exit code 0.

- [ ] **Step 6: Confirm the whole system evaluates**

Run: `nix eval --raw --accept-flake-config .#nixosConfigurations.workstation.config.system.build.toplevel.drvPath`
Expected: a path like `/nix/store/...-nixos-system-workstation-26.05....drv` with no error.

- [ ] **Step 7: Commit**

```bash
git add flake.nix flake.lock workstation/proxmox.nix workstation/configuration.nix workstation/tests/proxmox-eval.sh
git commit -m "workstation: run proxmox ve (proxmox-nixos) on a vmbr0 bridge"
```

---

### Task 3: Runbook and README

**Files:**
- Create: `workstation/PROXMOX.md`
- Modify: `README.md`

- [ ] **Step 1: Write `workstation/PROXMOX.md`** with exactly this content:

````markdown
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

    git rebase origin/main workstation-proxmox
    git push origin workstation-proxmox:testing-workstation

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

## 5. Make it permanent

Rebase `workstation-proxmox` onto `main`, merge, and push `main`. Delete
`testing-workstation` from origin.

## Rollback

Revert the proxmox commits on `main`. comin switches back to NetworkManager
DHCP. `/var/lib/vz` and `/var/lib/pve-cluster` stay on disk.
````

- [ ] **Step 2: Add a pointer in the top-level `README.md`** by appending:

```markdown

Workstation runs Proxmox VE (proxmox-nixos); see [workstation/PROXMOX.md](workstation/PROXMOX.md).
```

- [ ] **Step 3: Commit**

```bash
git add workstation/PROXMOX.md README.md
git commit -m "docs: runbook for workstation proxmox ve"
```

---

### Task 4: Final verification (no deploy)

- [ ] **Step 1: All tests**

Run: `workstation/tests/proxmox-eval.sh`
Expected: 10 PASS lines, exit code 0.

- [ ] **Step 2: Toplevel and the other hosts still evaluate**

```bash
for h in workstation registry proxy; do
  nix eval --raw --accept-flake-config ".#nixosConfigurations.$h.config.system.build.toplevel.drvPath" && echo
done
```
Expected: three `.drv` paths, no errors.

- [ ] **Step 3: The Proxmox packages are in the binary cache**

```bash
for a in proxmox-ve pve-qemu pve-manager; do
  p=$(nix eval --raw --accept-flake-config ".#nixosConfigurations.workstation.pkgs.$a.outPath")
  h=$(basename "$p" | cut -d- -f1)
  echo "$a $(curl -s -o /dev/null -w '%{http_code}' "https://cache.saumon.network/proxmox-nixos/$h.narinfo")"
done
```
Expected: `200` for each. If one prints `404`, report it (comin would compile it on the host). Do not try to fix it by building.

- [ ] **Step 4: Shellcheck and a clean tree**

Run: `nix shell nixpkgs#shellcheck -c shellcheck workstation/tests/*.sh && git status --short && git log --oneline -8`
Expected: no shellcheck output, a clean tree, and the four commits from Tasks 0 to 3.

- [ ] **Step 5: Report back** with the branch name, worktree path, final commit SHA, the full test output, the three drvPaths and the cache results. **Do not push or deploy.**
````
