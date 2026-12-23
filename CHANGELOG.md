# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Socket and service-link restore in `templates/sshb-rollback.sh.j2`
  (`revert_socket()` / `restore_systemd_tree()`) now installs saved entries
  entry by entry with `cp -a --remove-destination -T` and safe handling of
  conflicts: destination symlinks are replaced without dereferencing (never
  writing through a live symlink or a symlinked parent directory), while a
  conflicting real directory at a saved non-directory path (or a conflicting
  non-directory at a saved directory path) is moved aside to a unique
  `<path>.sshb-displaced.<UTC timestamp>[.N]` sibling instead of deleted (with
  a generic WARN, or left in place with an ERROR if moving aside fails).
  Directory attributes are preserved in post-order and repeated restores remain
  idempotent. During manual restores, `capture_replaced()` also keeps the
  previous contents of a replaced symlink's regular-file target under
  `replaced-targets/<canonical path>` in the pre-restore archive (listed in
  `MANIFEST`, backward compatible with existing `replaced/` entries, skipping
  dangling symlinks, non-regular targets, `/proc`/`/sys`/`/dev`, backup/work
  directories, and targets over 1 MiB).
- Restore-path commands in `templates/sshb-rollback.sh.j2` (`restore_config()`,
  `restore_fail2ban()`, `revert_socket()` / `restore_systemd_tree()`,
  `service_fallback()`, `capture_body()`, `capture_replaced()`,
  `finish_restore()`, `rollback_locked()`) now run through the capture wrappers
  (`tq`/`tcap`/`tfind`) or captured stderr with generic step labels, preventing
  raw `cp`/`mv`/`rm`/`mkdir`/`sed` diagnostics naming site-defined paths from
  reaching recovery output while keeping exit codes and existing log lines
  unchanged.
- Added offline verification `molecule/offline/restore_hardening_check.sh` and
  extended `molecule/proxmox-rollback/verify.yml` (case B) to cover
  symlink-safe socket restores, `replaced-targets/` archiving, dangling
  symlinks, normal restores, and generic failure labels; updated `README.md` to
  document the new behavior and remove the two resolved Known limitations.
- Inhibit reconciliation (`tasks/inhibit_reconcile.yml`) now verifies role-owned
  `policy-rc.d` and EL runtime-mask markers via host-side SHA-256 checksums
  from `ansible.builtin.stat` (`follow: false`, `no_log: true`) instead of
  calling `cmp`, fixing failures on minimal Rocky Linux 9 images without
  `diffutils` while keeping host file contents out of Ansible output and
  ignoring symlinks or directories.
- RedHat-family package installation (`vars/RedHat.yml`) now includes
  `diffutils` in `sshb_packages` so `cmp` and `diff` are present for
  `/usr/local/sbin/sshb-rollback` on minimal EL 9 hosts.
- Molecule verification (`molecule/default/verify.yml`) now checks Debian's
  `Unattended-Upgrade::Origins-Pattern` security entries separately from
  Ubuntu's `Unattended-Upgrade::Allowed-Origins` entry and rejects `-updates`,
  `-backports`, and `-proposed` origins across both.
- `.github/dependabot.yml` now starts with the `---` document marker required
  by `yamllint` and `ansible-lint`.
- `meta/main.yml` now uses `versions: [all]` for `Ubuntu` so `schema[meta]`
  passes on both `ansible-lint 25.6.1` (the `ansible-core 2.16` CI leg, whose
  schema predates `resolute`) and current `ansible-lint`; actual support
  remains Ubuntu 24.04 and 26.04 as enforced by `tasks/assert.yml`.

### Changed

- `README.md`: made the CI status badge visible near the top (keeping the
  placeholder Ansible Galaxy badge commented out), added `scm: git` to the
  existing Quick start GitHub `requirements.yml` snippet, and removed the
  stale note saying no release was tagged yet.
- `.github/dependabot.yml`: switched `github-actions` updates from monthly
  to weekly.
- CI workflow (`.github/workflows/ci.yml`): bumped `actions/checkout` from v4
  to v7 and `actions/setup-python` from v5 to v7 across `lint`, `molecule`,
  and `release` jobs.

## [0.1.0] - 2026-12-04

First release. The entries below cover all of the work done before it. Some
"Fixed" entries repair behaviour that was written earlier in the same
pre-release series; they stay listed because they record why the current
design is what it is.

Harness: the Proxmox scenarios (`molecule/proxmox` and `molecule/proxmox-rollback`) no longer commit clone VMIDs or a VMID guard range. `molecule.yml` takes each clone VMID from `SHB_TEST_VMID_<NAME>`, and `create.yml`/`destroy.yml` take the safety range from `SHB_TEST_VMID_MIN` and `SHB_TEST_VMID_MAX`, check that every value is a number inside the range and fail with a clear message when one is unset. There are no defaults. Anyone running these scenarios must now set the new variables (see `molecule/proxmox/README.md`); the role itself is unchanged.

Harness: the proxmox-rollback case A now defers its assertions: the apply rescue only records the failure, the verify play writes a redacted evidence file (`/tmp/a10-r39-caseA-<platform>.txt`) and the ban helper logs timestamped ban results, then the assertions run.

Harness: the proxmox-rollback case A now proves the ban with independent controller-side SSH probes (ban and rollback epochs from the VM journals) and accepts either the failed fresh-login proof or the commit refused after the rollback fired; the role's own wait can exceed 60 s while the ban is active (known timing, unchanged). These revised harnesses have since run and passed on all nine platforms.

Harness: the proxmox-rollback case B now creates a site-made extra `ssh.socket` enablement link (`sshb-test.target.wants`) before the apply and asserts after the rollback that it is back, that `ssh.socket` is enabled and that the snapshot has `socket-enablement.txt`. These revised harnesses have since run and passed on all nine platforms.

Harness: the proxmox-rollback case C verify now waits for a new boot id (not just any login) after the reboot, probing with a controller-side ssh command that retries reliably, then resets the connection and waits for Ansible's own login, so a slow shutdown cannot hand it the old sshd.

### Fixed

