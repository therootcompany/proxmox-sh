---
name: proxmox-create-vm
description:
  Create LXC containers and KVM cloud-init VMs on Proxmox with proxmox-create.
  Use when provisioning new containers or VMs, choosing sizing, or understanding
  VMID/IP assignment.
---

## Creating an LXC Container

### Step 1: Read defaults from the active env

```sh
grep -E 'PROXMOX_TEMPLATE_DEFAULT|PROXMOX_TARGET_NODE|PROXMOX_ID_PREFIX' \
    ~/.config/proxmox-sh/current.env
```

### Step 2: Choose the OS template

```sh
sh ~/Agents/skills/proxmox/scripts/proxmox-sh-templates
```

Present the numbered list to the user. Guide the choice:

- **systemd required** (most services) => Ubuntu
- **OpenRC / minimal** (static sites, simple daemons) => Alpine
- Prefer: `custom` > `bnna` variant > `standard`
- The `default` tag marks the env's `PROXMOX_TEMPLATE_DEFAULT`

`--os` takes distro aliases (alpine, debian, ubuntu families) or a full
`[storage:]vztmpl/...` path for custom/variant templates. Run
`proxmox-create --help` for the current alias list.

### Step 3: Confirm before creating

NEVER: Run `proxmox-create` without first presenting the plan to the user (hostname, template, RAM/vCPU/storage, active profile) and receiving explicit confirmation.

### Step 4: Run the command

MUST: Always pass `--env <profile>` -- never rely on `current`.
Flags go before the hostname positional argument.

Create takes seconds (create task + TLS cert poll):

```sh
proxmox-create --env <profile> \
    --os <PROXMOX_TEMPLATE_DEFAULT> \
    --os-storage <gb> --extra-storage <gb> --ram <mb> --vcpus <n> <hostname> [key-source]
```

`--storage` is deprecated -- use `--os-storage` (rootfs, typically 2 or 8;
default 8) or `--extra-storage` (`/mnt/storage`).

For flags, aliases, and ranges see `proxmox-create --help`.
Override the env's default node with `--target-node <node>` on
multi-node clusters (e.g. prod).

The tool prints the resolved env, node, and prefix for confirmation, then
waits for the create task and polls for the TLS cert.

When creating more than one guest in a session, leave a few seconds between
`proxmox-create` calls: the id is locked by the create in flight before it shows up
in the API listing, so the next call can collide with it (HTTP 500, lock timeout).

On success it shows the assigned CTID, IP, and direct-IP domains:

```
CTID:    1104209
IP:      10.11.4.209/24
Direct:  tls-10-11-4-209.<DIRECT_IP_DOMAIN>
```

**Common errors:**

- **403 on pool** -- the env's `PROXMOX_RESOURCE_POOL` doesn't exist or isn't
  accessible. Run `proxmox-sh-resources` and pick from the listed pools.
- **500 on create** -- usually a storage or network config issue. Check that
  the VNET/bridge and storage pool exist on the target node.
- **"already exists"** -- the VMID is taken. `proxmox-create` auto-increments,
  so this is rare. If it happens, retry.

## KVM Cloud-Init VMs (--kvm)

For cloud-init KVM VMs (private network; public 443 proxied by the TLS router):

```sh
proxmox-create --env <profile> --kvm debian13 <hostname> [key-source]
proxmox-create --env <profile> --import 'sharedstor:import/<file>.qcow2' <hostname> [key-source]
proxmox-create --env <profile> --kvm alpine24 --ciuser app <hostname> [key-source]
```

`[key-source]` provides the instance's ssh authorized keys: an
authorized_keys file path, https URL, or raw key string. Agents should
ALWAYS pass it explicitly.

`--os`/`--ct`/`--template` (LXC) and `--kvm`/`--import` (KVM) are mutually
exclusive. For aliases and `--civendor`/`--ciuser` syntax see
`proxmox-create --help`.

- Default cloud-init user is `app` (PVE's own default, root, is unusable on
  Alpine — root refuses key auth). Privilege escalation on Alpine: no `sudo`
  binary, but `doas` works passwordless (wheel group, default doas.conf).
- **`runcmd` runs ONCE per disk.** Changing the vendor snippet and rebuilding
  the ISO re-runs config-stage modules but not `runcmd` — for snippet fixes,
  create a fresh guest, don't reboot.
- Log in as the `--ciuser` user (default `app`). Fresh disks change host
  keys (`ssh-keygen -R`).

MUST read `references/kvm-cloud-init.md` before editing a
`snippets/civendor-*.yaml` template or debugging a `--kvm` guest. Creating a guest
from an existing template does not need it: the budgets and gotchas above are
enough.

## Container Layout

