# KVM cloud-init guests: verified behavior

Load before editing a `snippets/civendor-<image>.yaml` template, or when a
`--kvm` guest misbehaves. Flag syntax is in `proxmox-create --help`; per-image
rationale is in each template header. This file covers the behavior that is not
visible from either.

## Vendor templates (`cicustom`)

- The cloud-init media type is `cloudinit`; the parameter that selects vendor
  data is `cicustom vendor=<storage>:snippets/<file>.yaml`. `cidata` is the
  libvirt/OpenStack name for the ISO, not a PVE parameter.
- As of Dec 2026, the PVE API has no endpoint for uploading snippet files
  (cloud-init vendor templates). Deploy a template by writing
  `<storage>/snippets/<file>.yaml` on the node's mounted storage.
- As of 2026-12-12 a `--kvm` guest with no resolvable vendor template is an
  ERROR that lists the available templates; `--civendor none` is the explicit
  opt-out. Previously an unresolvable `cicustom` built without vendor data and
  the guest booted with stock defaults — and explicit `--import`/image paths
  got no default at all (the alias default only follows image aliases), so a
  guest created from an explicit image silently skipped the whole template
  (DNS, extra disk, QGA, sshd hardening) with no warning. Confirm the guest,
  never the API response.
- `runcmd` runs once per disk. Rebuilding the cloud-init ISO after editing a
  template re-runs the config-stage modules but not `runcmd`. To test a
  template change, create a fresh guest.
- As of Dec 2026, `locale` and `keyboard` are cloud-init (KVM) options only:
  `PVE::LXC::Config` defines `searchdomain` and `nameserver` but neither
  `locale` nor `keyboard`, so CT locale comes from the `vztmpl` image, or is
  set inside the container after creation.

## Users and authentication

- cloud-init applies ssh keys only after the account is unlocked. A locked
  account refuses `publickey` auth, so a password must be sent even for
  keys-only guests.
- Node-side recovery when ssh in the guest is broken: QGA still works. On PVE
  7.0.14 the command is `qm guest exec <vmid> -- <argv>` (captured output is in
  the `out-data`/`err-data` JSON fields); `qm agent <vmid> exec` does not exist.
- Root is unusable on the common cloud images: Alpine's root refuses
  `publickey`, Debian genericcloud's root key is a forced command that steers
  to `debian`, Ubuntu genericcloud locks root. Always create an explicit user
  and log in as that user.
- Alpine has no `sudo` binary; `doas` is passwordless for `wheel`.

## DNS

- Alpine's cloud-init uses the `eni` network renderer, which drops the
  nameserver block: it lands under `lo` in `/etc/network/interfaces`, which
  `setup-interfaces` ignores, so `/etc/resolv.conf` is never rendered. Write
  it with `manage_resolv_conf` + `resolv_conf` in the cloud-config stage — it
  runs before `runcmd`, so DNS works for the package installs.
- Debian and Ubuntu genericcloud render nameservers natively; no fix needed.

## The extra disk (`/mnt/storage`)

- `scsihw=virtio-scsi-single` puts the disks on virtio-scsi, so the guest sees
  `/dev/sd*`, not `/dev/vd*`. PVE creates one virtio-scsi controller per disk.
- `sd*` names come from the order the asynchronous LUN scans complete, not
  from PVE slot order, and they flip between boots — a 100 MB disk can claim
  `sda` while the 8 GB root is `sdb`, and the reverse on the next boot. Never
  hardcode a device name.
- Identify the extra disk as the `sd*` device that is not mounted and has no
  partition table.
- Format with plain `mkfs.ext4`. Its own refusal on a device that already has a
  partition table or a filesystem is the second guard against a detection bug,
  so do not force it past that check.
- Mount by UUID in fstab. Alpine 3.24 and the Debian genericcloud guests have
  no `blkid` (util-linux is not in the base image), so read the UUID from
  `tune2fs -l` (from `e2fsprogs`).

## qemu-guest-agent

- Alpine and Debian genericcloud images do not ship it; the vendor template
  must install it for `agent: 1` to work.
- `runcmd` runs mid-boot, so enabling alone leaves the service inactive until
  the next boot: `systemctl enable --now qemu-guest-agent`, or on OpenRC
  `rc-update add qemu-guest-agent default` plus `rc-service qemu-guest-agent start`.
- Verify from the node (`qm agent <vmid> ping`), not from the guest: OpenRC can
  report a service as started with no process behind it.
- In the guest the binary is `/usr/bin/qemu-ga`, so `pgrep qemu-guest-agent`
  finds nothing — search for `qemu-ga`.

## Keys-only ssh (`10-keys-only.conf`)