- Messages from a refused or finished `--commit`/`--check` (and the preflight whitespace refusal) no longer print the symlink-resolved backup path: they name the snapshot directory under the configured `sshb_backup_root`, or only the configured root. The internal paths and the `SNAPSHOT=` line are unchanged.
- The ssh.socket port refusal message no longer prints the discovered listener ports; it names only the operator-supplied `sshb_port` and tells the operator to check `systemctl show ssh.socket -p Listen` on the host.
- The apply-time snapshot lists the `ssh.socket` enablement links through a temporary file in the snapshot directory and aborts the snapshot (before the timer is armed or any SSH file is changed, after leftover rollback units have been stopped and reset) if `find` fails, as the manual capture already did.
- Staging resets the validator result at the start of the block, so an early failure of a repeated include cannot report a stale `sshd -t` exit code.
- A manual restore now also keeps, before it changes anything, every symlink below `/etc/systemd/system` (same depth as the ssh enablement discovery) that points at `fail2ban.service`, a mask at `/etc/systemd/system/fail2ban.service` and a regular unit file there, under `enablement/` in the pre-restore archive and listed in the `MANIFEST`, because restoring a snapshot taken while fail2ban was disabled runs `systemctl disable fail2ban.service`. Restore behavior is unchanged; the README says how to put a link back.
- The pre-restore capture no longer loses `find`'s exit status (the walks write to a temporary list, and a `find` failure aborts the capture before anything is changed).
- Staging failure message omits the `sshd -t exit code` label when the validator never ran; the README says a rejected candidate can remain in the stage directory but is never published.
- ssh.socket port refusal text (preflight message and README) now says the role refuses a socket whose INET Stream port(s) differ from `sshb_port` (a matching non-default port is allowed) and an empty parsed list.
- README wording: timer/boot recovery restores only the snapshot still named in `ACTIVE`; a failure while arming can leave an armed timer; the recovery outline scopes "untouched" to the SSH files; the `fail2ban-client status sshd` readiness probe is covered by the 30 s `timeout` wrapper; Ciphers/MACs wording on Red Hat-family hosts matches `sshb_extra_options`.
- A manual restore now also copies, before it overwrites them, whatever currently sits at every path the socket restore and the service-link restore write (a regular custom `ssh.service`/`ssh.socket` unit, a link, a directory, a drop-in): into `replaced/` of the pre-restore archive, mirroring absolute paths, links kept as links; the `MANIFEST` lists only captured paths (`replaced/...`, and `sshd_config`/`sshd_config.d` only when they exist). Nothing that is restored changed. The proxmox-rollback case B now puts a regular marker file where a site-made link was and asserts the archive keeps it. Not covered: a destination reached through a symlinked parent directory.
- Preflight's ssh.socket port check parses INET Stream listeners only (AF_UNIX `/...`, abstract `@...` and other non-numeric-address entries are ignored); no INET Stream entry still fails closed. README states the rule exactly (socket enabled and switch would run; every INET Stream port equals `sshb_port`; `sshb_port` is among the `sshd -T` ports).
- README/message wording: the archive-failure note says the retained `trash`/`MANUAL`/`CAPTURED` hold the first capture; the staging-failure text says the rescue covers the whole staging block (before or during validation, live configuration unchanged); the capture-wrapper claim is limited to the archive and snapshot commands (older restore-path commands still print to the recovery journal); the Proxmox test record no longer names results for an unnamed commit.

