# SteadyHarden SSH Baseline

`steadyharden.ssh_baseline` is an Ansible role that applies a safe,
SSH baseline with a rollback safety net to Ubuntu, Debian, Enterprise Linux 9 and 10,
and Amazon Linux 2023 servers: sshd hardening, fail2ban, and
automatic updates limited to security origins in the role's own configuration
(other APT or dnf-automatic fragments on the host can still add origins).

<!-- Badges are added once the repository is public and CI has run; until
then they would show false or broken status.
[![CI](https://github.com/steadyharden/ansible-role-ssh-baseline/actions/workflows/ci.yml/badge.svg)](https://github.com/steadyharden/ansible-role-ssh-baseline/actions/workflows/ci.yml)
[![Ansible Galaxy](https://img.shields.io/ansible/role/XXXXX)](https://galaxy.ansible.com/ui/standalone/roles/steadyharden/ssh_baseline/)
-->

## Why another SSH role?

Most SSH hardening roles write a new `sshd_config` and restart SSH. If the
new configuration — or a distribution quirk such as Ubuntu 24.04's socket
activation — locks you out, the run still reports success and you find out
when your next login fails.

This role's promise is different: **it only finishes when a brand-new SSH
login works.** It snapshots your SSH configuration before it changes it,
validates every change with `sshd -t`, and arms a timed self-restore before it
restarts SSH. If the
fresh-login check fails, the armed timer restores the snapshot on a best-effort
basis; the documented failure states are listed under
[If something goes wrong](#if-something-goes-wrong). This applies to runs that change SSH; a run with nothing to change skips the
transaction and the fresh-login proof.

## Safety features

- **Preflight checks first.** The role refuses to run on an unsupported OS,
  and every user in `sshb_admin_users` must already exist with a non-empty
  `~/.ssh/authorized_keys`. It fails with a clear message ("Add a key for
  USER first.") instead of continuing.
- **Admin access is checked before anything is armed.** The candidate
  configuration is rendered into a staging directory and asked, with
  `sshd -T -C user=<admin>,...`, what it would do for every admin user. If
  the effective `AllowUsers`, `AllowGroups`, `DenyUsers` or `DenyGroups`
  (from any drop-in, or from the `Match` blocks that apply to one evaluated
  connection specification per admin; see the limits below) exclude one of them, or public-key login
  or root login for `root` is switched off, the run fails before any
  snapshot, timer or SSH configuration change is made (packages and the
  rollback helpers may already be installed by then). The check asks the staged `sshd`
  (`sshd -T -C`) for the Ansible connection's source address (read from
  `SSH_CONNECTION` before any privilege escalation), or for loopback when that
  is unknown, so `Match Address` blocks are evaluated for the controller. The
  user and host parts are approximations of how sshd matches them.
  `Allow/DenyUsers` entries of the form `user@host` are matched on the user
  part and on the host part (against the source address: glob or IPv4 CIDR).
  *Limits:* this is a configuration check, not a login. Only the controller's
  own login is proven live; other admin users are not logged in as, and their
  source addresses are unknown. Host-name patterns (no reverse DNS), IPv6 CIDR
  entries and anything outside these options (`AuthorizedKeysFile`, key
  options, PAM, a locked account) are not evaluated; a host-name or IPv6
  `user@host` pattern is assumed to match. When the controller's source
  address is unknown, the host part of a `user@host` entry is treated as
  matching: an `AllowUsers` `user@host` entry counts for the admin, and a
  matching `DenyUsers` `user@host` entry still refuses the run.
- **SSH snapshot per transaction.** The snapshot covers the SSH transaction
  (it is taken before the first live sshd, socket or jail file changes);
  package installs and the files listed under "Non-SSH files" below come
  earlier or sit outside it. Each run that
  needs a change creates a NEW directory under
  `/var/backups/steadyharden/ssh/` (timestamp plus a random suffix; an
  existing snapshot is not reused). It holds `sshd_config`,
  `sshd_config.d`, the `ssh.socket` artifacts when the run switches them and,
  when `sshb_fail2ban_enabled` is true (every SSH transaction then, whether or
  not fail2ban itself changes), the fail2ban jail file, whether the service
  was running and enabled, and the bans in place. If that transaction rolls
  back, recovery removes only the bans added since the snapshot (plus the
  controller's own address), restores the
  jail file from the snapshot, then restarts the service if it was running, or stops it if it
  was not. If it was not enabled, recovery disables it; a service that was
  enabled before is not explicitly re-enabled by recovery, and enablement is
  best effort. A
  `COMPLETE` marker is written last; the rollback refuses a snapshot
  without it. `LATEST` normally points at the most recent armed snapshot and
  `ACTIVE` at the transaction still in flight; if in doubt, pass the snapshot
  directory to `sshb-rollback` explicitly. A run that changes nothing writes
  no snapshot.
- **Non-SSH files get an Ansible backup.** The role manages the
  auto-update and auto-reboot files, and writes each with `backup: true`:
  `/etc/apt/apt.conf.d/20auto-upgrades` and
  `/etc/apt/apt.conf.d/52steadyharden-unattended-upgrades` (Debian/Ubuntu);
  `/etc/dnf/automatic.conf`,
  `/etc/systemd/system/dnf-automatic.timer.d/steadyharden.conf`, and, only
  when `sshb_auto_reboot` is on, `/etc/systemd/system/sshb-auto-reboot.service`
  and `.timer` (Rocky/Alma/Amazon Linux). When the content changes, Ansible
  first copies the existing file on the host to `<file>.<pid>.<date>@<time>~`
  in the same directory (Ansible's naming; local time, not UTC). A failed
  backup fails the task before the file is overwritten. Nothing is copied when
  the content already matches. When `sshb_auto_reboot` is off and a role-made
  auto-reboot unit exists, it is renamed to `<unit>.<epoch>.XXXXXX.removed~` (`XXXXXX` is a unique
  `mktemp` suffix; not deleted by the role; a failed move removes the reserved empty
  name, fails the task and leaves the unit in place). There is
  no `.sshb-orig` copy and no automatic pruning: old backups stay until you
  remove them. The backup names are ignored by APT, dnf and systemd. These
  files are not part of the SSH rollback transaction: `sshb-rollback` never
  restores them, and you restore them by hand. These tasks use `diff: false`,
  so `--diff` does not print their contents.
- **One locked step for the whole change.** Ansible only plans, stages,
  validates (`sshd -t`) and checks the admin users; it writes no live sshd,
  socket or jail file. One root-run `sshb-rollback --apply` then holds the
  lock for the entire host-side change (snapshot, arm, publish exactly the
  staged candidate, socket switch, fail2ban, sshd restart), and a firing
  rollback waits for that lock instead of ignoring it.
- **Survives a reboot.** The rollback timer is transient and does not survive
  a reboot, so the role also installs and enables a persistent
  `sshb-rollback-boot.service`. If the host reboots while a change is
  uncommitted, that unit tries to restore the snapshot at boot (best effort;
  see the failure states below). With nothing uncommitted it does nothing. It is part of
  the safety design and has no switch.
- **Validate before anything goes live.** The new configuration is staged and
  checked with `sshd -t` first, and checked again inside
  `sshb-rollback --apply`. A candidate that fails validation is refused before
  anything goes live. (Earlier steps of the run do write: packages, the
  rollback script and boot unit, the backup directory; see "If something goes
  wrong".)
- **Dead man's switch.** After the snapshot is complete, the role arms a
  `systemd-run` timer (default 180 seconds, `sshb_rollback_seconds`) that
  restores exactly that snapshot. The pending check (under a lock shared
  with the rollback) runs before each stage of the apply script (socket
  switch, publish, fail2ban, restart and some inner steps), before the
  commit, and in the role only when the test-only hook
  (`sshb_test_pre_proof_command`) is configured. It does not run during
  the fresh-login probe. The role then drops its own connection, proves a
  *fresh* login works and commits; only the commit disarms the timer. If
  anything fails before the commit, the timer restores the snapshot on a
  best-effort basis.
- **SSH connections only.** The fresh-login proof is only meaningful over a
  real SSH connection, so when a transaction is required the role refuses to
  change sshd unless `ansible_connection` is in a fixed allowlist of SSH
  connection plugins (it refuses `local`, `docker`, ...). Test
  scenarios can opt out with `sshb_allow_non_ssh_proof: true`; do not set it
  on real hosts.
- **Ubuntu 24.04+ socket activation handled.** The socket branch is taken only
  when `systemctl is-enabled ssh.socket` reports exactly `enabled` (not
  `enabled-runtime`, `static` or anything else). When it does and
  `sshb_socket_activation` is `disable`, the role switches to `ssh.service`
  (including leftover drop-ins and links) inside the transaction, and the
  rollback covers this switch too. The snapshot also records the enablement
  state of `ssh.socket`: symlinks to it under `/etc/systemd/system` (search
  depth limited to 3, for example in `sockets.target.wants` or a site target's
  `.wants` directory) and a mask or alias link of the unit itself. A rollback
  restores those links and runs `systemctl daemon-reload`. This is best
  effort: links outside `/etc/systemd/system`, deeper than the search depth, or
  created while the transaction is running are not covered. With `sshb_socket_activation: keep`, or when
  the socket is not enabled, nothing is switched; sshd is restarted only when
  the run publishes SSH changes (an actual socket switch stops and starts
  `ssh.service` even when no SSH file changes, and the later restart is
  conditional on the publication), and an active socket can take the
  banner-only listener check instead of the "sshd owns the port" check.
- **Distro-aware.** Service names, fail2ban backends, and update mechanisms
  are handled per OS family. On Rocky/Alma, ciphers and MACs stay with
  crypto-policies; Amazon Linux 2023 has no crypto-policies and keeps the
  stock sshd crypto defaults unless `sshb_extra_options` renders `Ciphers` or
  `MACs`. On Amazon Linux 2023, fail2ban comes from the stock
  amazonlinux repository — the role skips the EPEL step there and never
  adds third-party repos. `sshb_fail2ban_enabled: false` is a real opt-out:
  the role does not install fail2ban at all.
- **Idempotent.** On a host that is already converged and unchanged, a second
  run reports `changed=0`, so the role is safe to run from cron or CI (see
  [Known limitations](#known-limitations) for owner/mode drift).
- **Check mode is a partial preview.** `--check --diff` runs the preflight
  checks and previews the package, script and update-configuration tasks. It
  writes no snapshot, starts no timer and starts no service. The transaction
  itself (staging, the admin-access check, arming, the publish and restart,
  the fresh-login proof) is skipped, so a check run cannot tell you whether
  the real run will pass those steps. The SSH planning probes (`tasks/plan.yml`) do run in check
  mode, but they use `diff: false`, so `--diff` does not
  print SSH configuration content for them. The fail2ban planning probes are
  skipped entirely in check mode. The task that writes the local
  fact file also uses `diff: false`, so `--diff` does not print fields an
  operator added to an existing fact file. A check run does not preview or
  validate the complete staged candidate: the `sshd -t` of the full candidate
  is skipped.

## Requirements

- Ansible core 2.16 or newer on the control node.
- Supported targets: Ubuntu 24.04 and 26.04, Debian 12 and 13,
  Rocky Linux 9 and 10 / AlmaLinux 9 and 10, Amazon Linux 2023.
- An SSH connection to the target (the default). The role refuses to change
  sshd over `local`, `docker` or other non-SSH connections.
- Root or `become` privileges on the target.
- `ss` (iproute2), `flock` (util-linux) and `timeout` (coreutils) on the
  target. They ship with the supported images; the role checks for them in
  preflight and fails before changing anything if one is missing. It does not
  install them. On the RedHat family, `diffutils` is installed with the role's
  required packages so `sshb-rollback` has `cmp` and `diff` on minimal EL
  images (Debian and Ubuntu ship `diffutils` as an essential package).
- Each admin user already exists on the target with an SSH key in
  `~/.ssh/authorized_keys`.

## Quick start

**Keep a second SSH session open** on each target until the first run has
finished successfully.

1. Install the role from GitHub (a Galaxy import is planned; installing
   from GitHub works today). No release is tagged yet, so the example uses
   the `main` branch. Create `requirements.yml`:

   ```yaml
   roles:
     - name: steadyharden.ssh_baseline
       src: https://github.com/steadyharden/ansible-role-ssh-baseline.git
       version: v0.1.0   # pin a release tag
   ```

   ```bash
   ansible-galaxy role install -r requirements.yml
   ```

2. Write a playbook (`site.yml`) — see [examples/site.yml](examples/site.yml):

   ```yaml
   - name: Apply the SteadyHarden SSH baseline
     hosts: all
     become: true
     roles:
       - role: steadyharden.ssh_baseline
         vars:
           # Each admin user must already exist and have an SSH key.
           sshb_admin_users: [deploy]
   ```

3. Preview the changes first:

   ```bash
   ansible-playbook -i inventory.ini site.yml --check --diff
   ```

4. Run it for real:

   ```bash
   ansible-playbook -i inventory.ini site.yml
   ```

   The role resets its own connection during the run — that is the
   fresh-login proof, not an error.

## Variables

All variables are optional except `sshb_admin_users`. Defaults are safe for
a generic server. Most behavior that could disrupt workloads is opt-in, but
not all of it: `sshb_allow_tcp_forwarding` defaults to `"no"`, which can break
`ProxyJump`, `ssh -L`/`-R` forwards and VS Code Remote SSH (see
[TCP forwarding](#tcp-forwarding-proxyjump-and-vs-code-remote-ssh)). Review the
table below before the first run.

| Variable | Default | Description |
|---|---|---|
| `sshb_admin_users` | `[]` | Admin users that must already exist with an SSH key; required, must be non-empty. |
| `sshb_port` | `22` | TCP port sshd listens on. `sshb_port` must be among the ports `sshd -T` reports (the plain-service check; the role refuses a run otherwise). The role also refuses, only on hosts where ssh.socket is enabled (`is-enabled` exactly `enabled`) and the socket switch would run (`sshb_socket_activation: disable`), when any INET Stream listener port of the merged ssh.socket differs from `sshb_port` (a socket whose INET Stream port(s) all equal `sshb_port` is allowed, even when that is not 22; an empty or unparseable INET Stream list is refused; align them, or switch to ssh.service, first). On the plain-service path the role only checks that `sshb_port` is among the ports `sshd -T` reports (it does not inspect live sockets); the INET Stream listener check applies only on the socket-switch path, and its refusal message does not list the discovered ports. The fresh-login proof and rollback cannot safely cover an in-place port change. |
| `sshb_permit_root_login` | `no` | Permit root login: `"no"`, `"prohibit-password"`, or `"yes"`. |
| `sshb_password_authentication` | `false` | Allow password authentication. |
| `sshb_kbd_interactive_authentication` | `false` | Allow keyboard-interactive (PAM) authentication. |
| `sshb_max_auth_tries` | `4` | Maximum authentication attempts per connection. |
| `sshb_login_grace_time` | `30` | Seconds a client gets to complete authentication. |
| `sshb_client_alive_interval` | `300` | Seconds between keepalive messages; `0` disables them. |
| `sshb_client_alive_count_max` | `2` | Unanswered keepalives before the client connection is dropped. |
| `sshb_allow_groups` | `[]` | Groups allowed to log in via SSH. Empty means the role writes no `AllowGroups` directive; restrictions already present elsewhere in the sshd configuration stay. |
| `sshb_x11_forwarding` | `false` | Allow X11 forwarding. |
| `sshb_allow_tcp_forwarding` | `no` | Allow TCP forwarding: `"no"`, `"local"`, `"remote"`, or `"yes"`. See [TCP forwarding](#tcp-forwarding-proxyjump-and-vs-code-remote-ssh). |
| `sshb_allow_agent_forwarding` | `false` | Allow SSH agent forwarding. |
| `sshb_crypto` | `distro` | Crypto policy: `"distro"` (leave to the distro/crypto-policies) or `"modern"` (explicit lists, Ubuntu/Debian only). On Red Hat-family hosts the role never renders Ciphers/MACs itself and the crypto policy owns them, but `sshb_extra_options` can still render those directives. |
| `sshb_extra_options` | `{}` | Extra sshd config options rendered as `Key value` lines. |
| `sshb_socket_activation` | `disable` | Ubuntu 24.04+ `ssh.socket` handling: `"disable"` (switch to `ssh.service` when the socket is enabled) or `"keep"`. |
| `sshb_rollback_seconds` | `180` | Seconds before the armed rollback starts if the transaction is not committed. |
| `sshb_test_pre_proof_command` | `""` | Test-only; never set in production. A command run on the host while the rollback timer is armed, before the fresh-login proof. Empty runs nothing. Used by the Proxmox rollback scenario to ban the controller deterministically. |
| `sshb_fail2ban_enabled` | `true` | Install and enable fail2ban with an sshd jail. `false` means the role does not install it (an existing install is left alone). |
| `sshb_fail2ban_bantime` | `1h` | Ban duration for offenders. |
| `sshb_fail2ban_findtime` | `10m` | Window in which failures count toward a ban. |
| `sshb_fail2ban_maxretry` | `5` | Failures within `findtime` that trigger a ban. |
| `sshb_fail2ban_banaction` | `""` (per distro: `nftables-multiport`) | fail2ban ban action written to the sshd jail. Empty keeps the distro value from `vars/`; set it only to another action the installed fail2ban ships. |
| `sshb_fail2ban_banaction_allports` | `""` (per distro: `nftables-allports`) | Same for the all-ports action. |
| `sshb_fail2ban_ignoreip` | `["127.0.0.1/8", "::1"]` | Addresses and CIDRs exempt from automatic bans by the role-managed SSH jail. The default exempts loopback only; see [fail2ban and your controller](#fail2ban-and-your-controller). |
| `sshb_auto_updates_enabled` | `true` | Configure automatic updates. The update packages are installed regardless; `false` only skips the role's configuration and leaves earlier update configuration and timers in place. Exception: on Rocky, AlmaLinux and Amazon Linux it also stops and disables the role-managed auto-reboot timer and archives its timer and service units (`<unit>.<epoch>.<random>.removed~`) (see [Known limitations](#known-limitations)). |
| `sshb_auto_updates_security_only` | `true` | Limit automatic updates to security patches only. This limits the origins in the role's own configuration (its `52steadyharden-unattended-upgrades` file on Debian/Ubuntu; the `upgrade_type` in the dnf-automatic configuration it writes on Rocky/Alma/Amazon Linux). Other APT or dnf-automatic configuration fragments on the host can still add or enable other origins; the role does not inspect or remove them. |
| `sshb_auto_reboot` | `false` | Reboot automatically when updates require it. On the RedHat family this installs the `needs-restarting` provider (`yum-utils`, or `dnf-utils` on Amazon Linux 2023) from the distro's stock repos, but only when automatic updates are also enabled; with updates disabled this switch only runs the cleanup path. The timer reboots only when `needs-restarting -r` reports that a reboot is required; any other failure is logged and does not reboot. Setting it back to `false` stops and disables the role-managed timer, then moves both unit files to a `.removed~` backup name. |
| `sshb_auto_reboot_time` | `03:{{ ... }}` (minute spread per host) | Daily auto-reboot time; the minute is spread deterministically per host. |
| `sshb_backup_root` | `/var/backups/steadyharden/ssh` | Directory holding the per-transaction snapshots, the `LATEST` and `ACTIVE` pointer files and the rollback lock. |
| `sshb_allow_non_ssh_proof` | `false` | Test-only. Lets the role change sshd over a non-SSH connection (container scenarios). Leave `false` on real hosts. |

### fail2ban and your controller

The default `sshb_fail2ban_ignoreip` exempts **loopback only**, and the role writes it only into its own `[sshd]` jail; other jails can still ban those addresses. Your Ansible
controller, bastion or VPN is not exempt, so a burst of failed logins from it
(a wrong key, a retry loop) can ban the address you manage the host from.
Add its address or CIDR, keeping the loopback entries (documentation range
shown):

```yaml
- role: steadyharden.ssh_baseline
  vars:
    sshb_admin_users: [deploy]
    sshb_fail2ban_ignoreip:
      - 127.0.0.1/8
      - "::1"
      - 198.51.100.0/24   # controller / bastion network
```

fail2ban is installed only when `sshb_fail2ban_enabled` is true. During the
install its service start is held back (a `policy-rc.d` on Debian and Ubuntu,
created only if none exists and removed again only when the file's full
content exactly matches the role-generated one (an edited leftover is left
alone), also after a failed install; a runtime `systemctl mask` of fail2ban and nftables on the
RedHat family, removed right after and only when the role set it),
and a fresh install is stopped and disabled until the role's armed window, so
its first activation is covered by the rollback.

**Ban action and nftables.** The jail pins `banaction = nftables-multiport`
and `banaction_allports = nftables-allports` (the same names on Ubuntu
24.04/26.04, Debian 12/13, Rocky/Alma 9/10 and Amazon Linux 2023; override
with `sshb_fail2ban_banaction` / `sshb_fail2ban_banaction_allports`). When
fail2ban is enabled the role installs the `nftables` package if it is
missing, in the same step as fail2ban and before the rollback timer is armed.
It does **not** start or enable `nftables.service` (a freshly installed one
is disabled again, not stopped): its default ruleset flushes the ruleset,
which could cut SSH. fail2ban's action creates its own table, chain and set
on demand, when it bans the first address, so no service is needed. The role never installs or
enables firewalld and ships no nftables ruleset.

*Coexistence with ufw and firewalld.* The role works alongside both. It does
not enable or start `nftables.service`, does not edit `/etc/nftables.conf`
(whose default `flush ruleset` would wipe ufw's or firewalld's rules), and
does not flush or replace any existing ruleset. The only nftables state it
causes is fail2ban's own table, which fail2ban's ban action adds at the
first ban. Ubuntu hosts with ufw installed keep behaving as before, and an
EL host whose firewalld already runs (often on the nftables backend) is left
alone. A rollback
puts the jail file back as it was: it removes
`/etc/fail2ban/jail.d/steadyharden.local` if it did not exist before the run,
or restores the earlier `steadyharden.local` if it did. Unbanning is best
effort. With a complete ban record, it removes the bans added after the
snapshot, even when the controller address is not known. With a known
controller address, it unbans that address in every jail, even if it was banned
before the run. The `nftables` package stays installed.

### TCP forwarding, ProxyJump and VS Code Remote SSH

The default is `sshb_allow_tcp_forwarding: "no"`, which writes
`AllowTcpForwarding no` to the sshd drop-in. With that setting, clients that
tunnel through the host stop working: `ssh -J` / `ProxyJump` through this
host, `ssh -L` and `ssh -R` port forwards, and VS Code Remote SSH (it sets
up a forwarded connection to its server). To allow them, override the
variable. `"local"` is enough for `ProxyJump` and for most VS Code Remote SSH
use. The values are `"local"` (`-L` only), `"remote"` (`-R` only) and `"yes"`
(both); use `"yes"` only if you need both kinds of forward:

```yaml
- role: steadyharden.ssh_baseline
  vars:
    sshb_admin_users: [deploy]
    sshb_allow_tcp_forwarding: local   # "remote" for -R only, "yes" for -L and -R
```

A bastion host that others jump through needs this override on the bastion.

The role writes the value of `sshb_allow_tcp_forwarding` into its own drop-in.
A `Match` block elsewhere or other effective controls can still override it;
the role does not evaluate forwarding.

## Tested on

Supported platforms (nine): Ubuntu 24.04, Ubuntu 26.04, Debian 12, Debian 13,
Rocky Linux 9, AlmaLinux 9, Rocky Linux 10, AlmaLinux 10 and Amazon Linux
2023. Results below are confirmed runs only; blank cells have not been tested
and make no claim.

| Distro | Docker (Molecule) | GitHub Actions CI | Proxmox rollback scenario (A10) |
|---|---|---|---|
| Ubuntu 24.04 | ✓ | | ✓ ⁴ |
| Ubuntu 26.04 | ✓ ¹ | | ✓ ⁴ |
| Debian 12 | ✓ ¹ | | ✓ ⁴ |
| Debian 13 | ✓ ¹ | | ✓ ⁴ |
| Rocky Linux 9 | ✓ | | ✓ ⁴ |
| AlmaLinux 9 | | | ✓ ⁴ |
| Rocky Linux 10 | ✓ ² | | ✓ ⁴ |
| AlmaLinux 10 | ✓ ² | | ✓ ⁴ |
| Amazon Linux 2023 | ✓ ³ | | ✓ ⁴ |

- Docker results are local `molecule test` runs: converge, idempotence
  (`changed=0`), and verify, including the refusal (negative) tests. They
  predate the transaction rework of this release candidate and are being
  re-run: **Docker tests are pending for this release candidate.** The Docker
  and GitHub Actions columns make no claim about the current transaction
  design; only the Proxmox column does (footnote ⁴).
- ¹ Last run before the `ansible_facts` refactor; the refactor itself was
  re-verified on Ubuntu 24.04 and Rocky Linux 9.
- ² EL 10 runs used the native arm64 image variants (Apple Silicon host);
  official EL 10 x86_64 images require an x86-64-v3 CPU. AlmaLinux 10 runs
  in its own scenario on the official `almalinux:10` image (no geerlingguy
  build exists).
- ³ Amazon Linux 2023 runs in its own scenario on a local build from the
  official `amazonlinux:2023` image (the base ships no systemd or sudo),
  also on arm64. fail2ban comes from the stock amazonlinux repository;
  the EPEL step is skipped there.
- ⁴ The Proxmox rollback scenario (lockout, dead man's switch restores
  login) is run on real VMs: it must pass on all nine platforms for each
  release candidate, and the run log for a tagged release is recorded in the
  release notes. The
  other Proxmox scenario (`proxmox`, full converge plus reboot) has no
  recorded result here.
- The GitHub Actions workflow exists but has not run yet; its cells stay
  blank until confirmed. The workflow also runs lint and two Molecule legs
  on ansible-core 2.16, the minimum supported version.

## If something goes wrong

The role is built so that a bad change is rolled back automatically on a
best-effort basis: the restore can refuse a snapshot (for example one without
`COMPLETE`), skips a snapshot that is already committed (only on the timer
and boot recovery paths; an explicit manual rollback can still restore a
committed snapshot), and has documented
failure states (see [Unfinished transactions](#unfinished-transactions)). A run that finds
nothing to change does none of this (no snapshot, no timer). When it does
change something, the apply order is:

1. Refuse to start while an earlier transaction is unfinished (see
   [Unfinished transactions](#unfinished-transactions)); this runs before any
   package is installed. Preflight fails early if `ss`, `flock` or `timeout`
   is missing. Then install the required packages, fail2ban and nftables if
   enabled, the rollback script and the boot unit. These steps DO change the
   host before the timer exists and before the SSH snapshot, and SSH rollback
   leaves installed packages in place. Only the fail2ban and nftables install
   uses a start inhibit; the other package tasks (for example
   `openssh-server`) are not inhibited and are not covered by the snapshot.
   The inhibit is needed, and verified, only when a unit-presence probe finds
   fail2ban or nftables missing (Debian/Ubuntu: a `policy-rc.d` that answers
   101 for both; EL: a runtime mask of both units); the role refuses to
   install if it cannot establish it, so a fresh fail2ban or nftables is
   normally not running before the timer is armed. Then
   stage the one candidate sshd configuration, validate it with `sshd -t`, and
   check that every admin user is still allowed in. No sshd, socket or jail
   file has changed yet.
2. `sshb-rollback --apply` (the role uses `--apply`; the Proxmox harness uses
   `--begin`), one locked, root-run step. It checks that the live
   `sshd_config` and drop-ins are still the ones that were staged (the
   role's own `00-steadyharden.conf` is excluded from that comparison), then
   creates a NEW snapshot directory (sshd configuration, `sshd_config.d`,
   socket artifacts, fail2ban state), writes `COMPLETE`, records it as
   `ACTIVE`, arms the rollback timer (default 180 seconds,
   `sshb_rollback_seconds`) for that exact directory and moves `LATEST` (a
   failure to update `LATEST` is only a warning). An `--apply` refused at its
   stage check (a bad or stale stage directory, or a candidate that fails
   `sshd -t`) leaves the SSH configuration, socket and jail files, snapshots
   and timer arming unchanged; it can still touch the lock file and recreate
   `/run/sshd`. A later nonzero exit can leave a new snapshot and an armed
   timer in place, and can follow a partial publish; in that case the armed timer
   is what restores the previous state.
3. Still in that run, the script checks that the timer for this snapshot is
   still waiting at several points (before the socket switch, the publish, the
   fail2ban step and the sshd restart). Its time budget is approximately 120
   seconds and is checked at those points, not inside a step. Listener and
   banner polling stops at about that budget; the check can run a little past
   it (a timed-out connection can lead to further probes), and there is no
   hard cap. The script's calls to `systemctl`, `sshd`, `fail2ban-client` (including the
   `fail2ban-client status sshd` readiness probe, 30 seconds per call) and similar
   services are wrapped in `timeout`; plain file utilities (`cmp`, `diff`,
   `install`, `mv`, `cp`) are not time-limited. In order, it then: switches
   `ssh.socket` (Ubuntu 24.04+), publishes the staged candidate (the bytes
   that were validated; only the `Include` path is rewritten), installs the
   fail2ban jail and (re)starts fail2ban, and, only when SSH files were
   published, restarts sshd and checks that the listener on the SSH port is
   sshd and answers with an SSH banner. While `ssh.socket` is active, the
   listener does not have to be sshd itself, but it must still answer with an
   SSH banner. A socket-only switch is checked the same way even when no SSH
   file was published. It then writes
   `APPLIED` and exits, which releases the lock. No handler restarts sshd or
   fail2ban.
4. Drop the connection and prove a brand-new SSH login works.
5. `sshb-rollback --commit`, one locked step. It is refused with a nonzero
   exit if the snapshot is not the `ACTIVE` applied one, or if a rollback has
   started, finished or is not pending. It records `COMMITTED` and then stops
   the timer, and a timer or boot rollback that finds `COMMITTED` (or a
   snapshot that is no longer `ACTIVE`) does nothing. If the commit task
   fails, check `sshb-rollback --status` and the timer before assuming
   anything: the commit may have been recorded while the timer is still
   active, or the timer may already be stopped. If the commit is refused the
   play fails, because the login may have been served by the restored
   configuration.

If the host reboots before the commit, `sshb-rollback-boot.service` tries to
restore the snapshot at boot (journal:
`journalctl -u sshb-rollback-boot.service`). A rollback waits for the lock
instead of ignoring it. If the timed rollback gives up waiting for the lock it
exits nonzero (the unit shows as failed) and restores nothing in that
attempt; boot recovery and a manual `sshb-rollback` run are separate
best-effort attempts. A snapshot that is no longer `ACTIVE` is skipped: timer and boot recovery restore only the snapshot still named in `ACTIVE`, and a timer invocation for a snapshot that is no longer `ACTIVE` does nothing. A failure while arming can leave an armed timer in place before anything is published.

If any step between arming and committing fails, the timer fires
`/usr/local/sbin/sshb-rollback` on the host. It restores the snapshot it was
armed with, even if a later run has since moved `LATEST`. Recovery is best
effort. In outline, it (the SSH files stay untouched until the `sshd -t` re-check below passes; the fail2ban step comes first and may already have changed the jail or the service):

- puts the fail2ban jail back (or removes it if it did not exist before),
  unbans, best effort, addresses banned since the snapshot and the
  controller's own address when known, and restarts or stops fail2ban
  according to whether it was running, and disables it if it was not enabled
  (a service that was enabled is not re-enabled). This runs as a separate process with its own
  timeout, so a stuck fail2ban should not stop the sshd restore, though it
  can delay it;
- stages the snapshot's `sshd_config` and `sshd_config.d` next to the live
  files and, on the RedHat family, relabels them with `restorecon`. A relabel
  failure is reported; on an Enforcing host a failure on the staged files
  stops the restore before the live SSH files are touched (the fail2ban step
  has already run and may have changed the jail or service), but recovery is best
  effort and a later relabel failure can leave restored files in place. On
  Debian and Ubuntu it recreates `/run/sshd`;
- re-checks the staged configuration with `sshd -t` and does not touch the
  live SSH files if it fails (the fail2ban step above may already have changed
  the jail or service); then swaps it in, which puts the role's
  `00-steadyharden.conf` drop-in and the `Include` line back as they were in
  the snapshot;
- if the run had switched `ssh.socket` to `ssh.service`, reverts that switch
  (restores the saved drop-ins and enablement links, reloads systemd, then
  enables and starts the socket), with a fallback that runs after a failure to stop `ssh.service` or to
  bring up and verify the socket, and attempts to start and verify an sshd
  listener (best effort; an earlier `daemon-reload` failure returns
  immediately, without the fallback). The restore is resumable: an interrupted restore is picked up by the
  next run (timer, boot unit or by hand), and the original snapshot stays;
- restarts the ssh service (when the socket was switched, the socket branch
  instead starts `ssh.socket` and checks it is active) and waits for a listener
  on the SSH port that answers with an SSH banner (a banner check, not a full
  SSH handshake).
  `ROLLBACK_DONE` is written only after that check; if the check or the write
  fails the rollback is `ROLLBACK_FAILED`.

Give the rollback timer (180 seconds by default) time to fire, then log in
again; lock waits, fail2ban cleanup and listener checks can add time before
SSH returns. The host should then be back on its previous configuration; if
not, check the journal and the markers below. The script writes to the journal:
`journalctl -u sshb-rollback.service`. Markers in the snapshot directory
record what happened: `COMPLETE`, `COMMITTED`, `ROLLBACK_STARTED`, then
`ROLLBACK_DONE` or `ROLLBACK_FAILED`. If you are locked out and the timer has
not restored access, use the console and roll back to the snapshot named in
`ACTIVE`, not to the `LATEST` default (see "Manual rollback" below):

```bash
(
  set -eu
  backup_root=/var/backups/steadyharden/ssh    # your sshb_backup_root if you changed it
  snap="$(sudo cat "$backup_root/ACTIVE")" || snap=""
  if [ -z "$snap" ]; then
    echo "No ACTIVE snapshot: nothing is in flight. Check 'journalctl -u sshb-rollback.service' and the markers in $backup_root before restoring anything." >&2
    exit 1
  fi
  echo "Rolling back to: $snap"
  sudo /usr/local/sbin/sshb-rollback "$snap"
)
```

The block runs in a subshell, so a failure does not close your console
session. If `ACTIVE` is missing or empty it stops without calling the script
(the script treats an empty argument as no argument and would fall back to
`LATEST`). If you changed `sshb_backup_root`, put that path in `backup_root`.

### Unfinished transactions

Before it changes anything, the role reads `sshb-rollback --status` and
refuses to continue (changing nothing and touching no timer) unless the state
is `none` or `rolled-back`. The role also checks the live timer and rollback
service independently, so `none` and `rolled-back` can still be refused when
the timer is waiting or the rollback service is busy:

| State | Meaning | What to do |
|---|---|---|
| `none` | No transaction in flight. | The run continues. |
| `pending` | The rollback timer is armed. | Wait for it to fire and finish, then run the role again. |
| `running` | The transaction lock is busy or the rollback service is busy. | Wait for it to finish. If the rollback service is shown as failed, inspect `journalctl -u sshb-rollback.service` and run `systemctl reset-failed sshb-rollback.service` instead of waiting. |
| `rolled-back` | A rollback completed: the SSH files and sshd are restored. fail2ban recovery is best effort; a failure there is logged and does not change this status. | The run continues. A rerun may find the host already converged and skip a new transaction. |
| `rollback-failed` | A rollback started and did not finish; the host may be half restored. | Read the journal and repair by hand, or run the script again with the snapshot named in `ACTIVE`. |
| `unresolved` | A transaction is recorded but no timer is armed (for example a reboot lost the transient timer and the boot unit did not run or failed). | Restore with `sshb-rollback <snapshot>`, then run the role again. This can also mean a timer or service exists but `ACTIVE` is missing or unusable, so there may be no snapshot to restore: list the snapshot directories under the backup root and choose one explicitly, or read the journal. |

A `sshb-rollback.service` that is in the failed state also blocks the run
(unless the record says the rollback completed): read the journal, repair,
then `systemctl reset-failed sshb-rollback.service`.

### Manual rollback and script modes

The installed script is `/usr/local/sbin/sshb-rollback`. To restore by hand
after a change that has not been committed, give it the snapshot directory
named in `ACTIVE` (the transaction still in flight). Read it first:

```bash
(
  set -eu
  backup_root=/var/backups/steadyharden/ssh    # your sshb_backup_root if you changed it
  snap="$(sudo cat "$backup_root/ACTIVE")" || snap=""
  if [ -z "$snap" ]; then
    echo "No ACTIVE snapshot: nothing is in flight. Check 'journalctl -u sshb-rollback.service' and the markers in $backup_root before restoring anything." >&2
    exit 1
  fi
  echo "Rolling back to: $snap"
  sudo /usr/local/sbin/sshb-rollback "$snap"
)
```

Use the same block as in the lockout recovery above: it never passes an empty
value, and `backup_root` is where a custom `sshb_backup_root` goes.

The helper uses the configured `sshb_backup_root` (default
`/var/backups/steadyharden/ssh/`) and only accepts a snapshot directory
directly below it. Running it with no argument uses the
snapshot `LATEST` points at. That is normally the most recent armed snapshot,
but updating `LATEST` is best effort and can fail, so it can name an older
snapshot or be missing; do not rely on it when you are recovering from a
lockout.

When you restore a snapshot by hand (you name it, or run it with no argument
so it uses `LATEST`), the state that the restore replaces is kept at
`<sshb_backup_root>/pre-restore-<UTC timestamp>` (a `.N` suffix if that name
exists), mode `0700`, with the files' own modes unchanged. It holds the live
`sshd_config` and drop-in directory (which can be newer than any snapshot)
and, where they exist, the managed fail2ban jail (`fail2ban/`), and, when the
restore reverts an `ssh.socket` switch, the `ssh.socket` drop-ins
(`socket/`) and the `ssh.socket` / `ssh.service` enablement and mask links
(`enablement/`). Every manual restore also keeps, under `enablement/`, each
symlink below `/etc/systemd/system` (the same search depth) that points at
`fail2ban.service` (a site-added `<target>.wants` or `.requires` link or an
alias), a mask at `/etc/systemd/system/fail2ban.service` and a regular unit file
there, because restoring a snapshot taken while fail2ban was disabled runs
`systemctl disable fail2ban.service`, which can remove such a link. To put one
back, run `sudo cp -a <archive>/enablement/etc/systemd/system/<path> /etc/systemd/system/<path>` (create the parent `.wants` directory first if it is gone)
for each path the `MANIFEST` lists as `enablement/etc/systemd/system/<path>`,
then `sudo systemctl daemon-reload`. It also holds whatever now sits at each path the socket
and service-link restores will write (a regular file, link or directory an operator installed
since the snapshot), mirrored under `replaced/` by absolute path (links kept as
links). When a replaced destination is a symlink that resolves to a regular
file (excluding virtual filesystems `/proc`, `/sys`, `/dev`, paths under the
backup or restore work directories, and targets over 1 MiB; dangling symlinks
are skipped cleanly), the archive also keeps that target's previous contents
under `replaced-targets/<canonical path>` and lists it in `MANIFEST`. During
the restore itself, saved socket drop-ins and enablement links are installed
entry by entry without dereferencing destination symlinks, replacing a
conflicting symlink rather than writing through it; a conflicting real
directory at a saved file or link path (or a conflicting non-directory at a
saved directory path) is moved aside to a unique
`<path>.sshb-displaced.<UTC timestamp>[.N]` sibling instead of deleted, with a
WARN logged (or left untouched with an ERROR if moving it aside fails). The ancillary files (fail2ban jail, socket and enablement links) are
captured before the restore changes anything; the SSH config files are captured
just before their own replacement, after fail2ban recovery has run. A `MANIFEST`
file (mode `0600`) lists only the paths actually captured (absent paths are
not listed). The role never deletes it and it is not a
snapshot (the helper refuses it as an argument and `LATEST` never points at
it); delete it by hand once you have checked the restored SSH. Its size depends
on the live configuration. The copy is made in a hidden
`.pre-restore-tmp.*` directory, compared, synced and renamed into place before
the retained files are removed; if a `.pre-restore-tmp.*` is left behind (an
interrupted restore) the next manual restore logs a WARN, because it may hold
a previous archive, and never deletes it.

While a manual restore runs, a `MANUAL` marker (mode `0600`, written durably
before anything is changed) sits in `/etc/ssh/.sshb-restore`. It is removed
only after the archive is in place. A timer or boot rollback that finds the
marker (the manual run was interrupted, or its archive failed) keeps the
retained files and archives them instead of dropping them. If the archive copy
fails, the retained files stay in `/etc/ssh/.sshb-restore/trash`, the marker
stays and the restore carries on; copy `trash` elsewhere before running
another restore. The retained `trash`, `MANUAL` and `CAPTURED` hold the FIRST
capture: a later restore keeps it, so its manifest and ancillary files describe
the first restore's scope, even if a different snapshot is restored later. A rollback started by the timer or the boot unit with no marker replaces
the role's own failed change and does not keep a copy.

A snapshot without a `COMPLETE` marker is refused. The script exits nonzero
with a message on failure; its source lists the exact codes. The role itself
uses these modes, all under one lock:

| Mode | Purpose |
|---|---|
| `--apply --seconds N --stage DIR [--socket] [--fail2ban]` | The whole host-side change in one locked run (see above); prints `SNAPSHOT=<dir>`. Exits nonzero with a message on a bad stage directory or a candidate that fails validation. |
| `--begin --seconds N [--socket] [--fail2ban]` | Snapshot, arm the timer, move `LATEST` only (no publish); prints `SNAPSHOT=<dir>`. Used by the Proxmox test harness, not by the role. |
| `--check SNAPSHOT` | Succeeds only while SNAPSHOT is the `ACTIVE` transaction and still pending with its own timer. |
| `--commit SNAPSHOT` | Record `COMMITTED`, then stop the timer. On a snapshot that is already committed it succeeds (idempotent). Exit 23 means `COMMITTED` was recorded but the timer is still active; a late rollback does nothing, and you can stop the timer yourself. Otherwise refused with a nonzero exit unless the transaction is `ACTIVE`, applied and still pending, or if a rollback has started, finished or is not pending. If it fails, check `--status` and the timer. |
| `--boot` | Roll back an uncommitted `ACTIVE` snapshot (run by `sshb-rollback-boot.service` at boot). |
| `--status` | Print `none`, `pending`, `running`, `rolled-back`, `rollback-failed` or `unresolved`. |
| `[--timer] [SNAPSHOT]` | Roll back (what the timer runs). |

If you hit a problem, please open a GitHub issue with the failure output
(see Support below).

## Known limitations

- On Red Hat-family distros (Rocky, AlmaLinux, Amazon Linux 2023), turning
  `sshb` auto-reboot back off disables `sshb-auto-reboot.timer`
  (`tasks/updates_redhat.yml`). That disable can remove a site-added `.wants`
  or alias link to the timer, and only the role's unit files are backed up, not
  enablement links.
- If a site's `fail2ban.service` declares `Also=` companion units, a manual
  restore that runs `systemctl disable fail2ban.service` can also disable those
  companions and remove their enablement links. The manual pre-restore archive
  keeps the `fail2ban.service` unit file and links that target it, but not
  links to companion units.
- The role owns `/etc/ansible/facts.d/steadyharden_ssh.fact` and rewrites it
  with its own fields (`managed_by`, `role_version`, `configured_at`,
  `settings_sha256`); fields added by an operator are not kept. When the
  content changes, the previous file is backed up next to it with a `~`
  backup name, which Ansible does not load as a fact.
- If only the owner or mode of a managed drop-in or of the fail2ban jail file
  has drifted, each run reports a change but does not correct it; fix the
  permissions by hand. (The plan step sees the owner/mode difference and
  starts a transaction, but the publish and jail install steps only compare
  file content.)
- If fail2ban is running but its status check fails when the snapshot is
  taken, there is no complete ban record, so rollback leaves bans alone apart
  from unbanning the controller (best effort). If a single jail's query fails
  then, rollback leaves that jail's bans alone (it is marked incomplete) apart
  from the controller. The controller address is the one the role read from
  `SSH_CONNECTION`; without one (no SSH connection) only the
  controller-specific unban is skipped: bans added during the run are still
  removed from every jail whose snapshot record is complete.
- Recovery checks for a local SSH banner on one listening address. The apply
  flow separately verifies a fresh controller login.
- Package installation precedes the SSH transaction. SSH rollback leaves
  installed packages in place.
- Complex nested SSH `Include` chains can resolve through live paths during
  staging.
- Interrupted restores resume from the retained snapshot on boot or manual
  retry.
- A manual rollback compares current bans with the chosen snapshot, so it can
  remove bans added after the original run ended.
- During a manual restore, restoring saved systemd directories applies the
  saved mode, owner and timestamps onto an existing directory such as a
  `<target>.wants` directory; file contents are not affected, and the previous
  directory attributes are not archived.
- Concurrent runs against the same host are unsupported.
- Non-SSH file backups (`<file>.<pid>.<date>@<time>~`, `*.removed~`) are not
  restored by `sshb-rollback` and are not pruned. This includes the backups
  of the rollback script and the boot unit, which are written before the SSH
  snapshot, and the archived auto-reboot units (`<unit>.<epoch>.<random>.removed~`;
  each name is unique and an existing archive is not overwritten).
- Staging can fail before validation (for example, the backup filesystem is
  full); the staging failure message then shows no `sshd -t` exit code,
  because validation never ran. The rescue covers the whole staging block, so
  a staging failure can happen before or during validation; when `sshd -t`
  rejected the candidate it was discarded. The live configuration is unchanged
  in every case, and removing the stage directory afterwards is best effort: a rejected candidate can remain in the stage directory, but it is never published. The `sshd -t` exit code appears in the message only when `sshd -t` actually ran.
- On a fresh host, check mode can fail when a template needs a directory that
  an earlier task only previewed creating.
- Unusual layouts are refused in preflight, before any SSH change: a symlinked
  `sshd_config`, `sshd_config.d` directory or
  `sshd_config.d/00-steadyharden.conf`, and an `Include` directive inside a
  `Match` block in the main `sshd_config` (a scoped Include). The role does
  not rewrite or preserve them. Replace a link with a regular file or
  directory, then run again. For a scoped `Include`, do NOT simply move the
  line above the first `Match`: that makes every directive in the included
  files global (for example a `ForceCommand` meant for one group would then
  apply to the Ansible admin account too), and you would be making that edit
  before the role can snapshot or protect it. Restructure the included files
  yourself, and check them with `sshd -T`, before you run the role again.
- The scoped-Include check reads only the main `sshd_config`, not included
  files.
- A rollback can report `ROLLBACK_DONE` when `ssh.socket` is back and serves a
  banner even if restoring a saved `ssh.service` link, or the `daemon-reload`
  after it, failed; that failure is logged as `ERROR` or `WARN` in the
  `sshb-rollback` journal, so read it after a rollback.
- The `ssh.socket` enablement scan records direct symlinks whose target
  basename is `ssh.socket` (and the unit's own path, for example a mask), to a
  depth of 3 under `/etc/systemd/system` only. It does not resolve differently
  named aliases. Rollback runs `systemctl enable`, which can recreate vendor
  links, so it is not an exact replay of the earlier state.
- Proxmox test harness: the case A check samples with periodic probes and
  cannot rule out a successful login between samples; its rollback timestamp
  is read from the VM journal. Case B does not prove that the extra enablement
  link actually disappeared during the switch, and it accepts `enabled-runtime`.
- The admin-access check evaluates the candidate configuration for the
  controller's source address (`sshd -T` with a connection spec). It does not
  prove the login path; the later fresh-connection check does. Test other
  admin login paths separately.
- Recovery output in the recovery unit's journal (including
  `systemctl status` output) can include site details.
- A staging failure (the rescue covers the whole staging block) can happen
  before or during validation. When `sshd -t` rejected the candidate, the role
  discarded it and withheld sshd's diagnostics; the live configuration is
  unchanged in every case. A plain `sshd -t` on the host validates the live
  configuration only.
- The rollback timer variable has a 30-second minimum, and commands run under
  `timeout -k` escalate to SIGKILL about five seconds after the timeout.
- Output is reduced, not guaranteed clean: the role suppresses sshd
  diagnostics, `sshd -T` reads, planning probes and the staged-file diffs, but
  `-vvv`, debug callbacks and third-party plugins may still show more than a
  normal run.
- The Proxmox test harness identifies its VMs by the `shb_molecule` tag and the
  test pool (best effort). It assumes a dedicated test pool and exclusive use of
  the configured VMIDs and addresses.
- Automatic-update opt-out (`sshb_auto_updates_enabled: false`) skips
  configuration and can leave previously enabled updates in place; on
  Debian/Ubuntu it can also leave the previous unattended-upgrade reboot
  setting.
- The rollback delay starts recovery; lock waits, fail2ban cleanup and listener
  checks can add time before SSH returns.
- An interrupted auto-reboot archive operation can leave an empty
  `.removed~` reservation file.
- The apply time budget is approximately 120 seconds, checked at the pending
  checks. Listener polling stops at about the budget but can run a little
  past it; there is no hard cap, and plain file operations are not
  time-limited.
- When an Ansible module or command task fails (for example
  `systemd_service`/`systemctl`, `getent`/`stat` lookups during preflight, mask
  management, or the fresh-login probe), Ansible's normal failure output may
  include the raw system error text from that tool, which can name
  site-defined paths, unit names, users or SSH client diagnostics. The role
  does not filter module error text. The rollback script's snapshot,
  pre-restore archive and restore-path filesystem commands use capture wrappers
  and print only generic step labels and exit codes.
- A `sshb_backup_root` whose canonical target contains whitespace is
  unsupported. Preflight runs `realpath -m -- <root>` (the root need not exist
  yet) and fails unless the output splits into exactly one whitespace-separated
  word; it checks only that canonical path string, before any change. The
  refusal message names only the configured `sshb_backup_root`, not the
  resolved target.

## Want the whole baseline?

This role is the SSH piece of the SteadyHarden baseline. The full baseline
kit adds access policy (PAM, faillock), firewall, kernel sysctls,
AppArmor/SELinux, auditd, integrity logging, and an evidence report:
<https://steadyharden.com/baseline>

## Support

GitHub issues: <https://github.com/steadyharden/ansible-role-ssh-baseline/issues>

## License

[MIT](LICENSE). Copyright (c) 2026 Mackie Family Co. LLC.
SteadyHarden™ is a trade name of Mackie Family Co. LLC.
