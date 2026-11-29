# Molecule Proxmox scenario (build-plan task A9)

Runs the role on real Proxmox VMs (linked clones of the lab templates) and
proves a fresh key login over the network, that password login is refused,
and that the login still works after a reboot.

## Prerequisites

- The `molecule` venv (`~/venvs/molecule`) with `ansible-core`, `molecule`,
  `molecule-plugins` and the `community.proxmox` collection.
- The throwaway key pair `~/.ssh/molecule_pve` / `~/.ssh/molecule_pve.pub`
  used for the cloud-init user `molecule` on the test VMs.
- Environment variables from three untracked files (never commit them, never
  print their values):
  - `~/.config/steadyharden/proxmox.env` — `PROXMOX_HOST`, `PROXMOX_USER`,
    `PROXMOX_TOKEN_ID`, `PROXMOX_TOKEN_SECRET` (API auth), `PROXMOX_NODE`
    (node name), `PROXMOX_STORAGE` (template storage; linked clones share
    it, so it is not passed to the clone), `PROXMOX_BRIDGE` (the bridge the
    templates' NICs attach to; the clones inherit it), and
    `PROXMOX_VALIDATE_CERTS` (default `true`; the lab sets it to `false`
    while the API serves a self-signed cert).
  - `~/.config/steadyharden/lab.env` — `SHB_TEST_NET` (first three octets),
    `SHB_TEST_GW`, `SHB_TEST_FIRST`, `SHB_TEST_LAST` (the static test block,
    at most 10 addresses). `SHB_TEST_PREFIX` is optional and defaults to
    `24`.
  - `~/.config/steadyharden/lab-templates.env` — one template VMID per
    platform: `SHB_TEST_TEMPLATE_U2404`, `SHB_TEST_TEMPLATE_U2604`,
    `SHB_TEST_TEMPLATE_D12`, `SHB_TEST_TEMPLATE_D13`,
    `SHB_TEST_TEMPLATE_ROCKY9`, `SHB_TEST_TEMPLATE_ALMA9`,
    `SHB_TEST_TEMPLATE_ALMA10`, `SHB_TEST_TEMPLATE_ROCKY10`,
    `SHB_TEST_TEMPLATE_AL2023`; plus `SHB_TEST_POOL` (target pool for the
    clones, default `molecule-test`).

Every variable above has a documentation-range example default in
`molecule.yml` / `create.yml` (for example `192.0.2.0/24`, `pve-node`,
`local-lvm`, `vmbr0`), so nothing lab-specific is committed. Only the
SHB_TEST_VMID_MIN to SHB_TEST_VMID_MAX clone VMID guard range is committed, as a safety guard.

## Running

```bash
source ~/venvs/molecule/bin/activate
set -a
source ~/.config/steadyharden/proxmox.env
source ~/.config/steadyharden/lab.env
source ~/.config/steadyharden/lab-templates.env
set +a

# One distro (fast loop):
molecule test -s proxmox --platform-name u2404

# All nine platforms (the node needs about 2 GB RAM free per VM; the
# clones are created with 2048 MB because the first EPEL+fail2ban dnf run
# on the EL images is OOM-killed on 1024 MB):
molecule test -s proxmox

# Clean up leftovers if a run died mid-test:
molecule destroy -s proxmox
```

Each platform's clone VMID doubles as its static IP offset: the address is
`SHB_TEST_FIRST + (vmid - SHB_TEST_VMID_MIN)`, so single-platform runs
(`--platform-name`) always get their own address. `create.yml` and
`destroy.yml` assert the VMID stays inside the SHB_TEST_VMID_MIN to SHB_TEST_VMID_MAX guard range
before touching anything.
