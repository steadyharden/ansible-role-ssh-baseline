# SteadyHarden SSH Baseline

`steadyharden.ssh_baseline` is an Ansible role that applies a safe,
lockout-proof SSH baseline to Ubuntu, Debian, Enterprise Linux 9 and 10,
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
login works.** It backs up your configuration first, validates every change
with `sshd -t`, and arms a timed self-restore before it restarts SSH. If the
fresh-login check fails, the host puts its old configuration back on its own.

## Safety features

- **Preflight checks first.** The role refuses to run on an unsupported OS,
  and every user in `sshb_admin_users` must already exist with a non-empty
  `~/.ssh/authorized_keys`. It fails with a clear message ("Add a key for
  USER first.") instead of continuing.
- **Backup before any change.** The current sshd configuration is copied to
  `/var/backups/steadyharden/ssh/<timestamp>/`, and the path is recorded in
  `/var/backups/steadyharden/ssh/LATEST`.
- **Validate before reload.** The full configuration is checked with
  `sshd -t` before any restart; on failure the backup is restored and the
  run stops with the validator's output.
- **Dead man's switch.** Before restarting SSH, the role arms a
  `systemd-run` timer (default 180 seconds, `sshb_rollback_seconds`). It
  then drops its own connection and proves a *fresh* login works before
  disarming the timer. If the fresh login fails, the host restores itself.
- **Ubuntu 24.04+ socket activation handled.** When `ssh.socket` is in use,
  the role switches to `ssh.service` (including leftover drop-ins and links)
  *before* changing any configuration — the rollback covers this switch too.
- **Distro-aware.** Service names, fail2ban backends, and update mechanisms
  are handled per OS family. On Rocky/Alma, ciphers and MACs stay with
  crypto-policies; Amazon Linux 2023 has no crypto-policies and keeps the
  stock sshd defaults. On Amazon Linux 2023, fail2ban comes from the stock
  amazonlinux repository — the role skips the EPEL step there and never
  adds third-party repos (set `sshb_fail2ban_enabled: false` to opt out of
  fail2ban entirely).
- **Idempotent.** A second run reports `changed=0`, so the role is safe to
  run from cron or CI.
- **Check-mode safe.** Run with `--check --diff` to preview every change.

## Requirements

- Ansible core 2.16 or newer on the control node.
- Supported targets: Ubuntu 24.04 and 26.04, Debian 12 and 13,
  Rocky Linux 9 and 10 / AlmaLinux 9 and 10, Amazon Linux 2023.
- Root or `become` privileges on the target.
- Each admin user already exists on the target with an SSH key in
  `~/.ssh/authorized_keys`.

## Quick start

**Keep a second SSH session open** on each target until the first run has
finished successfully.

1. Install the role from GitHub (a Galaxy import is planned; installing
   from GitHub works today). Create `requirements.yml`:

   ```yaml
   roles:
     - name: steadyharden.ssh_baseline
       src: https://github.com/steadyharden/ansible-role-ssh-baseline.git
       version: v0.1.0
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
a generic server; anything that could disrupt workloads is off by default.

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
| `sshb_allow_groups` | `[]` | Groups allowed to log in via SSH; empty means no `AllowGroups` restriction. |
| `sshb_x11_forwarding` | `false` | Allow X11 forwarding. |
| `sshb_allow_tcp_forwarding` | `no` | Allow TCP forwarding: `"no"`, `"local"`, `"remote"`, or `"yes"`. |
| `sshb_allow_agent_forwarding` | `false` | Allow SSH agent forwarding. |
| `sshb_crypto` | `distro` | Crypto policy: `"distro"` (leave to the distro/crypto-policies) or `"modern"` (explicit lists, Ubuntu/Debian only). |
| `sshb_extra_options` | `{}` | Extra sshd config options rendered as `Key value` lines. |
| `sshb_socket_activation` | `disable` | Ubuntu 24.04+ `ssh.socket` handling: `"disable"` (switch to `ssh.service`) or `"keep"`. |
| `sshb_rollback_seconds` | `180` | Seconds before the armed rollback fires if no fresh login succeeds. |
| `sshb_fail2ban_enabled` | `true` | Install and enable fail2ban with an sshd jail. |
| `sshb_fail2ban_bantime` | `1h` | Ban duration for offenders. |
| `sshb_fail2ban_findtime` | `10m` | Window in which failures count toward a ban. |
| `sshb_fail2ban_maxretry` | `5` | Failures within `findtime` that trigger a ban. |
| `sshb_fail2ban_ignoreip` | `["127.0.0.1/8", "::1"]` | IP addresses and CIDR ranges that are never banned. |
| `sshb_auto_updates_enabled` | `true` | Install and enable automatic updates. |
| `sshb_auto_updates_security_only` | `true` | Limit automatic updates to security patches only. |
| `sshb_auto_reboot` | `false` | Reboot automatically when updates require it. On the RedHat family this installs the `needs-restarting` provider (`yum-utils`, or `dnf-utils` on Amazon Linux 2023) from the distro's stock repos; installed only when this is on. |
| `sshb_auto_reboot_time` | `03:{{ ... }}` (minute spread per host) | Daily auto-reboot time; the minute is spread deterministically per host. |
| `sshb_backup_root` | `/var/backups/steadyharden/ssh` | Directory holding the timestamped sshd config backups and the `LATEST` pointer file. |

## Tested on

Results below are confirmed runs only; blank cells have not been tested yet
and make no claim.

| Distro | Docker (Molecule) | GitHub Actions CI | Real VMs (Proxmox) |
|---|---|---|---|
| Ubuntu 24.04 | ✓ | | |
| Ubuntu 26.04 | ✓ ¹ | | |
| Debian 12 | ✓ ¹ | | |
| Debian 13 | ✓ ¹ | | |
| Rocky Linux 9 | ✓ | | |
| Rocky Linux 10 | ✓ ² | | |
| AlmaLinux 10 | ✓ ² | | |
| Amazon Linux 2023 | ✓ ³ | | |

- Docker results are local `molecule test` runs: converge, idempotence
  (`changed=0`), and verify, including the refusal (negative) tests.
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
- The GitHub Actions workflow exists but has not run yet, and the Proxmox
  VM scenarios have not been run yet — those cells stay blank until
  confirmed. AlmaLinux 9 is an EL 9 target but has no confirmed run yet.

## If something goes wrong

The role is built so that a bad change restores itself:

1. Before restarting SSH, a rollback timer is armed (default 180 seconds,
   `sshb_rollback_seconds`).
2. If the fresh-login check fails, the play fails **and** the timer fires
   `/usr/local/sbin/sshb-rollback` on the host. The script restores the
   newest backup listed in `/var/backups/steadyharden/ssh/LATEST`, re-checks
   it with `sshd -t`, restarts SSH, and — if the run had switched
   `ssh.socket` to `ssh.service` — reverts that switch too.
3. Wait about three minutes, then log in again. The host should be back on
   its previous configuration.

To restore manually on the host, run the installed rollback script
directly — it restores the newest backup listed in `LATEST`, validates it
with `sshd -t` first, restarts SSH, and reverts a socket switch if the
interrupted run had made one:

```bash
sudo /usr/local/sbin/sshb-rollback
```

If you hit a problem, please open a GitHub issue with the failure output
(see Support below).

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
