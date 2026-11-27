# Vagrantfile Walkthrough — CKA Lab (Hyper-V)

This document explains, in execution order, what [Vagrantfile](Vagrantfile) does. It builds a 3-node Kubernetes lab (`control1`, `worker1`, `worker2`) on Hyper-V. Provisioning stops **before** `kubeadm init`, so you can snapshot a clean state.

## 1. Overview

| Item | Value |
|---|---|
| Provider | Hyper-V |
| Base box | `generic/ubuntu2204` (Ubuntu 22.04) |
| Nodes | `control1` 192.168.50.10, `worker1` 192.168.50.11, `worker2` 192.168.50.12 |
| Per-VM resources | 2 GB RAM, 2 vCPUs |
| Network | Hyper-V switch `CKA-NAT`, subnet 192.168.50.0/24, gateway 192.168.50.1 |
| DNS | 1.1.1.1 (plus 4.2.2.1, 8.8.4.4 as fallbacks) |
| Kubernetes | v1.35 by default (`1.35.0-1.1`), overridable by env vars |

## 2. Execution flow

```mermaid
flowchart TD
    A["vagrant up"] --> B["before:up trigger: create-nat-switch.ps1"]
    B --> C["For each node: create Hyper-V VM"]
    C --> D["Provisioner 1: static-ip"]
    D --> E["Provisioner 2: hosts-file"]
    E --> F["Provisioner 3: cka-prereqs"]
    F --> G["after:up trigger: print connection guide"]
```

## 3. Global settings (lines 1–13)

| Lines | What it does |
|---|---|
| 1 | Opens the Vagrant config block (API version `"2"`). |
| 2 | Uses the `generic/ubuntu2204` box for every VM. |
| 3 | `box_check_update = false`: skips checking for newer box versions on each `up`. |
| 12–13 | Reads `CKA_K8S_MINOR` (default `1.35`) and `CKA_K8S_PKG_VERSION` (default `1.35.0-1.1`) from the host environment. For the Module 2 upgrade lab, set them to start one minor version behind, for example `1.34` and `1.34.6-1.1`. Find the exact patch with `apt-cache madison kubeadm`. Reset afterwards with `.\cka-restore.ps1`. |

## 4. Pre-up trigger: create the NAT switch (lines 15–23)

- `config.trigger.before :up` runs on the host before any VM boots.
- It runs `./create-nat-switch.ps1` in an elevated PowerShell (`privileged` and `powershell_elevated_interactive`). Creating a Hyper-V switch needs admin rights.
- It makes sure the `CKA-NAT` switch exists. The script itself isn't in the Vagrantfile.

## 5. Node definitions (lines 25–33)

- `NODES` is a hash of hostname to static IP. It drives the loop that defines the VMs.
- `GATEWAY = 192.168.50.1` is the host-side NAT gateway.
- `DNS = 1.1.1.1`. The comment notes that 8.8.8.8 UDP/53 was unreachable on the host network.

## 6. Per-node loop (lines 35–355)

`NODES.each` defines one VM per entry. Everything below runs for each node.

### 6.1 Identity and Hyper-V provider (lines 36–46)

| Setting | Effect |
|---|---|
| `node.vm.hostname = name` | Sets the guest hostname. |
| `h.memory = 2048` | 2 GB RAM. |
| `h.cpus = 2` | 2 vCPUs. |
| `h.vmname = name` | The VM shows in Hyper-V Manager as `control1`, `worker1` or `worker2`. |
| `h.enable_checkpoints = true` | Allows Hyper-V checkpoints (snapshots). |
| `h.enable_automatic_checkpoints = false` | Stops Hyper-V from creating automatic checkpoints. |

### 6.2 Networking (line 52)

`node.vm.network "public_network", bridge: "CKA-NAT", auto_config: false` attaches the VM to the `CKA-NAT` switch instead of Default Switch. `auto_config: false` stops Vagrant writing its own network config. Netplan (next step) is then the only thing configuring the interface, which avoids a race between Vagrant's DHCP and the static IP.

### 6.3 Provisioner 1: `static-ip` (lines 55–127)

Runs as a shell script with `set -euo pipefail`. The node IP is interpolated from Ruby (`#{ip}`).

1. **Detect the interface.** Uses `eth0` if it exists and is UP. Otherwise it picks the first UP interface that isn't `lo`, `docker`, `cni`, `veth`, `virbr`, `br-`, `flannel` or `cali`. It exits with an error if none is found.
2. **Write `/etc/netplan/01-cka-static.yaml`.** The file sets:
   - DHCP off
   - address `<ip>/24`
   - default route via 192.168.50.1
   - nameservers 1.1.1.1, 4.2.2.1, 8.8.4.4
3. **Remove conflicting netplan files:** `00-installer-config.yaml`, `50-cloud-init.yaml`, `50-vagrant.yaml` and `01-netcfg.yaml`. The last one ships in the box with `dhcp4: true`. It sorts after `01-cka-static.yaml`, so it would merge on top and override the static config.
4. **Apply the config.**
   - `netplan generate` builds the backend config.
   - `netplan try --timeout 30` is fed a newline to auto-accept. It reverts by itself if connectivity breaks.
   - If `try` fails or isn't available, it falls back to `netplan apply`.
5. **Disable DNSSEC.** Writes `/etc/systemd/resolved.conf.d/cka-lab.conf` with `DNSSEC=no` and restarts `systemd-resolved`. This avoids `DNSSEC validation failed: missing-key` errors on networks that drop UDP/53 to some resolvers.
6. **Verify DNS.** Tries `getent hosts pkgs.k8s.io` up to 6 times, 5 seconds apart. It fails fast with a clear message if the name never resolves, rather than failing later during apt.

