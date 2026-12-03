# SteadyHarden SSH Baseline

`steadyharden.ssh_baseline` is an Ansible role that applies a safe,
SSH baseline with a rollback safety net to Ubuntu, Debian, Enterprise Linux 9 and 10,
and Amazon Linux 2023 servers: sshd hardening, fail2ban, and
security-only automatic updates.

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
  (from any drop-in or `Match` block) exclude one of them, or public-key login
  or root login for `root` is switched off, the run fails before any
  snapshot, timer or SSH configuration change is made (packages and the
  rollback helpers may already be installed by then). The check asks the staged `sshd`
  (`sshd -T -C`) for the Ansible connection's source address (read from
  `SSH_CONNECTION` before any privilege escalation), or for loopback when that
  is unknown, so `Match Address` blocks are evaluated for the controller.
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
  existing snapshot is never reused or merged). It holds `sshd_config`,
  `sshd_config.d`, the `ssh.socket` artifacts when the run switches them and,
  when `sshb_fail2ban_enabled` is true (every SSH transaction then, whether or
  not fail2ban itself changes), the fail2ban jail file, whether the service
  was running and enabled, and the bans in place. If that transaction rolls
  back, recovery removes only the bans added since the snapshot (plus the
  controller's own address) and restores the recorded service state. A
  `COMPLETE` marker is written last; the rollback refuses a snapshot
  without it. `LATEST` points at the newest complete, armed snapshot and
  `ACTIVE` at the transaction still in flight; both hold the canonical
  (`realpath`) snapshot path, so a symlinked `sshb_backup_root` works. A run
  that changes nothing writes no snapshot.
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
  `mktemp` suffix; never deleted; a failed move removes the reserved empty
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
  checked with `sshd -t` first; if sshd rejects it at this staging check the
  run stops with the `sshd -t` exit code (diagnostics are withheld; run
  `sshd -t` on the host) and no sshd, socket or jail file is changed. The
  candidate is validated a second time inside `sshb-rollback --apply`; a
  rejection there does not pass on the validator's code: `--apply` exits 29
  and changes nothing. (Earlier
  steps of the run do write: packages, the rollback script and boot unit, the
  backup directory; see "If something goes wrong".)
- **Dead man's switch.** After the snapshot is complete, the role arms a
  `systemd-run` timer (default 180 seconds, `sshb_rollback_seconds`) that
  restores exactly that snapshot. The pending check (under a lock shared
  with the rollback) runs before each stage of the apply script (socket
  switch, publish, fail2ban, restart and some inner steps), before the
  commit, and in the role before the test-only hook. It does not run during
  the fresh-login probe: that probe is `wait_for_connection` with a 60 s
  timeout. Writing the final `APPLIED` marker is also not preceded by a
  fresh check; the commit refuses unless the timer is still waiting.
  The role then drops its own connection, proves a *fresh* login works and
  commits; only the commit disarms the timer, so it stays armed until the
  commit succeeds, not just until the login works. If anything fails before the
  commit, the timer restores the snapshot on a best-effort basis.
- **SSH connections only.** The fresh-login proof is only meaningful over a
  real SSH connection, so the role refuses to change sshd when
  `ansible_connection` is not an SSH plugin (`local`, `docker`, ...). Test
  scenarios can opt out with `sshb_allow_non_ssh_proof: true`; do not set it
  on real hosts.
- **Ubuntu 24.04+ socket activation handled.** When `ssh.socket` is enabled and
  `sshb_socket_activation` is `disable`, the role switches to `ssh.service`
  (including leftover drop-ins and links) inside the transaction, and the
  rollback covers this switch too. With `sshb_socket_activation: keep`, or when
  the socket is not enabled, nothing is switched; sshd is restarted only when
  the run publishes SSH changes, and an active socket can take the
  banner-only listener check instead of the "sshd owns the port" check.
- **Distro-aware.** Service names, fail2ban backends, and update mechanisms
  are handled per OS family. On Rocky/Alma, ciphers and MACs stay with
  crypto-policies; Amazon Linux 2023 has no crypto-policies and keeps the
  stock sshd defaults. On Amazon Linux 2023, fail2ban comes from the stock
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
  the real run will pass those steps. The planning probes do run in check
  mode (`tasks/plan.yml`), but they use `diff: false`, so `--diff` does not
  print SSH configuration content for them. The task that writes the local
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
  install them.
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
       version: main   # unreleased: no version tag exists yet; pin a tag here once one is published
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
| `sshb_port` | `22` | TCP port sshd listens on. Must equal the current port — the role refuses an in-place port change (see preflight), because the fresh-login proof and rollback cannot safely cover it. |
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
| `sshb_crypto` | `distro` | Crypto policy: `"distro"` (leave to the distro/crypto-policies) or `"modern"` (explicit lists, Ubuntu/Debian only). |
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
| `sshb_auto_updates_security_only` | `true` | Limit automatic updates to security patches only. |
| `sshb_auto_reboot` | `false` | Reboot automatically when updates require it. On the RedHat family this installs the `needs-restarting` provider (`yum-utils`, or `dnf-utils` on Amazon Linux 2023) from the distro's stock repos; installed only when this is on. The timer reboots only when `needs-restarting -r` exits 1 (reboot required); any other failure is logged and does not reboot. Setting it back to `false` stops and disables the role-managed timer, then moves both unit files to a `.removed~` backup name. |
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
  login) passed on real VMs. The current transaction design, including the
  boot unit, has been tested on all nine Proxmox platforms (A10). The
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
   failure to update `LATEST` is only a warning).
