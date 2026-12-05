# Molecule Proxmox scenario (build-plan task A9)

Runs the role on real Proxmox VMs (linked clones of the lab templates) and
checks a fresh key login over the network, that a key-less password attempt
does not get in, that the effective sshd settings disable passwords and root
login, and that the login still works after a reboot.

What the checks actually do (`verify.yml`):

- **Key login:** a real `ssh ... true` with `BatchMode`, run from the
  controller, before and after the reboot.
- **Password check:** this is not a real password attempt. It runs `ssh` with
  `BatchMode=yes`, public-key auth off and no password supplied, and passes on
  any nonzero exit (it cannot tell a refusal from a network error). The later
  `sshd -T` assertions (`passwordauthentication no`, `permitrootlogin no`) are
  what check the global setting.
- **Listener (Ubuntu only here):** `ss` must show exactly one process name on
  the SSH port, and it must be `sshd`.

## Prerequisites

- The `molecule` venv (`~/venvs/molecule`) with `ansible-core`, `molecule`,
  `molecule-plugins` and the `community.proxmox` collection.
- The throwaway key pair `~/.ssh/molecule_pve` / `~/.ssh/molecule_pve.pub`
  used for the cloud-init user `molecule` on the test VMs.
- Environment variables from four untracked files (never commit them, never
  print their values):
  - `~/.config/steadyharden/proxmox.env` — `PROXMOX_HOST`, `PROXMOX_USER`,
    `PROXMOX_TOKEN_ID`, `PROXMOX_TOKEN_SECRET` (API auth; required, `create`
    and `destroy` fail if one is empty), `PROXMOX_NODE` (node name), and
    `PROXMOX_VALIDATE_CERTS` (certificate verification; unset or empty means
    on, only an explicit `false`, `no`, `0` or `off` turns it off, for a lab
    API with a self-signed cert).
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
  - `~/.config/steadyharden/lab-vmids.env` — one clone VMID per platform:
    `SHB_TEST_VMID_U2404`, `SHB_TEST_VMID_U2604`, `SHB_TEST_VMID_D12`,
    `SHB_TEST_VMID_D13`, `SHB_TEST_VMID_ROCKY9`, `SHB_TEST_VMID_ALMA9`,
    `SHB_TEST_VMID_ALMA10`, `SHB_TEST_VMID_ROCKY10`, `SHB_TEST_VMID_AL2023`
    (a free block of 9 VMIDs on the node, numbered consecutively in the
    order listed here), plus the safety range `SHB_TEST_VMID_MIN` (the first
    VMID of the block) and `SHB_TEST_VMID_MAX` (the last VMID you allow the
    harness to touch; it may be higher than the ninth VMID). Every clone VMID
    must lie between them. No VMID is committed to the repository, and there
    are no defaults: `create` and `destroy` fail with a clear message if one
    is unset or not a number.

Inputs fall into three groups; nothing lab-specific is committed:

- **Required, no default:** the four API variables, one
  `SHB_TEST_TEMPLATE_<NAME>` and one `SHB_TEST_VMID_<NAME>` per platform you
  run, and `SHB_TEST_VMID_MIN` / `SHB_TEST_VMID_MAX`. `SHB_TEST_NET`,
  `SHB_TEST_GW`, `SHB_TEST_FIRST` and `SHB_TEST_LAST` fall back to
  documentation-range examples (`192.0.2`, `192.0.2.1`, `110`, `119`), which
  will not reach a real lab, so set them.
- **With a documented default:** `PROXMOX_NODE` (`pve-node`), `SHB_TEST_POOL`
  (`molecule-test`), `SHB_TEST_PREFIX` (`24`), `PROXMOX_VALIDATE_CERTS`
  (verify on).
- **Inherited, not set by the harness:** the storage and bridge come from the
  template (linked clones share its storage and keep its NIC), so
  `PROXMOX_STORAGE` and `PROXMOX_BRIDGE` are not read by `create.yml`. The
  clone VMIDs and their guard range come from the `SHB_TEST_VMID_*` variables
  above; `molecule.yml` only references them.

### VM ownership

Ownership is best effort and assumes a dedicated test pool: the operator has
exclusive use of the configured VMIDs and addresses. The harness checks the
tag and pool below; it does not defend against another actor changing VMs in
the range during a run.

- `create.yml` looks up every clone VMID first and **fails if it is already in
  use** (including a leftover tagged VM; run `molecule destroy -s proxmox`
  first). Nothing is created or changed in that case.