- Preflight now refuses a socket-activated host (ssh.socket enabled, `sshb_socket_activation: disable`) whose ssh.socket `ListenStream` port differs from `sshb_port`, or whose listener cannot be read or parsed, before anything is changed. Previously the socket switch moved the listener to `sshb_port` and a fresh login on the old socket port failed. The message names port numbers only. New proxmox-rollback case on Ubuntu 24.04 (drop-in on port 2222, nothing restarted).
- A manual restore (`sshb-rollback <snapshot>`) no longer deletes the configuration it replaces: it is kept at `<sshb_backup_root>/pre-restore-<UTC timestamp>` (mode 0700, never deleted by the role, refused as a snapshot argument and ignored by `LATEST`). If the copy fails the REPLACED files (what the restore displaced) stay in `/etc/ssh/.sshb-restore/trash`. Timer and boot rollbacks still drop the role's own failed candidate.
- The fail2ban jail restore keeps a symlink in the snapshot. The old `-f` check could treat a relative link that was dangling inside the snapshot as an absent record and remove the live jail; the capture and the restore now check `-L` as well, keep the link with `cp -a` and install it by rename.
- A manual restore now also keeps the managed fail2ban jail, the `ssh.socket` drop-ins and the `ssh.socket`/`ssh.service` enablement and mask links it is about to change, copied before anything is modified, in the same `pre-restore-<UTC timestamp>` archive (`fail2ban/`, `socket/`, `enablement/`, plus a `MANIFEST`, mode 0600). Automatic timer and boot behaviour is unchanged.
- A manual restore writes a durable `MANUAL` marker in `/etc/ssh/.sshb-restore` before it moves anything aside. A timer or boot run that finds the marker keeps the retained files and archives them instead of deleting them; the marker is removed only after the archive is in place, and stays (with the retained files) if the archive copy fails.
- The pre-restore archive is now synced before the source is removed (copy, compare, chmod, sync, rename, sync); the comparison no longer rejects dangling or relative symlinks (`diff -r --no-dereference`). A leftover hidden `.pre-restore-tmp.*` is reported with a WARN and never deleted or reused.
- Known limitation: a rollback may report `ROLLBACK_DONE` when `ssh.socket` returns and serves a banner even if restoring a saved `ssh.service` link, or the `daemon-reload` after it, failed; the failure is logged as ERROR/WARN in the journal.
- Rollback of a socket switch now also restores the site-made `ssh.service` enablement links (target `.wants`, `.requires`, alias links and a mask under `/etc/systemd/system`) that the revert's `systemctl disable ssh.service` could remove: they are saved in the snapshot (`socket-service/` tree, listed under `service-links:` in `socket-enablement.txt`, mode 0600) and put back after the disable. A snapshot without them restores nothing extra. The proxmox-rollback case B now also creates and asserts an extra `ssh.service` link; its old "ssh.service is not enabled" check became a check that `multi-user.target.wants/ssh.service` is absent, because the restored site link legitimately changes `is-enabled`.
- The apply failure message for commit exit 23 now says the transaction was committed but the rollback timer could not be disarmed, instead of "NOT committed".
- Message text: the shared `sshd -t` failure hint no longer says the candidate was "never installed"; the pending-timer hint notes the shown interval is this run's setting; the README recovery outline covers the socket branch's final step; the README opening claim about `Match` restrictions matches the implementation; the older changelog fail2ban summary notes the Amazon Linux 2023 exception to EPEL.
- Message, hint and doc corrections: the fail2ban refusals no longer tell the operator to delete a possibly site-managed unit path or to install packages without the start inhibit; the staging failure and README no longer imply plain `sshd -t` shows the discarded candidate's error; the rollback lock-timeout message points to the snapshot named in `ACTIVE`; the unfinished-transaction hints cover a failed rollback service, a `rolled-back` state with a busy unit, and a missing `ACTIVE`; README qualifies `sshb_auto_updates_security_only` (only the role's own origin configuration), the `timeout` wrapping (services, not file utilities), the snapshot location rule and the exact-`enabled` socket condition.
- Snapshot and other command failure output no longer prints site-defined paths into the apply output (only a generic step label and the exit code).
- Message and doc corrections: README and changelog qualify "security-only" updates; the staging-failure message no longer suggests the check-mode diff shows the rejected candidate and the validator hint says the candidate was not installed; README state table, socket-fallback wording and the pending-timer hint corrected.
- The rollback script no longer lets systemctl output (which can name site-defined enablement links) reach the apply command's output.
- Snapshots now save ssh.socket's enablement links, mask and alias; rollback restores them and reloads systemd.
- README: lockout recovery now tells the operator to roll back to the snapshot named in `ACTIVE` (not the `LATEST` default); the scoped-`Include` advice to move the line above the first `Match` is replaced by a warning; rejected-`--apply` and listener-check wording tightened.
- README rewritten to make fewer, conservative claims about exit codes, timings, recovery and unfinished-state handling.
- Preflight no longer prints an admin account's full group list when the sshb_allow_groups check fails.
- Docs: README wording corrected for `--apply` exit codes (the staging check reports the validator's own exit code; the re-validation inside `--apply` exits 29) and for listener-poll timing (the 120 s budget stops polling, but one final attempt can run after it). Older entries describe behavior as it was then; some have since been superseded.
- Docs: the SSH snapshot description now matches the code: with fail2ban enabled, every SSH transaction records the jail file, the service's running and enabled state and the existing bans, and a rollback removes only the bans added since, then restores that state. Recovery also attempts to unban the controller's address in every jail when it is banned, even if the ban predates the snapshot.
- Local fact: the write task uses `diff: false`, so `--check --diff` does not print fields an operator added to an existing fact file.
- Local fact: the role-owned `steadyharden_ssh.fact` is rewritten with the role's fields only; a changed file is now backed up next to it (`~` backup name, not loaded as a fact) instead of being overwritten without a copy.
- Preflight: the admin `authorized_keys` check now follows symlinks and requires a regular, non-empty file, so a dangling symlink or a directory no longer passes. The failure message is unchanged.
- Harness: the proxmox scenarios label successful loop items with the VM name only, so guest IPs and VM IDs are not printed in passing runs.
- Docs: `sshb_fail2ban_ignoreip` default comment now says the addresses are exempt from automatic bans by the role-managed SSH jail. Harness docs list the Ubuntu listener check's process-name counting as a known limitation.
- Note: older entries in this changelog describe superseded pre-release behavior.

- Preflight: the SSH port-mismatch failure no longer lists the ports sshd uses; it points to `sshd -T | grep -i ^port` on the host.
- APT refresh: the retry loop now runs inside one shell command, so a failed refresh ends with the exit-code message instead of a censored task failure.
- Docs: a fail2ban-only rollback apply skips the SSH restart and listener check.
- Docs: corrected the post-restart listener check (banner-only while `ssh.socket` is active; a socket-only switch checks the listener even with no SSH files published), the auto-reboot disable wording (timer stopped and disabled, unit files moved to a backup name) and the forks wording.
- Harness docs: the proxmox and proxmox-rollback scenarios run with Ansible's default forks (5), so up to five hosts run a task at a time. Raising forks is not supported for proxmox-rollback: the case A controller-ban step races its own session under full parallelism.

- The APT index refresh no longer uses the apt module's `update_cache`, whose fetch errors could reach Ansible warnings with repository URLs. A new `tasks/apt_refresh.yml` skips the refresh while the cache is under an hour old, then runs `apt-get update -q` with `no_log`, five attempts, and fails with a generic `apt-get update failed (rc N)` message. DNF paths never refresh metadata through the module and are unchanged.
- README: `sshb_fail2ban_ignoreip` is described as applying only to the role-managed SSH jail, not every fail2ban jail.
- README: corrected the `running` status wording, the committed-snapshot skip (timer and boot only), the apply budget capping the polling deadlines, owner/mode drift also covering the fail2ban jail file, and the fail2ban cleanup SIGTERM/SIGKILL timing.

- Success messages and loop labels in the asserts, preflight and admin-access
  check no longer print admin user names (they show "admin account N" and a
  count). Failure messages name only the failing user.
- A failed package fetch now prints only the package names, the module rc and
  failed state, and a hint to check APT or DNF on the host: every apt/dnf
  install task runs with `no_log` inside a `block`/`rescue`, so repository
  URLs and stderr stay out of the output. The installs and their conditions
  are unchanged and the run still fails.
- Docs: rollback wording in the README (an artifact absent from the snapshot is
  absent after rollback) and the Proxmox scenario README (ban handling after
  rollback, accepted EL skew trace forms, `degraded error`, the apply-time
  comparison skipping `00-steadyharden.conf`, the dirty-tree checksum).

- Debian automatic updates now match the security archive by origin, codename
  and label (`Origins-Pattern`), which works with the `oldstable-security` and
  `stable-security` suites of Debian 12 and 13. Only security patterns are
  allowed in the role's own file unless `sshb_auto_updates_security_only` is
  `false`; other APT or dnf-automatic configuration fragments on the host can
  still add or enable other origins, which the role does not inspect or remove.
  Ubuntu output is unchanged.
- Preflight no longer prints account records or home paths when an admin key
  is missing; it reports only the user and whether a key is present.

### Docs

- Known limitations: during a manual socket restore, a saved regular drop-in whose live destination is now a symlink can have the symlink's target overwritten by the `cp -a` merge, and the pre-restore archive keeps only the symlink.
- README: `sshb_port` entry leads with the `sshd -T` rule; Amazon Linux keeps stock sshd crypto defaults unless `sshb_extra_options` sets `Ciphers`/`MACs`; the pre-restore archive wording says when each part is captured and no longer promises a size.
- Known limitations: turning `sshb` auto-reboot off on Red Hat-family hosts disables `sshb-auto-reboot.timer` and can remove a site-added `.wants`/alias link (only unit files are backed up); a manual restore's `systemctl disable fail2ban.service` can also disable `Also=` companion units, whose links the pre-restore archive does not keep.
- README wording: the plain-service port check only compares `sshb_port` with the `sshd -T` ports (the INET Stream listener check is socket-switch only); the recovery fallback runs after a failure to stop `ssh.service` or to bring up and verify the socket; "live files untouched" is scoped to the SSH files; check mode skips the fail2ban planning probes; Ciphers/MACs on Amazon Linux 2023 can still come from `sshb_extra_options`.
- Known limitations: a manual restore's `cp -a` merge of saved systemd directories can change the mode or owner of an existing directory such as a `<target>.wants` directory (file contents unaffected; previous directory attributes are not archived).
- README known limitations: Ansible's own failure output for a failed module or command task may include raw system error text naming site-defined paths, units, users or SSH diagnostics; the role does not filter it.
- README: the apply-time comparison excludes `00-steadyharden.conf`; a second
  run reports `changed=0` only on converged, unchanged hosts, with a known
  limitation for owner/mode drift on a managed drop-in; `user@host` handling
  when the controller address is unknown; `--status` `running` covers apply
  and commit. Proxmox scenario README: EL skew trace names match `create.yml`.

- README: rollback unban wording covers both branches (complete ban record,
  known controller address) and calls unbanning best effort; the nftables
  table is created at the first ban; `--commit` records `COMMITTED` before
  stopping the timer; new Known limitation about manual rollback and bans.
- README: rollback restores the drop-in and `Include` as they were in the snapshot
  (removed only on a first run); an unknown controller address skips only the
  controller-specific unban. Proxmox harness README notes that the
  unattended-upgrades origin check can pass on a failed dry run.

### Harness

- proxmox-rollback verify checks on Debian and Ubuntu that the unattended
  upgrade config allows the security origin.

### Safety

- fail2ban rollback no longer unbans older bans of a jail whose ban list could
  not be read at snapshot time (marked `@incomplete` in `bans-before`), and
  leaves all bans alone if the whole status failed. The controller address
  (passed by the role in `SSHB_CONTROLLER_IPS`, recorded as
  `fail2ban/controller-ips`, mode 0600) is still unbanned in every jail.
- The controller address no longer appears in loop labels, results or the
  failure message of the admin-access check.
- Harness: proxmox-rollback case A checks only the seeded address
  (still banned) and the controller (not banned), not the number of bans.

- fail2ban recovery no longer clears every ban. The snapshot records the
  existing bans as `jail ip` lines (`fail2ban/bans-before`, mode 0600); rollback
  unbans only addresses banned since, so a controller banned during the run is
  still freed and earlier bans stay. A missing record or a vanished jail is
  tolerated. The matching Known limitation is removed.
- The policy-rc.d start probe is `no_log`; the refusal shows only the service
  name and the exit code.

- Second review round: preflight also refuses a symlinked `sshd_config.d`
  directory and an `Include` inside a `Match` block (messages name the path;
  the Match check keeps only a yes/no verdict). The rollback snapshot copies the
  drop-in directory with `cp -a`, so its mode and owner are kept and restored.
  `sshd -t` failures (preflight, stage, rollback script) report only the exit
  code and a generic message; the stage templates/copies carry `diff: false`;
  rollback verifiers compare with `cmp`/`diff -q` and print no config; the
  Proxmox harness prints a cloud-init status line, not the log tail. Docs
  drop "lockout-proof" and harness ownership is described as best effort on
  a dedicated pool. Output is reduced, not guaranteed clean under `-vvv`.

- Review follow-up: preflight refuses a symlinked `sshd_config` or managed
  drop-in; the planning probes use `diff: false`; the admin-access check
  loops over sanitized verdicts (user, source, short reason) under `no_log`,
  not raw `sshd -T` output; "nothing was changed" failure texts are scoped to
  the SSH change. The Proxmox harness now fails create on an occupied VMID,
  tags what it creates (`shb_molecule`, plus pool membership), destroys only
  VMs carrying that tag in the test pool (best effort), and treats an unset or empty
  `PROXMOX_VALIDATE_CERTS` as verify-on. README recovery, update opt-out and
  harness wording trimmed to match the code; new Known limitations added.

- Live `sshd_config` content is kept out of normal Ansible output: the slurp that
  builds the staged candidate and the task that writes it carry
  `no_log: true` and `diff: false`, the slurped content is cleared right
  after, and the `sshd -T` effective-config reads and the fact-file read are
  `no_log: true` too. Staged `sshd -t` and the admin-access check are
  unchanged (they still read the registered results). Check-mode, backup and
  admin-access README wording corrected; a failed move of an auto-reboot unit
  now removes the reserved empty `<unit>.<epoch>.XXXXXX.removed~` name.

- `sshb_backup_root` is canonicalized with `realpath`: snapshots are created
  under the canonical root, and `ACTIVE` is compared in canonical form by
  `--check`, the timer and the boot unit, so a symlinked backup root no longer
  makes automatic recovery decline a valid snapshot. New offline check
  `molecule/offline/symlink_root_check.sh` (no VM, no Docker).
- Non-SSH files the role manages (`20auto-upgrades`,
  `52steadyharden-unattended-upgrades`, `/etc/dnf/automatic.conf`,
  `dnf-automatic.timer.d/steadyharden.conf`, and the auto-reboot service and
  timer) are written with Ansible `backup: true` and `diff: false`; the
  slurp-based helper is gone. The default-off auto-reboot cleanup renames the
  units to `<unit>.<epoch>.removed~` instead of deleting them. No `.sshb-orig`,
  no automatic pruning. Not restored by `sshb-rollback`.
- Preflight rejects a `sshb_backup_root` whose canonical target contains
  whitespace.
- README: the 120 s apply budget is described as checked only at the pending
  checks (separate from `timeout -k` limits), the fresh-login promise is
  limited to runs that change SSH, and `policy-rc.d` cleanup is described as an
  exact full-content match.
- The `policy-rc.d` and EL mask-marker cleanups now delete only a file whose
  content is byte-for-byte what the role wrote; a changed file is left alone.
- README: corrected the backup-timing, package-inhibit, timeout-coverage,
  `AllowTcpForwarding` default and Proxmox-status wording; added a "Known
  limitations" section. No default changed.

- Rollback now makes sure the privilege-separation directory exists before
  every `sshd -t` (apply, timer, boot and resume paths), through one helper:
  the package's tmpfiles snippet if present, otherwise `/run/sshd` on
  Debian/Ubuntu created `0755 root:root` with its SELinux context restored.
  A boot-time rollback no longer refuses with "Missing privilege separation
  directory". A real configuration error still refuses to restart sshd.
  `sshb-rollback-boot.service` now also waits for `systemd-tmpfiles-setup.service`.
- `--commit` now writes `COMMITTED` durably (temp file, `sync`, rename) while
  the timer is still armed, and only then stops the timer and clears `ACTIVE`.
  A timer or boot rollback does nothing for a committed snapshot or one that is
  no longer `ACTIVE`, so a hung or crashed commit can no longer leave a change
  with no recovery trigger. An already-dispatched rollback still wins (exit 20).
- Banner and listener polls share one deadline (20 s, never past the 120 s
  apply budget; polling starts no new round after the budget, but within a round another
  address can still be tried after a failed probe, and a running attempt can
  finish past the deadline); every probe honours `timeout -k`. Banner probes use the
  address and port `ss` reports for the configured port.
- EL: the fail2ban/nftables install masks both `fail2ban.service` and
  `nftables.service` (runtime) and verifies it before installing; a
  pre-existing mask is kept. Role-owned `policy-rc.d` / masks (marker rule) are
  reconciled at the start of the install, after a failed install and at the
  end of the role.
- Rollback: `ROLLBACK_DONE` is written atomically and a failed write reports
  the rollback as failed; a failed drop-in directory swap puts the previous
  directory back; relative `Include` operands are handled when staging and
  when validating the restore.
- Case C verify: the drop-in tree diff can no longer be hidden by the later
  main-file diff, and the extra port owner must be systemd PID 1.
- README: banner described as a banner check (not a handshake); bounded-command
  claim qualified; boot-unit VM status corrected.
- Reboot case C accepts sshd alone or sshd plus systemd (active `ssh.socket`)
  as owners of port 22.

### Added

- Proxmox rollback scenario case C (reboot with an ACTIVE, uncommitted
  snapshot and a broken sshd config): `sshb-rollback-boot.service` must restore
  SSH without the lost 180 s timer. It asserts the boot unit's journal,
  `ROLLBACK_DONE`, a byte-for-byte match of `sshd_config` and `sshd_config.d`
  with the snapshot, a fresh key login, a single listener process and
  `nftables.service` not enabled. The scenario's last play prints `HEAD`,
  `git status --short` and a hash of the dirty tree for the run summary.
  Expected scenario time stays under 40 minutes.
- Preflight fails before any change when `ss`, `flock` or `timeout` is
  missing (nothing is installed to satisfy it).

- `sshb-rollback --apply` (one locked, root-run host-side change), `--boot`
  (restore an uncommitted ACTIVE snapshot at boot) and a persistent
  `sshb-rollback-boot.service`, installed and enabled with the script, so a
  reboot during an uncommitted change recovers SSH without Ansible. `--run`
  was removed (nothing uses it any more).
- CI pins for the ansible-core 2.16 legs: `.github/constraints-core216.txt`
  (ansible-lint, yamllint, molecule, molecule-plugins, docker) and
  `.github/requirements-core216.yml` (community.docker 4.8.10,
  community.proxmox 1.6.0). The newest-core legs stay unpinned.
- Molecule tests follow the locked `--apply` design: Proxmox case B now expects
  the failure from the `Apply the change under the rollback lock...` task
  (exit 1, `switching ssh.socket failed`), and the Docker prepare checks that
  `flock` and `ss` exist before the role runs.

- fail2ban now pins `banaction = nftables-multiport` and
  `banaction_allports = nftables-allports` in the sshd jail (per-distro values
  in `vars/`, overridable with `sshb_fail2ban_banaction` and
  `sshb_fail2ban_banaction_allports`). When fail2ban is enabled the role
  installs the `nftables` package if missing, before the rollback timer is
  armed; it never starts or enables `nftables.service` and never touches
  firewalld. A rollback leaves the package installed. Rollback case A also
  asserts the ban appears in the nft ruleset.
  The rollback scenario also asserts `nftables.service` is not enabled after
  the good baseline and after case A, and the README states that the role
  coexists with ufw and firewalld (no `/etc/nftables.conf` edit, no flush).

- Test-only role variable `sshb_test_pre_proof_command` (default empty, a
  no-op; never set it in production): a command run while the rollback timer
  is armed, before the fresh-login proof. The Proxmox rollback scenario's case
  A uses it to ban the controller synchronously instead of with a polling
  helper that lost the race on six of nine hosts; the pending check still
  gates it and no safeguard changes.
- Rollback scenario test changes (`molecule/proxmox-rollback`, Docker
  scenarios): the broken-apply rescue now asserts the failure came from the
  fresh-login proof ("Wait for a brand-new SSH login to work") instead of
  absorbing any failure; every role include passes the same fail2ban
  `ignoreip` (the controller address is read from `SSH_CONNECTION`),
  including the second one; the `AllowUsers` lockout is split into a
  negative case (refused by the admin-access check before arming, host
  unchanged) and a real lockout (`AllowUsers user@<wrong source>`); cycle 2
  uses the script's real `--begin` interface and logs the injected
  `ListenAddress 203.0.113.1`, and asserts the timer guard refuses a run
  while pending and allows one after a completed rollback; two new cases:
  A, fail2ban ban recovery (the controller is banned inside the armed
  window, the rollback restores the jail and unbans), and B, a failure in
  the middle of the `ssh.socket` switch (Ubuntu 24.04+ only; the rollback
  reverts the socket). The Docker scenarios (`default`, `almalinux10`,
  `amazonlinux2023`) set `sshb_allow_non_ssh_proof: true`.
- Proxmox rollback Molecule scenario (`molecule/proxmox-rollback`, task
  A10): an automated proof that the dead man's switch restores SSH access
  after a lockout. On real VMs it converges a good baseline, applies a
  config that passes every pre-arm check but cannot log in (`AllowUsers
  user@<wrong source>`; a nonexistent user is refused by the admin-access
  check before anything is armed, so that case is a negative test, not a
  lockout), lets the role's own fresh-login proof fail with the timer armed,
  waits for the timer, and
  asserts the restore: fresh key login works, the drop-in matches the
  `LATEST` backup, the bad option is gone, and exactly one `sshd` process
  owns the SSH port. A second cycle simulates an interrupted run (broken
  `ListenAddress` drop-in, timer armed, dead listener, no disarm) and
  asserts the same restore. `create.yml`/`destroy.yml` are symlinks to the
  proxmox scenario; `idempotence` is dropped from the sequence because the
  converge is meant to fail internally. Proxmox-only, so CI does not run
  it.
- Proxmox VM Molecule scenario (`molecule/proxmox`, build-plan task A9):
  real VMs cloned from the lab templates as linked clones (VMIDs guarded to
  a configured range, static IPs from the lab block) and converged over real SSH.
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
  AL2023 has no crypto-policies; on the RedHat family the role's built-in
  crypto policy leaves Ciphers/MACs alone (`sshb_extra_options` can still render them). OpenSSH is 9.9p1 with the same layout as EL 10.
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
  the role — on the RedHat family its built-in crypto policy leaves
  Ciphers/MACs to crypto-policies (`sshb_extra_options` can still render
  them) and it never touches host key modes. Note for
  x86_64 testers: official EL 10 images require an x86-64-v3 CPU; the
  images are multi-arch, so arm64 hosts run the native arm64 variant.
- SSH hardening through a single drop-in,
  `/etc/ssh/sshd_config.d/00-steadyharden.conf`: key-only authentication,
  no root login, bounded auth attempts and login grace time, keepalive
  timeouts, and forwarding off by default. Optional explicit cipher/MAC
  lists on Debian/Ubuntu via `sshb_crypto: modern` (Rocky and AlmaLinux keep
  crypto-policies; Amazon Linux 2023 has none and the role writes no Ciphers/MACs there itself; `sshb_extra_options` can still render them). Extra settings through `sshb_extra_options`.
- Ubuntu 24.04+ socket-activation handling: switch from `ssh.socket` to a
  plain `ssh.service` before any config change (`sshb_socket_activation`,
  default `disable`), including cleanup of leftover socket drop-ins and
  links.
- fail2ban with an sshd jail (EPEL on the RedHat family, except Amazon Linux
  2023, which uses its stock repo).
- Automatic security updates: unattended-upgrades on Debian/Ubuntu,
  dnf-automatic on the RedHat family, security-only by default (the role limits
  only its own origin configuration; other APT or dnf-automatic fragments can
  still add origins), with an
  opt-in auto-reboot (`sshb_auto_reboot`).
- Lockout protection on every run: preflight refuses hosts whose admin
  users do not exist or lack an authorized key; every change is backed up
  to a timestamped directory under `/var/backups/steadyharden/ssh` with a
  `LATEST` pointer; a `systemd-run` dead man's switch (default 180
  seconds) restores the previous configuration — socket switch included —
  unless a brand-new SSH login proves the new one works.