- `/` (rootfs) -- the OS. `--os-storage` size (default 8 GB), from `PROXMOX_FS_POOL`
- `/mnt/storage` -- deployed applications and their data. `--extra-storage`
  size, from `PROXMOX_DATA_POOL`

`--storage` is deprecated (it aliased `--extra-storage`).

## Standard Sizing

RAM/vCPU only -- extra storage is opt-in (`--extra-storage`, default 0.1 GB).
Add it when the guest will actually run applications with data on disk.

| Tier | RAM | vCPU | Use case |
|------|-----|------|----------|
| Minimal | 512 MB | 1 | Static sites, simple services |
| Dev | 2048 MB | 2 | Development instances |
| Standard | 4096 MB | 2 | Production services |
| Heavy | 8192 MB | 4 | Databases, build servers |

## VMID and IP Assignment

By default VMIDs are auto-assigned: `<PROXMOX_ID_PREFIX><3-digit-index>`.
The index maps to the last IP octet:

```
Prefix: 1104, Next index: 209
VMID:   1104209
IP:     10.11.4.209/24
GW:     10.11.4.1
```

Guests outside that scheme (other nodes' networks, pre-allocated VMIDs) are
set explicitly -- flags win over env, CLI > env > derived:

| Flag | Env fallback | Meaning |
|---|---|---|
| `--vmid <n>` | `PROXMOX_VMID` | Explicit VMID (100-999999999, max 9 digits per PVE); skips auto-allocation, checked against the cluster before creating |
| `--ip <a.b.c.d>[/nn]` | `PROXMOX_IP` | Explicit address, optionally with an inline /prefix (CIDR, e.g. 10.0.0.5/24); requires `--gateway` |
| `--cidr <n>` | `PROXMOX_CIDR` | Prefix length (default 24; an inline `--ip` /prefix wins) |
| `--gateway <a.b.c.d>` | `PROXMOX_GATEWAY` | Explicit gateway; `.1` is derived only when the IP is derived |
| `--vnet` / `--bridge` / `--vlan` | `PROXMOX_VNET` / `PROXMOX_BRIDGE` / `PROXMOX_VLAN` | Network overrides |
| `--nameserver <ip>` | `PROXMOX_NAMESERVER` | Guest nameserver |
| `--search-domain <d>` | `PROXMOX_SEARCH_DOMAIN` | Used as-is (default: `<prefix>.<PROXMOX_SEARCH_DOMAIN>`) |

```sh
proxmox-create --env <profile> --kvm alpine24 --ciuser app \
    --vmid 12345022 --ip 10.123.45.22 --gateway 10.123.45.1 --cidr 24 \
    --target-node <node> <hostname> [key-source]
```

With an explicit `--ip` the guest MAC derives from the IP's octets as hex
(`10.123.45.22` -> `00:52:0a:7b:2d:16`), not from the ID prefix. The derived
prefix scheme's MAC is only valid for 4-digit prefixes (1101-1199); the IP
arithmetic itself also works for 5-digit prefixes, but such guests should
pass `--ip`/`--vmid` explicitly.

`--target-node` accepts any cluster node (validated against the API when it
is reachable), not just pve1-pve4.

## Post-Creation

1. **TLS certificate** -- `proxmox-create` initiates ACME issuance automatically.
   Issuance may still be in flight when create returns -- the container exists
   but SSH via the `tls-` domain won't work until the cert is ready (~10-30s).
2. **DNS** -- Set up friendly domains (see `proxmox-dns` skill)
3. **SSH access** -- Wait for container init and TLS cert, then confirm:

```sh
sh ~/Agents/skills/proxmox/scripts/proxmox-sh-ssh-wait [-e '<ssh-opts>'] \
    [--max-wait <seconds>] <direct-ip-domain> [<friendly-domain>]
```

`--max-wait` is the phase-1 budget in seconds. The 37s default suits LXC; a
`--kvm` guest's first boot takes minutes, so pass `--max-wait 180` for Alpine
and `--max-wait 600` for Debian or Ubuntu.

`-e` REPLACES the script's default ssh options (flags before positional
args); include what the environment needs, e.g. when the agent key is the
authorized one:
`-e '-o IdentitiesOnly=no -o StrictHostKeyChecking=accept-new'`.

Phase 1: SSH on direct-IP; delays escalate 7s/15s/15s, then 30s, then 60s until
`--max-wait` is spent. Auto-detects user (`root` standard, `app` bnna).
A host-key mismatch (reused VMID, freshly created guest) is reported with the
`ssh-keygen -R <host>` to run; clear it and rerun.
Phase 2: If friendly domain given, polls DNS propagation (max 20s).
On DNS WARN, verify CNAME (subdomain) or A+SRV (apex) records via domainpanel.