- Each clone gets the tag `shb_molecule` and is checked to be in the
  `SHB_TEST_POOL` pool before it is started.
- `destroy.yml` stops and removes only VMs that carry that tag **and** sit in
  that pool. A VM that exists in the VMID range without them is reported and
  left alone. A clone that failed between the clone and the tagging step is
  untagged and is therefore not removed automatically; remove it by hand.

## Rollback scenario (`molecule/proxmox-rollback`)

Same platform setup as this scenario (create.yml/destroy.yml are symlinks
here; same env vars and VMID guard), but the sequence drops `idempotence`
because the converge is meant to fail internally. It proves the dead man's
switch end to end (the helper task files are in `molecule/proxmox-rollback/tasks/`):

1. **Converge** (Ansible's default forks, 5, so up to five hosts run a task at a
   time; raising forks is not supported for `proxmox-rollback`, because the case A
   controller-ban step races its own session under full parallelism): a good baseline, then two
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
   `rolled-back`; the drop-in matches that snapshot; the listener check
   passes. That shared proof allows only the process names the case lists
   (default: just `sshd`; Case C also allows systemd PID 1 while `ssh.socket`
   is active).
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
   `fail2ban/steadyharden.local`), the rollback removed the controller ban and
   preserved the pre-existing test ban (203.0.113.77), fail2ban is active and
   enabled, the controller is not banned and is back in `ignoreip`, and a
   fresh login works. The ban expires after 777 s on its own, so the VM
   cannot stay locked out.
   The role's own `wait_for_connection` (60 s) can last far longer while the
   ban is active (hung attempts) and only pass after the timer fired; the role
   then refuses the late commit (`NOT committed`, exit 20, rolled-back). That
   is accepted (known harness timing, the timer is the safety net), so the
   apply may fail in the fresh-login proof or in the refused commit. The ban
   is proven independently: a controller-side probe loop (a fresh login every
   5 s, log `/tmp/a10-r39-caseA-probe-<platform>.log`) must show at least one
   failed probe between ban+2 s and the rollback, no success between ban+2 s
   and rollback-2 s, and a success after the rollback. Not yet run on Proxmox.
   The apply play does not assert on the failure; its rescue only records the
   failed task, message and timing. The verify play then writes a redacted
   evidence file on the controller, `/tmp/a10-r39-caseA-<platform>.txt` (mode
   0600; ban helper journal, rollback and fail2ban event journals, timer state,
   accepted logins, nft table names and a count, whether the controller is in
   `ignoreip`; the controller address is `<controller>`, other IPv4 addresses
   `<ip>`). Only after that do the deferred assertions run (the failing task
   was the fresh-login proof; the apply did not commit), so a failing host
   still leaves evidence.
6. **Case B, failure mid socket switch (needs Ubuntu 24.04+ and an available
   `ssh.socket` unit; other hosts print a skip message):** the test puts the host back on
   `ssh.socket`, then installs a test drop-in whose `ExecStartPre` fails
   `ssh.service` only while `ssh.socket` is disabled (the role's standalone
   start). The socket switch fails inside the locked `sshb-rollback --apply`
   run, after the socket was stopped and disabled; the role's task "Apply the
   change under the rollback lock and the armed dead man's switch" fails with
   exit 1 and "switching ssh.socket failed" on stderr (the test asserts all
   three). After ~200 s: `ssh.socket` is active and enabled again,
   `ssh.service` is not enabled, `socket-switched` was in the snapshot,
   `ROLLBACK_DONE`, one fresh login works. A site-made extra enablement link
   (`/etc/systemd/system/sshb-test.target.wants/ssh.socket`) created before the
   apply is back after the rollback and the snapshot has `socket-enablement.txt`
   (new assertion, not yet run on Proxmox; removed again at the end). The injection also expires after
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
   empty; a fresh key login from the controller works; the listener check
   passes (one `sshd`, plus systemd PID 1 only while `ssh.socket` is active);
   `nftables.service` is still not enabled. The host stays healthy for any
   later case. On Ubuntu the rollback restarts `ssh.service` while
   `ssh.socket` may be active, which is why systemd PID 1 is tolerated.

Every role include in this scenario passes the same `sshb_fail2ban_ignoreip`
(loopback plus the controller address read from `SSH_CONNECTION`), except
case A, which removes the controller exemption on purpose. Expected total:
about 35 minutes for nine hosts (four ~200 s waits, one reboot
of about two minutes, plus the baseline converge and VM create/destroy);
keep it under 40.

