# proxmox-sh

Proxmox VM/LXC management skills and scripts for agent-assisted deploys.

## Setup

Skills should be symlinked into the agent's global skills directory so they
are discoverable. If the symlinks are missing, suggest creating them.

The three skill directories to link:

```
skills/proxmox
skills/proxmox-create-vm
skills/proxmox-dns
```

## Structure

```
skills/
  proxmox/              Index skill (load first)
    scripts/            Shell scripts (agent runs these, not the user)
    references/         On-demand reference files
  proxmox-create-vm/    VM creation sub-skill
    references/         KVM cloud-init behavior (loaded on demand)
  proxmox-dns/          DNS management sub-skill
    references/         Apex domain reference (loaded on demand)
```

## Conventions

- Scripts output TSV with `# section` headers and `# AGENT:` inline hints
- Skills target 32k-context mid-tier/on-device agents
- Agent runs all scripts directly; only escalates to the user on roadblocks
- Script output is hidden from the user; agent must reformat into response text
- References capture only what is not discoverable from `--help`, a man page,
  or upstream docs: the mechanism, the gotcha, the verified absence.
- References record verified behavior: what to do, and what was observed on a
  real guest or node. A verified absence is high-value — "as of Dec 2026 the
  PVE API has no snippet upload endpoint" — but state it with the date and how
  it was checked. Never record an untested guess about a flag, parameter, or
  endpoint.

## Releases

The version is `fn_version()` in `bin/proxmox-create`: `v0.<yyyy>.<mm>.<dd>-<n>`
(`n` = the nth release on that date).

The bump is part of the release, not a follow-up:

1. `chore: bump proxmox-create to v0.<yyyy>.<mm>.<dd>-<n>` on the feature branch,
   before the merge
2. rebase/fast-forward `main` (no merge commits)
3. `git tag v0.<yyyy>.<mm>.<dd>-<n> main`, then push the tags
4. publish the GitHub release for that tag

Before tagging, confirm the bump already landed:

```sh
sh bin/proxmox-create --version 2>&1
git tag -l | tail -1
```

They must match. A tag without a matching `fn_version()` bump ships a binary that
reports an older version than the release it is tagged to.
