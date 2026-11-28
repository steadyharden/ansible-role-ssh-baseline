# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Ubuntu socket switch race: stopping `ssh.socket` first made systemd
  deactivate `ssh.service` without reaping the socket-triggered sshd
  (journal: "Found left-over process … remains running after unit
  stopped"); the orphaned listener then held port 22 and the handler
  restart died with "Address already in use". `socket.yml` now stops the
  service BEFORE the socket (an explicit stop signals the main process
  correctly, journal: "Received signal 15; terminating"), starts a clean
  standalone unit, and if an orphaned listener still holds the port, kills
  it by pid (session processes do not hold the listening socket),
  recreates `/run/sshd` (systemd's RuntimeDirectory cleanup can have
  removed it, which breaks every later `sshd -t`), and retries the start
  once. Captured in the journal on Ubuntu 24.04 (task A9); no safeguard
  was weakened.
- `sshb_extra_options` rendered a broken drop-in: the Jinja for-loop tag
  stripped the newline after `AllowAgentForwarding`, so the first extra
  option was concatenated onto it (for example `AllowAgentForwarding
  noListenAddress 203.0.113.1`), and `sshd -t` correctly rejected the
  file. Any use of `sshb_extra_options` hit this; found by the A9
  lockout-rollback proof.
- `sshb_auto_reboot` on the RedHat family now installs the package that
  provides `needs-restarting`, which none of the supported images ship by
  default: `yum-utils` on Rocky/Alma 9 and 10, `dnf-utils` on Amazon Linux
  2023 (both from the distro's stock repos; verified with `dnf provides` on
  the rockylinux9, rockylinux10, almalinux10, and amazonlinux:2023 images).
  The install runs only when the opt-in is on, so the default path still adds
  no package. Molecule verifies the provider stays absent on the default
  converge and is present (with the auto-reboot timer enabled) after a
  converge with `sshb_auto_reboot: true` on the RedHat family.

### Added

- Proxmox VM Molecule scenario (`molecule/proxmox`, build-plan task A9):
  real VMs cloned from the lab templates as linked clones (VMIDs guarded to
  SHB_TEST_VMID_MIN to SHB_TEST_VMID_MAX, static IPs from the lab block) and converged over real SSH.
  The verify step proves a fresh key login works from the controller, that
  a password-only login is refused, and that the login still works after a
  reboot; on Ubuntu it also asserts exactly one listener process owns the
  SSH port after the socket switch. Lab-specific values (API auth, node,
  template VMIDs, static IP block, pool) come only from environment
  variables documented in `molecule/proxmox/README.md`; nothing lab
  specific is committed.
- Amazon Linux 2023 support: the OS assert accepts `Amazon` with major
  version `2023`, and the Galaxy metadata lists the Amazon platform
  (`all`, because Galaxy's platform list has no 2023 entry; the assert
  enforces the real scope). AL2023 reports `os_family: RedHat` and ships
  dnf 4.14, so dnf-automatic keeps the EL package name,
  `/etc/dnf/automatic.conf`, and `dnf-automatic.timer`. Its stock
  amazonlinux repository carries fail2ban 1.1.0 and fail2ban-systemd, so
  the EPEL install is skipped there and no third-party repo is added.
  AL2023 has no crypto-policies; the role still never writes Ciphers/MACs
  on the RedHat family. OpenSSH is 9.9p1 with the same layout as EL 10.
  A new `molecule/amazonlinux2023` scenario builds a local image from the
  official `amazonlinux:2023` base (which ships neither systemd nor sudo;
  Dockerfile.j2 adds both) and reuses the default scenario's playbooks.
  The CI Molecule matrix grows to 8 images.
- EL 10 support (Rocky Linux 10 and AlmaLinux 10 only; EL 10 support work):
  the OS assert and the Galaxy metadata now accept EL 10, and the CI
  Molecule matrix gains `rockylinux10` and `almalinux10`. Rocky 10 uses
  `geerlingguy/docker-rockylinux10-ansible` like the rest of the matrix;
  AlmaLinux 10 has no geerlingguy build, so a new `molecule/almalinux10`
  scenario builds a local image from the official `almalinux:10` base
  (adding sudo, which the shared playbooks' `become` needs and the minimal
  base image lacks), boots systemd as the container command, and reuses the
  default scenario's playbooks via `import_playbook`. Verified on the 10.3
  container images: EL 10 still ships DNF 4, so dnf-automatic keeps the
  EL 9 package name, `/etc/dnf/automatic.conf`, and `dnf-automatic.timer`;
  EPEL 10 carries fail2ban 1.1.0 and installs without CRB; OpenSSH is
  9.9p1 (sshd-session split, 0600 host keys), which changes nothing for
  the role — it never writes Ciphers/MACs on the RedHat family
  (crypto-policies owns them) and never touches host key modes. Note for
  x86_64 testers: official EL 10 images require an x86-64-v3 CPU; the
  images are multi-arch, so arm64 hosts run the native arm64 variant.

## [0.1.0] - 2026-11-28

First tagged release.

### Added

- README for v0.1.0 (task A12): why another SSH role, safety features,
  quick start (install from GitHub at `v0.1.0`, `--check --diff` first,
  keep a second SSH session open), the full variables table generated from
  `defaults/main.yml`, a "Tested on" table listing confirmed results only,
  recovery instructions, and support and license sections. The CI and
  Galaxy badges are left as a comment until the repository is public and CI
  has run.
- GitHub Actions CI workflow (task A11): a lint job, a 5-image Molecule
  Docker matrix, and a Galaxy import job on `v*` tags. No Proxmox jobs and
  no self-hosted runner on this public repository.
- Repository scaffold: role directory layout, lint configuration
  (`.yamllint`, `.ansible-lint`), placeholder task and template files,
  Molecule scenario placeholders, and examples.
- Role task flow (task A3): `tasks/main.yml` include order (assert,
  preflight, packages, backup, socket, sshd, apply, fail2ban, per-family
  updates, fact) plus assertions for supported OS and non-empty
  `sshb_admin_users`, preflight checks (admin users exist with a non-empty
  `authorized_keys`, optional `sshb_allow_groups` membership, `sshd -t`,
  drop-in `Include` line, `ssh.socket` state), package installation, and an
  idempotent timestamped backup of the sshd configuration with a `LATEST`
  pointer under `sshb_backup_root`.
- New default `sshb_backup_root` (`/var/backups/steadyharden/ssh`).
- Socket activation handling and sshd drop-in (task A4):
  `tasks/socket.yml` switches Ubuntu 24.04+ from `ssh.socket` activation to
  `ssh.service` (disable and stop the socket, remove leftover socket drop-ins
  and links, enable and start the service, wait for the port, one retry on
  "Address already in use") before any sshd config change, only when
  `sshb_socket_activation: disable`. `tasks/sshd.yml` templates
  `/etc/ssh/sshd_config.d/00-steadyharden.conf`, validates the full
  configuration with `sshd -t` in a block/rescue, and restores the `LATEST`
  backup on failure. New template `00-steadyharden.conf.j2` renders the role
  settings, `sshb_extra_options` as `Key value` lines, and explicit
  cipher/MAC lists for `sshb_crypto: modern` on Debian/Ubuntu only (never on
  the RedHat family).
- Dead man's switch and handlers (task A5): `tasks/apply.yml` arms a
  `systemd-run` rollback timer for `sshb_rollback_seconds`, flushes the
  pending ssh restart, and disarms only after a brand-new SSH login succeeds
  (`meta: reset_connection` plus `wait_for_connection`). The switch is
  armed only when the sshd drop-in or the socket-activation state changed,
  so an unchanged run stays at `changed=0`. New template
  `sshb-rollback.sh.j2` restores the `LATEST` backup, re-validates with
  `sshd -t`, and restarts the per-distro service (`ssh`/`sshd`), refusing
  to restart into a configuration that fails validation. New handlers:
  `restart ssh`, `restart fail2ban`, and `daemon-reload`.
- fail2ban, automatic updates, and local fact (task A6): new
  `tasks/fail2ban.yml` writes `/etc/fail2ban/jail.d/steadyharden.local`
  (new template, systemd journal backend) and enables the service,
  installing `epel-release` and the fail2ban packages on the RedHat family;
  `tasks/updates_debian.yml` writes `/etc/apt/apt.conf.d/20auto-upgrades`
  and `52steadyharden-unattended-upgrades` (new templates) with `#clear`
  directives so APT origin lists do not add up across files, security-only
  origins, and `Automatic-Reboot`/`Automatic-Reboot-Time`;
  `tasks/updates_redhat.yml` writes `/etc/dnf/automatic.conf` (new
  template; security upgrades applied), a dnf-automatic timer drop-in, and,
  when `sshb_auto_reboot` is on, an auto-reboot service and timer running
  `needs-restarting -r || systemctl reboot` at `sshb_auto_reboot_time`;
  `tasks/fact.yml` writes `/etc/ansible/facts.d/steadyharden_ssh.fact` with
  the role version, a settings hash, and a date that changes only when the
  settings hash does, keeping the fact idempotent. Every managed file
  carries the "Managed by steadyharden.ssh_baseline" header (as a
  `managed_by` key in the JSON fact). `tasks/main.yml` now ends with a
  handler flush.
- Docker Molecule scenario (task A7): `molecule/default` converges the role
  on a privileged systemd container (`geerlingguy/docker-
  ${MOLECULE_DISTRO:-ubuntu2404}-ansible`, ready for the A8 matrix over
  ubuntu2404, ubuntu2604, debian12, debian13 and rockylinux9) with
  `sshb_admin_users: [molecule]` and `sshb_socket_activation: keep`.
  `prepare.yml` creates the admin user with a throwaway test-only key
  generated inside the container. `verify.yml` checks the effective `sshd -T`
  settings, the fail2ban sshd jail, security-only update origins, and the
  backup/rollback/fact artifacts; the fresh-login and socket-switch proofs
  stay in the Proxmox scenarios (A9/A10) and are marked skipped there with a
  comment. A new `side_effect.yml` runs as the scenario's `side_effect` step
  before the converge and proves the three refusal messages: empty
  `sshb_admin_users`, an admin user without a key, and an unsupported OS
  (simulated by overriding the distribution facts).

### Fixed

- Create `/etc/systemd/system/dnf-automatic.timer.d` before writing the
  dnf-automatic timer drop-in (task A8): EL 9 ships no packaged drop-in
  there and the template module does not create parent directories, so the
  RedHat updates path failed on a fresh Rocky 9 with "Destination directory
  /etc/systemd/system/dnf-automatic.timer.d does not exist". The rockylinux9
  matrix run now converges with idempotence changed=0.

- Ensure `/etc/ansible/facts.d` exists before writing the
  `steadyharden_ssh` local fact (task A7): package-managed Ansible creates
  it, but a minimal host (for example a fresh container) may not have it,
  and the fact write failed there with "Destination directory
  /etc/ansible/facts.d does not exist".

- Arm the dead man's switch before the socket switch (task A5-fix): the
  rollback timer is now armed in `tasks/socket.yml` before
  `ssh.socket` is stopped, and the socket files it removes (socket drop-ins
  and the `ssh.service.requires/ssh.socket` link) are backed up first into
  a `socket/` subfolder of the current backup directory with a
  `socket-switched` marker. `sshb-rollback` reads that marker and reverts
  the switch (restore drop-ins, `daemon-reload`, stop and disable
  `ssh.service`, enable and start `ssh.socket`, verify it is active) instead
  of doing a plain restart, so a host that loses SSH during the switch
  self-restores its socket activation. The script install moved to
  `tasks/main.yml` so it precedes both arming sites, and a
  `sshb_rollback_armed` fact guarantees the timer is armed at most once per
  run.

- Read gathered facts through `ansible_facts[...]` instead of injected
  top-level `ansible_*` variables (follow-up to task A8): ansible-core
  deprecates INJECT_FACTS_AS_VARS, and the top-level form printed a
  deprecation warning on every run. Covers `os_family`, `distribution`,
  `distribution_version`, `distribution_major_version` and `date_time` in
  the role tasks, the sshd drop-in template, and the Docker scenario; no
  behavior change. The unsupported-OS negative test now overrides the
  distribution keys inside `ansible_facts` so the simulation still reaches
  the role's assert.