- A local fact at `/etc/ansible/facts.d/steadyharden_ssh.fact` with the
  role version and a settings hash.
- Initial supported targets: Ubuntu 24.04 and 26.04, Debian 12 and 13, Rocky
  Linux 9, AlmaLinux 9 (EL 10 and Amazon Linux 2023 are added above). See the
  README "Tested on" table for confirmed runs.
- Molecule Docker test scenario with idempotence and refusal (negative)
  tests, and a GitHub Actions CI workflow (lint, Docker matrix, Galaxy
  import on `v*` tags).

### Fixed

- Leftover `policy-rc.d` and runtime-mask marker checks now compare the file
  on the host (`cmp -s` against the expected content, `no_log: true`) instead
  of reading it with `slurp`, so file contents never enter Ansible results.
  Removal still needs an exact full-content match.
- The rollback script and the boot-time rollback unit are written with
  `backup: true` and the task keyword `diff: false`, so a site edit is kept
  as a `~` backup and contents stay out of `--diff` output.
- Archived auto-reboot units get a unique name
  (`<unit>.<epoch>.<random>.removed~`); an existing archive is never
  overwritten.
- README: the apply walkthrough now lists exactly which steps re-check the
  rollback timer; check mode is documented as able to show the `Include` line
  and managed drop-in diffs from the planning probes; the Proxmox harness
  README describes the real EL first-boot skew heuristic. New known
  limitation: fail2ban recovery clears active bans in all jails (since fixed, see below).
