# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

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
