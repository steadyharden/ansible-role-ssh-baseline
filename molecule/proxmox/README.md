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

## Rollback scenario (`molecule/proxmox-rollback`)

Same platform setup as this scenario (create.yml/destroy.yml are symlinks
here; same env vars and VMID guard), but the sequence drops `idempotence`
because the converge is meant to fail internally. It proves the dead man's
switch end to end (the helper task files are in `molecule/proxmox-rollback/tasks/`):

1. **Converge** (all hosts in parallel): a good baseline, then two
   applies:
   - *Negative case:* an `AllowUsers` that excludes the admin user. The
     role's admin-access check must refuse it before arming anything. The
     scenario asserts the failing task is "Assert the staged configuration
     does not lock out any admin user" and that nothing changed (same
     `LATEST`/`ACTIVE`, same snapshot count, same file hashes, no timer, no
     staging directory).
   - *Real lockout:* `AuthorizedKeysFile /nonexistent-sshb-test/%u`. The
     admin-access check does not look at where sshd finds keys, so it passes;
     sshd then finds no key for anyone, refuses the controller, and the role's
     fresh-login proof fails with the timer armed. The rescue only accepts a
     failure of the task "Wait for a brand-new SSH login to work". (This used
     to be `AllowUsers <admin>@203.0.113.77`; the check now matches
     `user@host` against the controller's source address and refuses that
     before arming, so it can no longer be the armed-lockout case.)
2. **Cycle 1 verify** (~200 s): the timer fired; fresh key login works;
   the snapshot has `COMPLETE`, `ROLLBACK_DONE`, no `COMMITTED`; status is
   `rolled-back`; the drop-in matches that snapshot; exactly one `sshd`
   owns the port.
3. **Re-run allowed:** with status `rolled-back` the role runs again
   (the timer guard allows it) and finds the host already converged.
4. **Cycle 2, interrupted run:** a real `sshb-rollback --begin` (so
   `COMPLETE`, `ACTIVE`, `LATEST` and the timer exist), then:
   a role run is refused by the timer guard while the transaction is
   pending (state `pending`, nothing touched); then a drop-in with
   `ListenAddress 203.0.113.1` (logged by a debug line) is written and sshd
   is restarted into a dead listener with no disarm. After ~200 s the same
   restore proof runs against that snapshot.
5. **Case A, fail2ban ban recovery:** the role runs with an ignore list that
   does not cover the controller and a unique `bantime` of 777, and sets the
   test-only role variable `sshb_test_pre_proof_command`. The role runs that
   helper (`sshb-test-ban`) synchronously while the timer is armed, after
   fail2ban loaded the new jail and before its fresh-login proof; the helper
   refuses unless the 777 jail is loaded and the transaction is pending, then
   bans the controller. No polling, so the ban cannot land after the proof.
   The proof fails. After
   ~200 s: the rollback restored the jail (diff against the snapshot's
   `fail2ban/steadyharden.local`), unbanned all, fail2ban is active and
   enabled, the controller is not banned and is back in `ignoreip`, and a
   fresh login works. The ban expires after 777 s on its own, so the VM
   cannot stay locked out.
6. **Case B, failure mid socket switch (Ubuntu 24.04/26.04 only; other
   platforms print a skip message):** the test puts the host back on
   `ssh.socket`, then installs a test drop-in whose `ExecStartPre` fails
   `ssh.service` only while `ssh.socket` is disabled (the role's standalone
   start). The socket switch fails inside the locked `sshb-rollback --apply`
   run, after the socket was stopped and disabled; the role's task "Apply the
   change under the rollback lock and the armed dead man's switch" fails with
   exit 1 and "switching ssh.socket failed" on stderr (the test asserts all
   three). After ~200 s: `ssh.socket` is active and enabled again,
   `ssh.service` is not enabled, `socket-switched` was in the snapshot,
   `ROLLBACK_DONE`, one fresh login works. The injection also expires after
   170 s, an independent timer (`sshb-test-heal`, 330 s) removes it, and the
   test removes it again in an `always` block.