- Molecule Proxmox `create.yml`: the EL first-boot cloud-init `package_upgrade`
  (`dnf -y upgrade`) can fail on AppStream/BaseOS mirror skew (best update
  candidate / `nothing provides`). The harness no longer fails on
  `status: error` alone; on Rocky, Alma and Amazon Linux it retries
  `dnf -y upgrade --nobest` (then `--skip-broken` if needed) and logs what dnf
  skipped. Any other dnf or cloud-init error, and any error on Debian/Ubuntu,
  still fails create. Test harness only; the role is unchanged.
- Re-audit round (rollback and apply):
  - the rollback restore is resumable and idempotent: it works in one fixed
    directory (`/etc/ssh/.sshb-restore`), keeps the live copy in its `trash/`,
    tolerates a live drop-in directory that is already gone after a crash, and
    deletes nothing until the restored tree is live and passes `sshd -t`; the
    boot unit uses the same path;
  - every external command in the script runs under `timeout -k`, `--apply`
    stops starting steps after 120 s, the fail2ban restore is a separate
    process killed after 150 s (the sshd restore still happens), and a
    rollback that cannot get the lock retries and then exits 26 instead of
    silently giving up;
  - the fail2ban/nftables package install runs only with a verified start
    inhibit (`policy-rc.d` answering 101, or a runtime mask on EL) and
    refuses otherwise; a leftover role-owned `policy-rc.d` is reconciled and a
    foreign one is never removed;
  - the rollback only writes `ROLLBACK_DONE` after reading a real SSH banner
    from the listener, also on the socket-activation path; the apply burst
    requires the same;
  - `--commit` makes one decision under the lock: it stops the timer first
    and refuses (exit 20) when the rollback was already dispatched, which
    wins;
  - `stage.yml` builds the candidate from the saved comparison copy and drops
    only Include operands that point at the role's drop-in directory;
  - the admin-access check reads `SSH_CONNECTION` before privilege
    escalation, uses the controller address as its source (loopback only when
    unknown) and matches `user@host` on both parts; the scenario's armed
    lockout is now `AuthorizedKeysFile` pointing at a missing path;
  - README: removed or qualified the claims of a full check-mode preview, "no
    live changes before staging", "every command time-bounded" and "fail2ban
    restoration never blocks SSH recovery".