### 6.4 Provisioner 2: `hosts-file` (lines 130–141)

- Removes any existing lines containing `# CKA-LAB` from `/etc/hosts`, which keeps the step idempotent.
- Appends `control1`, `worker1` and `worker2` with their IPs so nodes can resolve each other by name.

### 6.5 Provisioner 3: `cka-prereqs` (lines 144–352)

This is the main provisioner. It receives `K8S_MINOR` and `K8S_PKG_VERSION` as environment variables. The heredoc is quoted (`<<-'SHELL'`), so Ruby does not interpolate it and the shell expands the variables.

**Helper setup (lines 154–199)**

| Helper | Purpose |
|---|---|
| `set -euo pipefail` | Stop on the first error, unset variable or pipe failure. |
| `DEBIAN_FRONTEND=noninteractive` | apt never blocks on a prompt. |
| `log` | Prints a timestamped message and appends it to `/var/log/cka-provision.log`. |
| `fail` + `trap ... ERR` | On any error, logs which step failed and exits 1. |
| `run_step` | Records the current step name and logs a `>>>` banner. |
| `retry` | Re-runs a command up to 6 times with exponential backoff (5s, 10s, 20s...). It handles transient network errors and dpkg locks held by unattended-upgrades, and still fails loudly after the last attempt. |
| `apt_update` / `apt_install` | apt wrappers with `DPkg::Lock::Timeout=120`. Output goes to the log file. |

**Steps**

| # | Step | What it does |
|---|---|---|
| 1 | Disable swap | Runs `swapoff -a`. Comments out the swap line in `/etc/fstab` (backup at `fstab.bak`). The regex matches tabs or spaces, because Ubuntu 22.04 uses tabs. Without that, swap came back on reboot and kubelet crash-looped. The `[^#]` guard makes it idempotent. |
| 2 | Load kernel modules | Writes `overlay` and `br_netfilter` to `/etc/modules-load.d/k8s.conf` so they load at boot. Runs `modprobe` on both now. |
| 3 | Sysctl for bridged traffic | Writes `/etc/sysctl.d/k8s.conf`: `bridge-nf-call-iptables=1`, `bridge-nf-call-ip6tables=1`, `ip_forward=1`. Applies it with `sysctl --system`. |
| 4 | Install containerd | Runs `apt update`. Installs `containerd`, `apt-transport-https`, `ca-certificates`, `curl` and `gnupg`. Generates the default `/etc/containerd/config.toml` and sets `SystemdCgroup = true`, which matches kubelet's systemd cgroup driver. Exits if the setting isn't confirmed. Restarts and enables containerd. |
| 5 | Configure crictl | Writes `/etc/crictl.yaml` pointing both runtime and image endpoints at `unix:///run/containerd/containerd.sock`, with a 10s timeout. |
| 6 | Kubernetes apt repo | Downloads the GPG key from `pkgs.k8s.io/core:/stable:/v${K8S_MINOR}/deb/Release.key` with retries. De-armors it to `/etc/apt/keyrings/kubernetes-apt-keyring.gpg` and checks it's non-empty. Adds the signed apt source `/etc/apt/sources.list.d/kubernetes.list`. |
| 7 | Install Kubernetes components | Runs `apt update`. Installs `kubelet`, `kubeadm` and `kubectl` pinned to `K8S_PKG_VERSION`. Installs `cri-tools` (crictl) explicitly and unpinned, because the k8s repo doesn't reliably pull it in. Runs `apt-mark hold` on `kubelet`, `kubeadm` and `kubectl` only. `cri-tools` is deliberately not held, so `apt-mark showhold` shows exactly three packages. Enables the `kubelet` service. |
| 8 | Shell quality of life | Appends to `/home/vagrant/.bashrc`: `alias k=kubectl`, kubectl bash completion, and completion bound to the `k` alias. It first checks for the alias, so re-running `vagrant provision` doesn't duplicate lines. |
| 9 | Verification gate | Checks that `kubeadm`, `kubelet`, `kubectl`, `containerd` and `crictl` are on the `PATH`. Exits 1 if any is missing. |
| 10 | Connection summary | Logs a banner with node name, IP, SSH command, `vagrant ssh` command and log path. |

> [!NOTE]
> The script does **not** run `kubeadm init` or `join`. The cluster is bootstrapped separately, for example with `join_worker.sh`.

## 7. Post-up trigger: connection guide (lines 357–380)

`config.trigger.after :up` runs a Ruby block on the host after `vagrant up`. It prints a table of node names, IPs and SSH commands (`ssh vagrant@<ip>`). It also prints hints: `vagrant ssh <node>`, `.\cka-validate.ps1` and `.\cka-snapshot.ps1`, and a pointer to README.md for credentials.

> [!NOTE]
> Because the trigger isn't scoped to one machine, the block can run once per machine.

## 8. Idempotency and reliability

- `/etc/hosts` entries are removed and re-added.
- The swap fstab edit and the `.bashrc` edit are both guarded.
- Network and apt operations use retries and timeouts.
- `netplan try` auto-reverts on a bad config.
- Errors are logged to `/var/log/cka-provision.log`.

## 9. Typical usage

```powershell
# Admin PowerShell, default v1.35 lab
vagrant up --provider hyperv

# M02 upgrade lab: start one minor behind
$env:CKA_K8S_MINOR       = "1.34"
$env:CKA_K8S_PKG_VERSION = "1.34.6-1.1"
vagrant up --provider hyperv

# Re-run provisioning only
vagrant provision

# Re-run a single provisioner
vagrant provision --provision-with cka-prereqs
```