**Summary requirement.** The job that records a run must state which tree was
tested, so an audit can match it to a commit. The last play of
`molecule/proxmox-rollback/verify.yml` prints one debug message with three
lines: `HEAD=<git rev-parse HEAD>`, `STATUS=<git status --short, lines joined
with ;>` and `DIRTY_TREE_HASH=<checksum>`. The checksum covers only the listed
modified and untracked (not ignored) files' contents (`git ls-files -m -o
--exclude-standard`, each file through `shasum`, then `shasum` of that list);
it is not a hash of the whole tree and ignores deletions. Copy the three
values into the summary.

Run one platform the same way:

```bash
molecule test -s proxmox-rollback --platform-name u2404
```

This scenario needs Proxmox, so CI does not run it (the CI workflow covers
Docker only); it stays a local/owner-run proof.

## Known limitations

- Failure results of the harness can expose lab addressing through command
  arguments and connection errors; review and redact them before sharing.
- The Ubuntu listener assertion counts distinct process names, not PIDs, so
  several `sshd` processes listening on the port would still pass.
- The unattended-upgrades origin check reads the dry-run output and only
  checks that an exit code exists, so it can pass if the expected origin text
  was printed before a failed or timed-out dry run.
- The apply-time comparison in `sshb-rollback --apply`
  (`templates/sshb-rollback.sh.j2`, the `diff -rq -x 00-steadyharden.conf`
  check) compares the original main `sshd_config` and the other drop-ins with
  the staged copies but skips `00-steadyharden.conf`, because staging replaces
  that file with the candidate.
- The rollback harness's dirty-tree checksum (`molecule/proxmox-rollback/verify.yml`)
  hashes the output of `shasum` per file, so it covers the file names as well
  as their content hashes.

## EL first-boot upgrade skew

On Rocky/Alma/Amazon Linux the template's cloud-init `package_upgrade` can fail
with `cannot install the best update candidate` / `nothing provides` when the
mirror serves mismatched AppStream and BaseOS packages. `create.yml` then
retries `sudo dnf -y upgrade --nobest` (and `--skip-broken` if that is not
enough), prints the skipped packages, and carries on; cloud-init may stay at
`status: error`. Recovery is gated on the VM's combined cloud-init status and
log output matching all of: an EL/dnf platform (Rocky, Alma, Amazon Linux), a
`package-update-upgrade` / `package_update_upgrade` / `dnf ... upgrade` trace,
and a `cannot install the best update candidate` / `nothing provides` / `best
update candidate` message.

- Accepted cloud-init statuses are `done`, `degraded done`, `error` and
  `degraded error` (the wait itself fails on anything else). `done` and
  `degraded done` pass on every platform and never reach the skew heuristic.
- The skew heuristic runs only on the error path, for a VM whose status is
  `error` or `degraded error` (both enter the check).
- The "package-update-upgrade / dnf upgrade trace" condition is the case-insensitive
  regex `package[-_]update[-_]upgrade|dnf.* upgrade`, so the accepted forms are
  `package-update-upgrade`, `package_update_upgrade` (and mixed forms) or a
  `dnf` command line containing ` upgrade`. On that path a VM whose output does not match all three conditions
  fails create (a Debian/Ubuntu VM can never match).
- A VM that does match is treated as the known skew even if the output also
  holds an unrelated cloud-init error; create then passes if the `dnf` retry
  succeeds, and only a failing retry fails create.
- `--skip-broken` is a second attempt used only when `--nobest` failed with a
  dependency-like message (`nothing provides`, `best update candidate`,
  `broken dependencies`, `conflicting requests` or `Problem`); any other dnf
  failure is not retried.

## First-boot SSH banner and one reboot

After starting a VM, `create.yml` waits up to 300 s for an `OpenSSH` banner on
port 22. If it does not appear (a known first-boot network race on the Ubuntu
26.04 template), the harness reboots that VM once and waits again (up to 10 retries of a 30 s check, so a transient connection reset is retried);
if the banner is still missing, create fails. A slower first boot on one
platform is therefore usually that single reboot, not a hang.

## Running

```bash
source ~/venvs/molecule/bin/activate
set -a
source ~/.config/steadyharden/proxmox.env
source ~/.config/steadyharden/lab.env
source ~/.config/steadyharden/lab-templates.env
source ~/.config/steadyharden/lab-vmids.env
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
`destroy.yml` assert every VMID is a number inside the `SHB_TEST_VMID_MIN` to
`SHB_TEST_VMID_MAX` guard range before touching anything.