- Audit round 3 (re-audit at e29e667; no lockout safeguard weakened):
  - C1: no Ansible module writes a live file any more. Ansible stages and
    validates the ONE candidate; `sshb-rollback --apply` then holds the lock
    for the whole host-side change: snapshot, `COMPLETE`, `ACTIVE`, arm, socket
    switch, publish the staged candidate (same bytes, only the Include path
    rewritten to the live directory), fail2ban jail and start, sshd restart,
    `APPLIED`. There is no check-then-write gap, no second `lineinfile` Include
    and no lines dropped by a different rebuild. `--apply` refuses if the live
    `sshd_config` or drop-ins changed after they were staged.
  - The 120-second lock bypass is gone: a rollback always takes the lock
    and waits for it (up to 900 s; apply-run commands are time-bounded and
    re-check the timer before each mutation, so the wait is short).
  - H2: `--commit` and `--check` bind to the ACTIVE snapshot and to the timer
    armed for it (its description names the snapshot). `--commit` also needs
    `APPLIED` and refuses (exit 20, 21, 27, 28) once the rollback started, the
    timer is no longer waiting or the snapshot is not ACTIVE, so a late or
    foreign commit never wins.
  - H3: the admin-access check also evaluates `sshd -T -C` for the Ansible
    connection's source address (from `SSH_CONNECTION`), not only loopback.
    README states the limits (configuration check, not a login per admin;
    `user@host` entries match the user part).
  - H4/H5: the unfinished-transaction guard runs before any package install
    and also refuses a failed `sshb-rollback.service`. fail2ban installs run
    under `policy-rc.d` (Debian) or a runtime mask (RedHat family) and the
    first start happens only inside the locked, armed apply run. `policy-rc.d`
    is created without overwriting and removed only if it still has the role's
    exact content.
  - H6: the rollback keeps the live configuration until the swap is complete
    and never deletes the only copy on a failed step; the socket fallback
    stops and disables the socket, removes the link that pulls it in,
    enables and starts the service and verifies that sshd (not any process)
    listens on the SSH port. After a socket-switch apply, sshd is verified as
    the listener too.
  - Staging: only this run's stage directory is removed after the run (no
    blanket `ignore_errors`; `failed_when: false` plus `ignore_unreachable`
    on that one cleanup task); other stage directories are removed only when
    untouched for a day.
  - L1: README install example uses `main` (no tag exists yet) and the Tested
    on notes say the current design has not been run on VMs. The Proxmox
    rollback entry above no longer claims a nonexistent user reaches the login
    proof (it is refused before arming).