- sshd's option is `KbdInteractiveAuthentication`, not
  `KeyboardInteractiveAuthentication`. Verified 2026-12-08 on the Alpine 3.24
  cloud-init image (OpenSSH 10.3p1): a drop-in with the wrong spelling makes
  `sshd -t` exit 255 (`Bad configuration option: ...`) and `sshd -T` refuses to
  print any effective config. `sshd -T` prints the key as
  `kbdinteractiveauthentication`; Debian and Ubuntu print `PermitRootLogin` as
  `without-password`, the same value as `prohibit-password`.
- Every image here reads `/etc/ssh/sshd_config.d/*.conf` out of the box: the
  `Include` glob is at line 15 on Alpine 3.24, line 12 on Debian 12 and Ubuntu 24
  (verified 2026-12-08; Debian 13 applies the drop-in too, its line number and
  OpenSSH version were not recorded).
- Name the file `10-keys-only.conf`. sshd applies directives in read order, so a
  later file wins on a conflict: cloud-init writes its own
  `/etc/ssh/sshd_config.d/50-cloud-init.conf` (`PasswordAuthentication no`, seen
  on Alpine) and Ubuntu's image ships
  `/etc/ssh/sshd_config.d/60-cloudimg-settings.conf` with the same directive.
- sshd may not be running when `runcmd` executes: on the Alpine probe
  (2026-12-08) `rc-service sshd status` reported `stopped`, so the restart is what
  brings it up. On the systemd images ssh.service validates its own config
  (`ExecStartPre=/usr/sbin/sshd -t`); Ubuntu's ssh.service is socket-activated
  (`ssh.socket` listens on 22 and triggers ssh.service on demand, and
  `systemctl is-enabled ssh` reports `disabled`). Do not gate on a bare `sshd -t`
  in the guest: while the unit is stopped it fails with 'Missing privilege
  separation directory: /run/sshd', a directory systemd creates when the unit
  starts.
- Proof of a hardened guest, in the guest:
  ```sh
  sshd -T | grep -iE 'passwordauthentication|kbdinteractiveauthentication|permitrootlogin'
  ssh -o BatchMode=yes -o PreferredAuthentications=password -o PubkeyAuthentication=no app@localhost
  ssh -o BatchMode=yes -o PreferredAuthentications=keyboard-interactive -o PubkeyAuthentication=no app@localhost
  ```
  Probes 2026-12-08 (Ubuntu 24, Debian 12, Debian 13, Alpine 3.24): all four
  printed `passwordauthentication no`, `kbdinteractiveauthentication no` and
  `permitrootlogin prohibit-password` (`without-password` on Debian and Ubuntu),
  and both non-key attempts ended with `Permission denied (publickey)`.

## Creating several guests in one session

- Space the calls. The id stays locked by the create in flight before it appears in
  the API listing, so the next create can collide with it: two of four consecutive
  `--kvm` creates returned 500 on `POST /nodes/<node>/qemu/<vmid>/cloudinit` —
  "can't lock file '/var/lock/qemu-server/lock-<vmid>.conf' - got timeout"
  (verified 2026-12-08, PVE 7.0.14). Both succeeded once the earlier create had
  settled. The guest is half-built when this happens: destroy it, don't re-run the
  cloudinit call. Two back-to-back LXC creates with no delay did not hit it.

## Verifying a guest

First-boot readiness is measured in minutes, not seconds. Observed Dec 2026:
Alpine accepted ssh about 90 s after create; Debian and Ubuntu took several
minutes, Ubuntu longest because the image runs its own package updates before
`runcmd` finishes. Give `proxmox-sh-ssh-wait` that budget with `--max-wait`:
180s for an Alpine guest, 600s for Debian or Ubuntu (the 37s default is sized
for LXC).

While waiting, `qm agent <vmid> ping` from the node is the quickest sign the
guest is up, and `pvesh get /nodes/<node>/qemu/<vmid>/status/current` reports
uptime.

In this order:

1. Let the first boot finish before testing anything.
2. `cloud-init status` reports `done`.
3. SSH as the cloud-init user. A fresh disk means a fresh host key: clear the
   stale `known_hosts` entry before trusting a host-key mismatch.
4. `/mnt/storage` is mounted, and the UUID fstab entry survives a reboot.
5. `qm agent <vmid> ping` from the node.

First-boot flakiness is image-specific, not necessarily a template fault:

- **Debian 12 (bookworm genericcloud)** — as of Dec 2026, the first boot
  panics (kernel panic about 2.6 s in) and the second boot is clean. After the
  retry: cloud-init `done`, `/mnt/storage` mounted from the UUID fstab entry,
  QGA answering `qm agent ping`. Cause unknown; the same node and the same
  template ran debian13 and ubuntu24 cleanly the same day. Retry the boot
  before debugging the template. `qm reboot` sends a graceful reboot signal, which
  a panicked VM never answers; the reset is `qm stop <vmid>` then `qm start <vmid>`
  (the UI's Reset). `runcmd` still runs on the second boot — the panic kills the
  boot before cloud-init records it as done (verified 2026-12-08).