7. **Case C, reboot with an uncommitted ACTIVE snapshot (all nine hosts; runs
   last, after the completed rollbacks above, so the host starts clean).** A
   real `sshb-rollback --begin --seconds 180` creates an `ACTIVE` snapshot with
   its transient timer; an invalid directive is written into the drop-in
   (without validation) so sshd, and on Ubuntu every socket-activated sshd,
   cannot start; the guest is rebooted a few seconds later. The transient
   timer is lost, so only `sshb-rollback-boot.service` can restore SSH. There
   is no extra 180 s pause: the reboot replaces a timer wait. Expected
   asserts: a new boot id; `sshb-rollback.timer` inactive and no
   `sshb-rollback.service` run in this boot; the boot unit exited less than
   170 s after boot; its journal (`journalctl -u sshb-rollback-boot.service`)
   says `boot: <snapshot> is an uncommitted transaction`, `restoring the sshd
   configuration from <snapshot>` and `rollback complete`; the snapshot has
   `ROLLBACK_DONE` and no `COMMITTED`; status `rolled-back`; `diff -r` of
   `sshd_config.d` and `diff` of `sshd_config` against the snapshot are
   empty; a fresh key login from the controller works; exactly one process
   owns port 22; `nftables.service` is still not enabled. The host stays
   healthy for any later case. The only risk this case adds on Ubuntu is that
   the rollback restarts `ssh.service` while `ssh.socket` is active (see
   residual risks in the change summary); first run: ask for the Ubuntu
   output.

Every role include in this scenario passes the same `sshb_fail2ban_ignoreip`
(loopback plus the controller address read from `SSH_CONNECTION`), except
case A, which removes the controller exemption on purpose. Expected total:
about 28 minutes for nine hosts in parallel (four ~200 s waits, one reboot
of about two minutes, plus the baseline converge and VM create/destroy);
keep it well under 40.

**Summary requirement.** The job that records a run must state which tree was
tested, so an audit can match it to a commit: `git rev-parse HEAD`, the output
of `git status --short`, and a hash of the dirty tree,
`git ls-files -m -o --exclude-standard | sort | xargs shasum | shasum`. The
last play of `molecule/proxmox-rollback/verify.yml` prints these three values
(`HEAD`, `STATUS`, `DIRTY_TREE_HASH`); copy them into the summary.

Run one platform the same way:

```bash
molecule test -s proxmox-rollback --platform-name u2404
```

This scenario needs Proxmox, so CI does not run it (the CI workflow covers
Docker only); it stays a local/owner-run proof.

## EL first-boot upgrade skew

On Rocky/Alma/Amazon Linux the template's cloud-init `package_upgrade` can fail
with `cannot install the best update candidate` / `nothing provides` when the
mirror serves mismatched AppStream and BaseOS packages. `create.yml` then
retries `sudo dnf -y upgrade --nobest` (and `--skip-broken` if that is not
enough), prints the skipped packages, and carries on; cloud-init may stay at
`status: error`. Recovery is gated on the VM's combined cloud-init status and
log output matching all of: an EL/dnf platform (Rocky, Alma, Amazon Linux), a
`package_upgrade` / `dnf upgrade` trace, and a `cannot install the best update
candidate` / `nothing provides` / `best update candidate` message. A VM whose
output does not match all three fails create. Both `done` and `degraded done`
are accepted cloud-init completion statuses on every platform; the skew check
above applies only on the error path (a VM whose status is not `done` or
`degraded done`), where a Debian/Ubuntu VM can never match it. A VM that does match is treated as the known skew even if
the output also holds an unrelated cloud-init error: that error does not fail
create by itself, and create passes if the `dnf` retry succeeds. Only a
failing retry fails create.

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
