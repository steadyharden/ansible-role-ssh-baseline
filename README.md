# SteadyHarden SSH Baseline

`steadyharden.ssh_baseline` — an Ansible role that applies a safe,
lockout-proof SSH baseline (sshd hardening, fail2ban, security-only
automatic updates) to Ubuntu, Debian, and Enterprise Linux 9 servers.

**Status:** scaffold only. The role implementation is in progress; the
full README lands with v0.1.0.

## Layout

- `defaults/`, `vars/`, `tasks/`, `handlers/`, `templates/`, `meta/` — the role
- `molecule/` — Molecule scenarios (`default` is Docker; the `proxmox*`
  scenarios run on the owner's own lab only)
- `examples/` — example playbook and inventory

## Support

GitHub issues: <https://github.com/steadyharden/ansible-role-ssh-baseline>

## License

[MIT](LICENSE). Copyright (c) 2026 Mackie Family Co. LLC.
SteadyHarden is a trade name of Mackie Family Co. LLC.