3. Still in that run, the script checks that the timer for this snapshot is
   still waiting before the socket switch, the publish, the fail2ban step and
   the sshd restart, and before some inner steps. It does not check again
   before writing `APPLIED` or during the fresh-login probe in step 4. The
   120 s apply budget is enforced at those pending checks, not inside a
   step and not on every operation. Listener and banner polling stops once
   the budget is used up, but one final attempt can still run after it, and
   each probe has its own timeout, so that check can take a little longer than
   the budget. The
   script's `systemctl`, `journalctl`, `systemd-run`, `sync`, `sshd`, `ss`,
   `fail2ban-client` and `restorecon` calls are wrapped in `timeout -k`, a separate
   per-command limit from the apply budget (the banner
   and listener polls share one deadline; plain file
   operations such as `cp`, `mv` and `rm` are not time-limited): switch `ssh.socket`
   (Ubuntu 24.04+), publish the staged candidate (the same bytes that were
   validated; only the `Include` path is rewritten to the live drop-in
   directory), install the fail2ban jail and (re)start fail2ban, and, only
   when SSH files were published, restart sshd and check the listener on the
   SSH port is sshd and answers with an SSH banner (a fail2ban-only
   transaction skips the SSH restart and listener check). While `ssh.socket`
   is still active, that check takes the banner-only path: any listener on
   the port counts. A socket-only switch starts `ssh.service` and runs the
   sshd listener check at that point, even when no SSH files are published.
   It then writes `APPLIED`
   and exits, which releases the lock. No handler restarts sshd or fail2ban.
4. Drop the connection and prove a brand-new SSH login works.
5. `sshb-rollback --commit`, one locked step: it refuses unless the snapshot
   is the `ACTIVE` one, `APPLIED`, and its own timer is still waiting (exit
   20 if the rollback started or finished, 21 if the timer is gone or its
   deadline passed, 22 for an incomplete snapshot, 27 for another
   transaction, 28 if the apply did not finish, 23 if the commit is durable but
   the timer is still active). A repeated commit of an already committed
   snapshot can succeed immediately. If the rollback service is already busy or started (the timer had
   dispatched it), it refuses with exit 20: an already-dispatched rollback
   wins. Otherwise it writes `COMMITTED` durably first and only then stops
   the timer and clears `ACTIVE`, so the timer is never cancelled before the
   commit is on disk, and a timer or boot rollback that finds `COMMITTED` (or
   a snapshot that is no longer `ACTIVE`) does nothing. If it refuses the
   play fails, because the login may have been served by the
   restored configuration.