- Staging: the staged `sshd_config` no longer contains a literal backslash-n (Debian/Ubuntu `sshd -t` failure), and the staging cleanup tolerates an unreachable host after a failed login proof; stale `stage.*` directories are removed on the next run.
- Audit round 2 (no safeguard weakened):
  - H3: the login proof now covers more than the Ansible connection. Before a
    snapshot or timer exists, the staged candidate configuration is asked
    (`sshd -T -C user=<admin>,...`) what it does for every user in
    `sshb_admin_users`; the run fails if the effective AllowUsers, AllowGroups,
    DenyUsers or DenyGroups exclude one, if public-key login is off, or if root
    is an admin while `PermitRootLogin no`. The role also refuses to change sshd
    when `ansible_connection` is not an SSH plugin, unless the new test-only
    `sshb_allow_non_ssh_proof` is true (default false; the Molecule Docker
    scenarios need it).
  - H5: fail2ban is installed only when `sshb_fail2ban_enabled` is true, on every
    OS family (it was installed on Debian and Ubuntu even when disabled, and
    before the snapshot). On Debian and Ubuntu a temporary `policy-rc.d`
    (exit 101, removed in an `always` block) stops the package from starting
    the service, and a fresh install is stopped and disabled again, so the
    snapshot records it as not running and not enabled and a rollback puts it
    back that way. First activation happens only in the armed window. The
    Debian fail2ban packages moved to a new `sshb_fail2ban_packages` list.
  - M2: the fail2ban restart now depends on "was running before this run and the
    jail changed", not on the enable task's changed flag, so a running but
    disabled fail2ban still loads a changed jail.
  - M3: checked that an unchanged run writes no snapshot and no fail2ban record
    (plan.yml gates the transaction). Also made the probe treat an active but
    not enabled fail2ban as a change, so enabling it always runs inside a
    transaction.
  - M4: with `sshb_auto_reboot` false (or automatic updates off) the RedHat
    role stops, disables and removes a role-managed `sshb-auto-reboot` timer and
    service left by an earlier run. The service reboots only when
    `needs-restarting -r` exits 1; any other non-zero exit is logged and the
    unit fails without rebooting.
  - M5: CI lint now also runs on ansible-core 2.16 (Python 3.12), and two
    Molecule legs (Ubuntu 24.04, Rocky 9) run on ansible-core 2.16, matching
    `min_ansible_version: "2.16"`.
  - Docs: README rewritten for the per-transaction snapshots, apply order,
    rollback script modes, unfinished-transaction states, check-mode behaviour,
    fail2ban opt-out and controller `ignoreip` guidance, non-SSH refusal,
    auto-reboot off behaviour; the supported-platform and tested-on tables list
    all nine platforms and the recorded Proxmox rollback (A10) result of
    2026-11-30 (earlier code; the current code is not VM-tested yet).