A rollback never runs without the lock: if the apply run is still inside its
change when the timer fires, the rollback waits for it and then restores. The
apply stops at the next pending check after 120 s and the listed external commands of
the script (`systemctl`, `sshd`, `ss`, `sync` and so on) are killed after their
timeout (60 s for `systemctl`), so the lock is normally released in bounded
time (see [Known limitations](#known-limitations)). If the lock is still not free after 3 x 300 s while the transaction is
`ACTIVE`, the rollback exits 26 (the unit shows as failed) and the boot unit or
a manual `sshb-rollback` still restores the snapshot. If the host reboots before the commit, `sshb-rollback-boot.service`
restores the snapshot at boot (journal: `journalctl -u sshb-rollback-boot.service`).

If any step between arming and committing fails, the timer fires
`/usr/local/sbin/sshb-rollback` on the host. The script restores the
snapshot it was armed with, even if a later run has since moved `LATEST`.
In order, it:

- when a fail2ban state was recorded in the snapshot, puts the fail2ban jail
  (`/etc/fail2ban/jail.d/steadyharden.local`) back from it, or removes it if it
  did not exist before; unbans, best effort, the addresses banned since the
  snapshot when the ban record is complete (other earlier bans stay, and so do
  all bans of a jail whose list could not be read at snapshot time, and this
  works even without a known controller address), and the controller's own
  address in every jail when it is known and banned, even if it was banned
  before the run; then restores fail2ban's previous state
  (restarted if it was running, stopped if not, and disabled if it was not
  enabled). A fail2ban the run had just installed was recorded as not
  running and not enabled, so it is stopped and disabled again. This step is
  best effort and runs as a separate process that gets SIGTERM after 150 s and SIGKILL up to
  five seconds later, so a stuck fail2ban cannot stop the sshd restore from
  happening (it can delay it by that time);
- stages the snapshot's `sshd_config` and `sshd_config.d` next to the live
  files and, on the RedHat family, relabels them with `restorecon`. When
  SELinux is Enforcing, `restorecon` must succeed before any live file is
  touched; otherwise the script stops without restarting sshd. When SELinux
  is Permissive, a `restorecon` failure only logs a warning. On Debian and
  Ubuntu it recreates `/run/sshd`;
- re-checks the staged configuration with `sshd -t` and does not touch the
  live files or restart sshd if it fails; then swaps it in with `mv -T`,
  which puts the role's `00-steadyharden.conf` drop-in and the `Include`
  line back as they were in the snapshot. An artifact absent from the snapshot
  is absent after rollback; one present in the snapshot is restored as it was;
- if the run had switched `ssh.socket` to `ssh.service`, reverts that
  switch (restores the socket drop-ins and links, reloads systemd, stops and
  disables `ssh.service`, enables and starts `ssh.socket`, and checks it is
  active; if that fails (the fallback can itself fail) it stops and disables the socket, removes the link
  that pulls it in, then enables and starts `ssh.service` and checks the
  listener on the SSH port is sshd, so a listener remains). The restore is
  resumable: the new tree is built in `/etc/ssh/.sshb-restore`, the live copy
  is kept in its `trash/` directory, and a crash or power loss at any point of the restore
  (even with the live drop-in directory already moved away; if installing the
  restored directory fails in the same run, the previous one is put back) is picked up by the
  next run (timer, boot unit or by hand). Nothing is deleted until the
  restored configuration is live and passes `sshd -t`; the scratch copies are
  then removed before the listener check, and the original snapshot stays.
  Otherwise it restarts
  the ssh service, then waits for a listener on the SSH port that answers with
  an SSH banner (a banner check, not a full SSH handshake). `ROLLBACK_DONE` is
  written atomically, only after that check; if the check or the write
  fails the rollback is `ROLLBACK_FAILED` and the retained configuration stays.

Give the rollback timer (180 seconds by default) time to fire, then log in
again; lock waits, fail2ban cleanup and listener checks can add time before
SSH returns. The host should then be back on its previous configuration; if
not, check the journal and the markers below. The script writes to the journal:
`journalctl -u sshb-rollback.service`. Markers in the snapshot directory
record what happened: `COMPLETE`, `COMMITTED`, `ROLLBACK_STARTED`, then
`ROLLBACK_DONE` or `ROLLBACK_FAILED`.

### Unfinished transactions

Before it changes anything, the role reads `sshb-rollback --status` and
refuses to continue (changing nothing and touching no timer) unless the state
is `none` or `rolled-back`:

| State | Meaning | What to do |
|---|---|---|
| `none` | No transaction in flight. | The run continues. |
| `pending` | The rollback timer is armed. | Wait for it to fire and finish, then run the role again. |
| `running` | The transaction lock is busy or the rollback service is busy. | Wait for it to finish. |
| `rolled-back` | A rollback completed: the SSH files and sshd are restored. fail2ban recovery is best effort; a failure there is logged and does not change this status. | The run continues. A rerun may find the host already converged and skip a new transaction. |
| `rollback-failed` | A rollback started and did not finish; the host may be half restored. | Read the journal and repair by hand, or run the script again with the snapshot named in `ACTIVE`. |
| `unresolved` | A transaction is recorded but no timer is armed (for example a reboot lost the transient timer and the boot unit did not run or failed). | Restore with `sshb-rollback <snapshot>`, then run the role again. |

A `sshb-rollback.service` that is in the failed state also blocks the run
(unless the record says the rollback completed): read the journal, repair,
then `systemctl reset-failed sshb-rollback.service`.

### Manual rollback and script modes

The installed script is `/usr/local/sbin/sshb-rollback`. To restore by hand,
run it with no argument (it uses the snapshot `LATEST` points at) or with a
snapshot directory directly below `/var/backups/steadyharden/ssh/`:

```bash
sudo /usr/local/sbin/sshb-rollback
sudo /usr/local/sbin/sshb-rollback /var/backups/steadyharden/ssh/<snapshot>
```

A snapshot without a `COMPLETE` marker is refused. The role itself uses
these modes, all under one lock:

| Mode | Purpose |
|---|---|
| `--apply --seconds N --stage DIR [--socket] [--fail2ban]` | The whole host-side change in one locked run (see above); prints `SNAPSHOT=<dir>`. Exits 29 for a bad or incomplete stage directory or a staged candidate that fails `sshd -t`. |
| `--begin --seconds N [--socket] [--fail2ban]` | Snapshot, arm the timer, move `LATEST` only (no publish); prints `SNAPSHOT=<dir>`. Used by the Proxmox test harness, not by the role. |
| `--check SNAPSHOT` | Exit 0 only while SNAPSHOT is the `ACTIVE` transaction and still pending with its own timer. |
| `--commit SNAPSHOT` | Record `COMMITTED` durably, then stop the timer; refuses (exit 20, 21, 22, 27 or 28) unless the transaction is `ACTIVE`, applied and still pending (exit 20 if the rollback was already dispatched). Exit 23: committed, but the timer is still active. An already committed snapshot can succeed again immediately. |
| `--boot` | Roll back an uncommitted `ACTIVE` snapshot (run by `sshb-rollback-boot.service` at boot). |
| `--status` | Print `none`, `pending`, `running`, `rolled-back`, `rollback-failed` or `unresolved`. |
| `[--timer] [SNAPSHOT]` | Roll back (what the timer runs). |

If you hit a problem, please open a GitHub issue with the failure output
(see Support below).

## Known limitations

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
- Concurrent runs against the same host are unsupported.
- Non-SSH file backups (`<file>.<pid>.<date>@<time>~`, `*.removed~`) are not
  restored by `sshb-rollback` and are never pruned. This includes the backups
  of the rollback script and the boot unit, which are written before the SSH
  snapshot, and the archived auto-reboot units (`<unit>.<epoch>.<random>.removed~`;
  each name is unique and an existing archive is never overwritten).
- If staging fails before validation (for example, the backup filesystem is
  full), the role can report that sshd rejected the candidate even though
  validation never ran.
- On a fresh host, check mode can fail when a template needs a directory that
  an earlier task only previewed creating.
- Unusual layouts are refused in preflight, before any SSH change: a symlinked
  `sshd_config`, `sshd_config.d` directory or
  `sshd_config.d/00-steadyharden.conf`, and an `Include` directive inside a
  `Match` block in the main `sshd_config` (a scoped Include). The role does
  not rewrite or preserve them. Replace the link with a regular file or
  directory, or move the `Include` above the first `Match`, then run again.
- The scoped-Include check reads only the main `sshd_config`, not included
  files.
- The admin-access check evaluates the candidate configuration for the
  controller's source address (`sshd -T` with a connection spec). It does not
  prove the login path; the later fresh-connection check does. Test other
  admin login paths separately.
- If rollback fails, its error output can include recent SSH service journal
  lines, which may contain site details.
- When a staged configuration is rejected, the role reports only the
  `sshd -t` exit code and does not keep the rejected candidate; running
  `sshd -t` afterwards checks the live configuration.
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
- The 120 s apply budget is enforced at the pending checks. Listener and
  banner polling stops once the budget is used up, but one final attempt can
  still run after it, so the check can take a little longer than the budget;
  plain file operations are not time-limited.
- A `sshb_backup_root` whose canonical target contains whitespace is
  unsupported. Preflight runs `realpath -m -- <root>` (the root need not exist
  yet) and fails unless the output splits into exactly one whitespace-separated
  word; it checks only that canonical path string, before any change.

## Want the whole baseline?

This role is the SSH piece of the SteadyHarden baseline. The full baseline
kit adds access policy (PAM, faillock), firewall, kernel sysctls,
AppArmor/SELinux, auditd, integrity logging, and an evidence report:
<https://steadyharden.com/baseline>

## Support

GitHub issues: <https://github.com/steadyharden/ansible-role-ssh-baseline/issues>

## License

[MIT](LICENSE). Copyright (c) 2026 Mackie Family Co. LLC.
SteadyHarden is a trade name of Mackie Family Co. LLC.