- Lockout-transaction audit fixes (no safeguard weakened):
  - C1: every mutating step after arming (socket switch, Include line,
    drop-in, fail2ban jail and start, sshd restart) is preceded by
    `sshb-rollback --check`, which fails hard once the timer's deadline has
    passed or the rollback has started; the script and the checks share one
    `flock` lock, the rollback writes `ROLLBACK_STARTED` and then
    `ROLLBACK_DONE` or `ROLLBACK_FAILED` into the snapshot, and the sshd
    restart runs under the lock (`--run`). A slow apply can no longer write
    new configuration after the rollback restored the old one.
  - H1: the candidate configuration is rendered into a staging directory and
    validated with `sshd -t` first; the Include line and drop-in go live
    only after the timer is armed, on both the socket and the non-socket
    path. A rejected candidate changes nothing on the host.
  - H2: the fired-timer check and the disarm are now one locked step,
    `sshb-rollback --commit`: it fails with exit 20 if the rollback already
    started or finished, otherwise records `COMMITTED`, stops the timer and
    its service, and a late rollback finds `COMMITTED` and does nothing. The
    pre-run guard reads `sshb-rollback --status` (pending, running,
    rolled-back, rollback-failed, unresolved) instead of trusting
    `systemctl is-active`, which stays active for an elapsed one-shot timer.
    A completed rollback lets the next run proceed; every other unfinished
    state refuses.
  - H4: each transaction gets a new, uniquely named snapshot directory
    (timestamp plus random suffix, never merged into an existing one); the
    sshd, socket and fail2ban records are all written before a `COMPLETE`
    marker, which is written last, and the rollback refuses a snapshot
    without it. `LATEST` moves only after the timer is armed, under the lock.
    A run that changes nothing writes no snapshot at all.
  - H6: the rollback stages the restored configuration next to the live
    files, relabels it (SELinux Enforcing must succeed), validates it with
    `sshd -t`, and swaps it in with `mv -T`; the live drop-in tree is no
    longer deleted before its replacement exists. The socket fallback runs
    `reset-failed`, enables and starts `ssh.service`, and waits for a
    listener on the SSH port; the plain restart path waits for the listener
    too.
  - M1: check mode no longer writes to the host: the snapshot and socket
    backup writes moved into the transaction (skipped in check mode), and
    the fail2ban service tasks are skipped under `--check`.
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
  lockout-rollback proof. The extras are now rendered with a
  `map`/`join` expression that carries its own newline, safe under
  Ansible's `trim_blocks=True` templating.
- The dead man's switch could be skipped on a second include of the role
  in the same play: the `sshb_rollback_armed` fact outlived the disarm, so
  the next change never armed the timer. The fact is now reset when the
  timer is disarmed (found by the A10 lockout proof; the timer then fires
  and restores login as designed on Ubuntu 24.04).
- `sshb-rollback` now runs `systemctl reset-failed` on the ssh service
  before its restart, and logs `systemctl status` if the restart still
  fails, so a service left failed or in the start limit by a broken
  configuration cannot block the restore.
- `sshb-rollback` recreates `/run/sshd` (Debian family) before its
  `sshd -t` check: a failed ssh service removes the directory, which made
  the check fail and the restore refuse to restart sshd. Both restart
  paths (plain restart and socket-switch revert) are covered by the one
  check.
- `sshb-rollback` on the RedHat family now runs `restorecon` on the
  restored `sshd_config` and `sshd_config.d`. `cp -a` kept the backup
  copy's SELinux label, so confined sshd could not read its configuration
  after a rollback ("sshd_config: Permission denied") and stayed down on
  Rocky and Alma 9 and 10, while `sshd -t` (run unconfined) still passed.
- sshd is no longer restarted by a handler. The `restart ssh` handler fired
  from the final `flush_handlers` even when arming the rollback timer had
  failed, restarting sshd on a new configuration with no safety net. The
  restart now happens only in `tasks/apply.yml`, after the timer is armed,
  and never in check mode.
- The `Include <sshd_config.d>/*.conf` line is now added to `sshd_config`
  after the backup and after the rollback script is installed (it used to
  be written in preflight, before the backup, so a rollback could not
  remove it). A run that only adds the Include now arms the rollback timer
  and proves a fresh login too.
- A retry can no longer redirect a pending rollback. The role now fails
  before taking a backup or repointing `LATEST` while an earlier
  `sshb-rollback` timer is still armed or running, and never stops or
  resets that timer. New timers are armed with the immutable snapshot
  directory as an argument, and `sshb-rollback` restores from that path
  (it must be a year-named directory directly under `sshb_backup_root`
  holding `sshd_config` and `sshd_config.d`). Running the script by hand
  without an argument still uses `LATEST`.
- `sshb-rollback` on the RedHat family treats `restorecon` as mandatory
  when SELinux is Enforcing: it relabels the backup copy first and exits
  non-zero, without touching live files, if that fails or `restorecon` is
  missing; a failed relabel of the restored files also exits non-zero and
  does not restart sshd. In Permissive mode a failure only warns.
- The role now fails if the rollback timer is no longer armed (or the
  rollback is running) after the fresh-login proof, instead of disarming
  and reporting success for a configuration the rollback may have already
  replaced.
- The `sshb-rollback` ssh.socket revert starts `ssh.service` again when
  enabling or starting `ssh.socket` fails after the service was stopped, so
  the host keeps an SSH listener; it logs `systemctl status` for both units
  and exits non-zero.
- `sshb_auto_reboot` on the RedHat family now installs the package that
  provides `needs-restarting`, which none of the supported images ship by
  default: `yum-utils` on Rocky/Alma 9 and 10, `dnf-utils` on Amazon Linux
  2023 (both from the distro's stock repos; verified with `dnf provides` on
  the rockylinux9, rockylinux10, almalinux10, and amazonlinux:2023 images).
  The install runs only when the opt-in is on, so the default path still adds
  no package. Molecule verifies the provider stays absent on the default
  converge and is present (with the auto-reboot timer enabled) after a
  converge with `sshb_auto_reboot: true` on the RedHat family.
- fail2ban is now configured and started while the rollback timer is armed,
  before the fresh-login proof, instead of after the disarm. A bad jail or
  a ban of the controller used to cut SSH with nothing to roll it back. The
  backup snapshot now records the jail, and whether fail2ban was active and
  enabled; `sshb-rollback` restores or removes the jail, unbans all
  addresses, and restarts (or stops) fail2ban from it. There is no
  `restart fail2ban` handler any more, and a jail change alone now arms the
  timer. Behaviour with `sshb_fail2ban_enabled: false` is unchanged.
- Molecule `proxmox` scenario: the banner wait in `create.yml` now uses
  `ignore_errors: true` instead of `failed_when: false`, so the reboot-once
  fallback actually triggers (Ubuntu 26.04 first-boot NIC rename race).
- EL 9: create the dnf-automatic timer drop-in directory before writing
  the drop-in.
- Create `/etc/ansible/facts.d` when the host does not have it.
- Arm the rollback timer before the socket switch, with the socket state
  backed up so a mid-switch failure self-restores socket activation.
- Read gathered facts through `ansible_facts[...]` instead of the
  deprecated injected `ansible_*` variables.
