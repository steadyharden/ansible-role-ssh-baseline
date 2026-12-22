#!/usr/bin/env bash
# Offline check (no Docker, no VM, no root, no real host) for restore-path
# hardening in templates/sshb-rollback.sh.j2:
#   1. Manual ssh.socket restore when a saved regular drop-in's live destination
#      is now a symlink to another regular file (and sibling socket-service
#      restore): target file is NOT modified, live destination becomes the saved
#      entry, and the pre-restore archive keeps both the symlink (replaced/) and
#      the target's previous contents (replaced-targets/) listed in MANIFEST.
#      Also verifies idempotence across repeated restores.
#   2. Dangling symlink at the destination (and symlinked parent directory):
#      restore succeeds cleanly, dangling target is not created, symlinked
#      parent directory target is untouched.
#   3. Normal restore (both automatic --timer and manual) preserves behavior,
#      unrelated files, directory mode attributes, and archives no
#      replaced-targets when no symlink is displaced.
#   4. Conflicting live real directories (at saved regular-file and symlink
#      destinations) and conflicting regular files (at saved directory
#      destinations) are moved aside to unique *.sshb-displaced.* siblings
#      instead of deleted, archived recursively (without following symlinks)
#      on manual restores, and left intact if moving aside fails.
#   5. Restore-path command failures (revert_socket socket/service-link copies,
#      restore_config staging/swap, fail2ban jail removal, service_fallback rm,
#      conflicting-entry displacement) emit only generic step labels, never raw
#      cp/mv/rm diagnostics naming site-defined paths.
#
# Usage: molecule/offline/restore_hardening_check.sh [TEMPLATE]
# Needs: python3 with jinja2 and PyYAML.
set -eu
here="$(cd "$(dirname "$0")/../.." && pwd)"
tpl="${1:-${here}/templates/sshb-rollback.sh.j2}"
py="${PYTHON:-}"
if [[ -z "${py}" ]]; then
  if command -v ansible-playbook >/dev/null 2>&1; then
    py="$(head -1 "$(command -v ansible-playbook)" | sed 's/^#![[:space:]]*//')"
  fi
fi
if [[ -z "${py}" || ! -x "${py}" ]]; then
  py="$(command -v python3)"
fi

work="$(mktemp -d)"
banner_pid=""
# shellcheck disable=SC2329
cleanup() {
  if [[ -n "${banner_pid}" ]]; then
    kill "${banner_pid}" >/dev/null 2>&1 || true
    wait "${banner_pid}" >/dev/null 2>&1 || true
  fi
  rm -rf -- "${work}"
}
trap cleanup EXIT

mkdir -p \
  "${work}/backups" \
  "${work}/shim" \
  "${work}/state" \
  "${work}/ssh/sshd_config.d" \
  "${work}/etc/systemd/system/ssh.socket.d" \
  "${work}/etc/systemd/system/sockets.target.wants" \
  "${work}/etc/systemd/system/sshb-test.target.wants" \
  "${work}/etc/systemd/system/ssh.service.requires" \
  "${work}/fail2ban" \
  "${work}/site" \
  "${work}/run/sshd"

# Start a tiny local TCP server that sends an SSH banner so wait_listener
# exercises the real banner check without root or port 22.
"${py}" -u - "${work}/state/port" <<'PY' &
import socket, sys
port_file = sys.argv[1]
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", 0))
srv.listen(16)
with open(port_file, "w") as f:
    f.write(str(srv.getsockname()[1]))
while True:
    try:
        conn, _ = srv.accept()
        conn.sendall(b"SSH-2.0-OpenSSH_9.6_offline_test\r\n")
        conn.close()
    except OSError:
        break
PY
banner_pid=$!
for _ in $(seq 1 50); do
  [[ -s "${work}/state/port" ]] && break
  sleep 0.05
done
test_port="$(cat "${work}/state/port")"

# Render the template with our temp paths.
"${py}" -I - "${tpl}" "${here}" "${work}" "${test_port}" > "${work}/script" <<'PY'
import os, sys, yaml, jinja2
tpl, here, work, port = sys.argv[1:5]
v = {}
for f in ("defaults/main.yml", "vars/Debian.yml"):
    v.update(yaml.safe_load(open(f"{here}/{f}")) or {})
v.update(
    sshb_backup_root=f"{work}/backups",
    sshb_sshd_config=f"{work}/ssh/sshd_config",
    sshb_sshd_config_d=f"{work}/ssh/sshd_config.d",
    sshb_port=int(port),
    ansible_facts={"os_family": "Debian"},
)
env = jinja2.Environment(undefined=jinja2.Undefined, keep_trailing_newline=True)
env.filters.update(relpath=os.path.relpath, dirname=os.path.dirname, basename=os.path.basename)
print(env.from_string(open(tpl).read()).render(**v), end="")
PY

# Point the test copy at our temp directories and stubbed PATH.
"${py}" - "${work}/script" "${work}" <<'PY'
import sys
path, work = sys.argv[1:3]
txt = open(path).read()
txt = txt.replace("\nPATH=", f"\nPATH={work}/shim:", 1)
txt = txt.replace('self="/usr/local/sbin/sshb-rollback"', f'self="{work}/script"', 1)
txt = txt.replace('jail="/etc/fail2ban/jail.d/steadyharden.local"', f'jail="{work}/fail2ban/steadyharden.local"', 1)
txt = txt.replace('systemd_dir="/etc/systemd/system"', f'systemd_dir="{work}/etc/systemd/system"', 1)
txt = txt.replace('make_privsep_dir /run/sshd', f'make_privsep_dir "{work}/run/sshd"', 1)
open(path, "w").write(txt)
PY

# GNU shims for macOS if needed.
for pair in "realpath:grealpath" "cp:gcp" "mktemp:gmktemp" "timeout:gtimeout" "stat:gstat"; do
  n="${pair%%:*}"; g="${pair##*:}"
  if [[ "$(uname)" == "Darwin" ]]; then ln -s "$(command -v "${g}")" "${work}/shim/${n}"; fi
done

printf '#!/bin/sh\nexit 0\n' > "${work}/shim/flock"
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/sync"
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/sshd"
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/systemd-tmpfiles"

cat > "${work}/shim/ss" <<SH
#!/bin/sh
echo "LISTEN 0 128 127.0.0.1:${test_port} 0.0.0.0:* users:((\"sshd\",pid=1,fd=3))"
exit 0
SH

cat > "${work}/shim/systemd-run" <<SH
#!/bin/sh
for a in "\$@"; do
  case "\$a" in
    --description=*) printf '%s' "\${a#--description=}" > "${work}/state/desc" ;;
  esac
done
exit 0
SH

cat > "${work}/shim/systemctl" <<SH
#!/bin/sh
if [ -e "${work}/state/fail_socket_start" ]; then
  case "\$*" in
    "start ssh.socket") exit 1 ;;
  esac
fi
case "\$*" in
  *ActiveState*) [ -e "${work}/state/desc" ] && echo active || echo inactive ;;
  *SubState*) [ -e "${work}/state/desc" ] && echo waiting || echo dead ;;
  *Description*) cat "${work}/state/desc" 2>/dev/null ;;
  "is-active ssh.socket") echo active; exit 0 ;;
  "is-active ssh.service") echo active; exit 0 ;;
  "is-active sshb-rollback.service") echo inactive; exit 3 ;;
  is-active*) echo inactive; exit 3 ;;
  is-failed*) echo inactive; exit 1 ;;
  "is-enabled ssh.socket") echo enabled; exit 0 ;;
  is-enabled*) echo disabled; exit 1 ;;
  "cat fail2ban.service") exit 1 ;;
esac
exit 0
SH

chmod +x "${work}"/shim/* "${work}/script"

S="${work}/script"
sysd="${work}/etc/systemd/system"
fail=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; fail=1; }

# Prepare baseline SSH config and socket artifacts before snapshot.
printf 'Include %s/ssh/sshd_config.d/*.conf\nPort %s\n' "${work}" "${test_port}" > "${work}/ssh/sshd_config"
printf 'PermitRootLogin no\n' > "${work}/ssh/sshd_config.d/00-steadyharden.conf"
printf '# saved drop-in\nListenStream=%s\n' "${test_port}" > "${sysd}/ssh.socket.d/override.conf"
chmod 0750 "${sysd}/ssh.socket.d"
ln -s /usr/lib/systemd/system/ssh.socket "${sysd}/sockets.target.wants/ssh.socket"
ln -s /usr/lib/systemd/system/ssh.service "${sysd}/sshb-test.target.wants/ssh.service"

# Take a real --begin --socket snapshot.
out="$("${S}" --begin --seconds 60 --socket 2>&1)" || { echo "${out}"; bad "--begin --socket failed"; exit 1; }
snap="${out##*SNAPSHOT=}"
snap="$(printf '%s' "${snap}" | head -1)"
if [[ -d "${snap}" && -f "${snap}/COMPLETE" && -f "${snap}/socket-switched" ]]; then
  ok "created baseline --socket snapshot"
else
  bad "snapshot incomplete: ${snap}"
  exit 1
fi

latest_prerestore() {
  find "${work}/backups" -maxdepth 1 -name 'pre-restore-*' -print 2>/dev/null | sort | tail -n 1
}

# ---------------------------------------------------------------------------
# TEST 1: Saved regular drop-in whose live destination is now a symlink to
# another regular file (+ sibling socket-service symlink target), manual
# restore + idempotence.
# ---------------------------------------------------------------------------
printf '# precious operator file\n' > "${work}/site/victim.conf"
printf '# precious service target\n' > "${work}/site/service-target.conf"
victim_real="$(realpath -e -- "${work}/site/victim.conf")"
svc_target_real="$(realpath -e -- "${work}/site/service-target.conf")"

rm -f -- "${sysd}/ssh.socket.d/override.conf" "${sysd}/sshb-test.target.wants/ssh.service"
ln -s "${work}/site/victim.conf" "${sysd}/ssh.socket.d/override.conf"
ln -s "${work}/site/service-target.conf" "${sysd}/sshb-test.target.wants/ssh.service"
chmod 0700 "${sysd}/ssh.socket.d"

rm -f -- "${snap}/ROLLBACK_STARTED" "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
if out="$("${S}" "${snap}" 2>&1)"; then
  ok "test 1: manual restore succeeded with symlinked drop-in destination"
else
  bad "test 1: manual restore failed: ${out}"
fi

if [[ -f "${work}/site/victim.conf" && "$(cat "${work}/site/victim.conf")" == "# precious operator file" ]]; then
  ok "test 1: symlink target file was NOT modified"
else
  bad "test 1: symlink target file was modified or lost"
fi

if [[ -f "${work}/site/service-target.conf" && "$(cat "${work}/site/service-target.conf")" == "# precious service target" ]]; then
  ok "test 1: sibling socket-service symlink target was NOT modified"
else
  bad "test 1: sibling socket-service symlink target was modified or lost"
fi

if [[ -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
      && "$(cat "${sysd}/ssh.socket.d/override.conf")" == $'# saved drop-in\nListenStream='"${test_port}" ]]; then
  ok "test 1: live drop-in destination became the saved regular file"
else
  bad "test 1: live drop-in destination is wrong"
fi

if [[ -L "${sysd}/sshb-test.target.wants/ssh.service" \
      && "$(readlink -- "${sysd}/sshb-test.target.wants/ssh.service")" == "/usr/lib/systemd/system/ssh.service" ]]; then
  ok "test 1: live service enablement link restored as saved symlink"
else
  bad "test 1: live service enablement link is wrong"
fi

if [[ "$(stat -c '%a' "${sysd}/ssh.socket.d")" == "750" ]]; then
  ok "test 1: saved directory mode (0750) restored"
else
  bad "test 1: directory mode was $(stat -c '%a' "${sysd}/ssh.socket.d"), expected 750"
fi

arch1="$(latest_prerestore)"
if [[ -n "${arch1}" && -d "${arch1}" && "$(stat -c '%a' "${arch1}")" == "700" && "$(stat -c '%a' "${arch1}/MANIFEST")" == "600" ]]; then
  ok "test 1: pre-restore archive and MANIFEST created with 0700/0600"
else
  bad "test 1: pre-restore archive missing or wrong mode (${arch1})"
fi

rep_link="${arch1}/replaced${sysd}/ssh.socket.d/override.conf"
rep_tgt="${arch1}/replaced-targets${victim_real}"
rep_svc_link="${arch1}/replaced${sysd}/sshb-test.target.wants/ssh.service"
rep_svc_tgt="${arch1}/replaced-targets${svc_target_real}"

if [[ -L "${rep_link}" && "$(readlink -- "${rep_link}")" == "${work}/site/victim.conf" ]] \
   && grep -qxF "replaced${sysd}/ssh.socket.d/override.conf" "${arch1}/MANIFEST"; then
  ok "test 1: pre-restore archive kept drop-in symlink as link and listed it in MANIFEST"
else
  bad "test 1: pre-restore archive missing drop-in symlink or MANIFEST entry"
fi

if [[ -f "${rep_tgt}" && ! -L "${rep_tgt}" && "$(cat "${rep_tgt}")" == "# precious operator file" ]] \
   && grep -qxF "replaced-targets${victim_real}" "${arch1}/MANIFEST"; then
  ok "test 1: pre-restore archive kept drop-in symlink target contents and listed it in MANIFEST"
else
  bad "test 1: pre-restore archive missing drop-in symlink target contents or MANIFEST entry"
fi

if [[ -L "${rep_svc_link}" && "$(readlink -- "${rep_svc_link}")" == "${work}/site/service-target.conf" ]] \
   && [[ -f "${rep_svc_tgt}" && ! -L "${rep_svc_tgt}" && "$(cat "${rep_svc_tgt}")" == "# precious service target" ]] \
   && grep -qxF "replaced-targets${svc_target_real}" "${arch1}/MANIFEST"; then
  ok "test 1: pre-restore archive kept sibling service-link symlink and target contents"
else
  bad "test 1: pre-restore archive missing sibling service-link symlink or target contents"
fi

# Idempotence: run manual restore a second time.
if out="$("${S}" "${snap}" 2>&1)"; then
  if [[ -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
        && -L "${sysd}/sshb-test.target.wants/ssh.service" \
        && "$(stat -c '%a' "${sysd}/ssh.socket.d")" == "750" \
        && "$(cat "${work}/site/victim.conf")" == "# precious operator file" ]]; then
    ok "test 1: repeated restore is idempotent"
  else
    bad "test 1: repeated restore altered live state"
  fi
else
  bad "test 1: repeated restore failed: ${out}"
fi
rm -rf -- "${work}/backups"/pre-restore-*

# ---------------------------------------------------------------------------
# TEST 2: Dangling symlink at destination AND symlinked parent directory.
# ---------------------------------------------------------------------------
rm -f -- "${sysd}/ssh.socket.d/override.conf"
ln -s "${work}/site/does-not-exist.conf" "${sysd}/ssh.socket.d/override.conf"

if out="$("${S}" "${snap}" 2>&1)"; then
  ok "test 2a: manual restore succeeded with dangling symlink at destination"
else
  bad "test 2a: manual restore failed on dangling symlink: ${out}"
fi

if [[ ! -e "${work}/site/does-not-exist.conf" && ! -L "${work}/site/does-not-exist.conf" \
      && -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" ]]; then
  ok "test 2a: dangling target was NOT created and saved file was restored"
else
  bad "test 2a: dangling symlink handling failed"
fi

arch2a="$(latest_prerestore)"
if [[ -L "${arch2a}/replaced${sysd}/ssh.socket.d/override.conf" \
      && "$(readlink -- "${arch2a}/replaced${sysd}/ssh.socket.d/override.conf")" == "${work}/site/does-not-exist.conf" ]] \
   && grep -qxF "replaced${sysd}/ssh.socket.d/override.conf" "${arch2a}/MANIFEST"; then
  ok "test 2a: dangling symlink archived as link in replaced/ and MANIFEST"
else
  bad "test 2a: dangling symlink not properly archived"
fi
rm -rf -- "${work}/backups"/pre-restore-*

# Test 2b: symlinked parent directory ssh.socket.d -> site/alt-dir.
mkdir -p "${work}/site/alt-dir"
printf '# alt dir override\n' > "${work}/site/alt-dir/override.conf"
printf '# alt dir extra\n' > "${work}/site/alt-dir/extra.conf"
rm -rf -- "${sysd}/ssh.socket.d"
ln -s "${work}/site/alt-dir" "${sysd}/ssh.socket.d"

if out="$("${S}" "${snap}" 2>&1)"; then
  ok "test 2b: manual restore succeeded with symlinked parent directory"
else
  bad "test 2b: manual restore failed on symlinked parent directory: ${out}"
fi

if [[ -d "${sysd}/ssh.socket.d" && ! -L "${sysd}/ssh.socket.d" \
      && -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
      && "$(cat "${work}/site/alt-dir/override.conf")" == "# alt dir override" \
      && "$(cat "${work}/site/alt-dir/extra.conf")" == "# alt dir extra" ]]; then
  ok "test 2b: symlinked parent dir replaced by real dir; alt-dir contents untouched"
else
  bad "test 2b: symlinked parent dir handling failed"
fi

arch2b="$(latest_prerestore)"
if [[ -L "${arch2b}/replaced${sysd}/ssh.socket.d" ]] \
   && grep -qxF "replaced${sysd}/ssh.socket.d" "${arch2b}/MANIFEST"; then
  ok "test 2b: symlinked parent directory archived as link in replaced/"
else
  bad "test 2b: symlinked parent directory not archived properly"
fi
rm -rf -- "${work}/backups"/pre-restore-*

# Test 2c: symlink to non-regular targets (/dev/null and a directory).
rm -f -- "${sysd}/ssh.socket.d/override.conf"
ln -s /dev/null "${sysd}/ssh.socket.d/override.conf"
if out="$("${S}" "${snap}" 2>&1)"; then
  arch2c="$(latest_prerestore)"
  if [[ -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
        && -L "${arch2c}/replaced${sysd}/ssh.socket.d/override.conf" \
        && ! -e "${arch2c}/replaced-targets/dev/null" ]]; then
    ok "test 2c: symlink to /dev/null replaced safely and target not copied"
  else
    bad "test 2c: symlink to /dev/null state mismatch"
  fi
else
  bad "test 2c: manual restore failed on symlink to /dev/null: ${out}"
fi
rm -rf -- "${work}/backups"/pre-restore-*

rm -f -- "${sysd}/ssh.socket.d/override.conf"
ln -s "${work}/site/alt-dir" "${sysd}/ssh.socket.d/override.conf"
if out="$("${S}" "${snap}" 2>&1)"; then
  arch2d="$(latest_prerestore)"
  if [[ -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
        && -d "${work}/site/alt-dir" && "$(cat "${work}/site/alt-dir/extra.conf")" == "# alt dir extra" \
        && -L "${arch2d}/replaced${sysd}/ssh.socket.d/override.conf" \
        && ! -e "${arch2d}/replaced-targets${work}/site/alt-dir" ]]; then
    ok "test 2d: symlink to directory replaced safely without removing target directory"
  else
    bad "test 2d: symlink to directory state mismatch"
  fi
else
  bad "test 2d: manual restore failed on symlink to directory: ${out}"
fi
rm -rf -- "${work}/backups"/pre-restore-*

# ---------------------------------------------------------------------------
# TEST 3: Normal restore (automatic --timer and manual) unchanged.
# ---------------------------------------------------------------------------
printf '# modified regular drop-in\n' > "${sysd}/ssh.socket.d/override.conf"
printf '# unrelated site drop-in\n' > "${sysd}/ssh.socket.d/site-extra.conf"
ln -sf /usr/lib/systemd/system/other.socket "${sysd}/sockets.target.wants/other.socket"
rm -f -- "${sysd}/sshb-test.target.wants/ssh.service"
printf 'regular-marker\n' > "${sysd}/sshb-test.target.wants/ssh.service"

# Automatic timer rollback: must restore without creating pre-restore archive.
rm -f -- "${snap}/ROLLBACK_STARTED" "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
if out="$("${S}" --timer "${snap}" 2>&1)"; then
  ok "test 3a: automatic --timer restore succeeded"
else
  bad "test 3a: automatic --timer restore failed: ${out}"
fi

if [[ -z "$(latest_prerestore)" \
      && "$(cat "${sysd}/ssh.socket.d/override.conf")" == $'# saved drop-in\nListenStream='"${test_port}" \
      && "$(cat "${sysd}/ssh.socket.d/site-extra.conf")" == "# unrelated site drop-in" \
      && -L "${sysd}/sockets.target.wants/other.socket" \
      && -L "${sysd}/sshb-test.target.wants/ssh.service" \
      && "$(stat -c '%a' "${sysd}/ssh.socket.d")" == "750" ]]; then
  ok "test 3a: --timer restore restored saved files/links, kept unrelated files, no pre-restore archive"
else
  bad "test 3a: --timer restore state mismatch"
fi

# Normal manual restore (no symlinks at replaced destinations).
printf '# modified regular drop-in 2\n' > "${sysd}/ssh.socket.d/override.conf"
rm -f -- "${sysd}/sockets.target.wants/ssh.socket" "${sysd}/sshb-test.target.wants/ssh.service"
printf 'regular-marker-2\n' > "${sysd}/sshb-test.target.wants/ssh.service"

if out="$("${S}" "${snap}" 2>&1)"; then
  ok "test 3b: normal manual restore succeeded"
else
  bad "test 3b: normal manual restore failed: ${out}"
fi

arch3b="$(latest_prerestore)"
if [[ -f "${arch3b}/replaced${sysd}/ssh.socket.d/override.conf" \
      && "$(cat "${arch3b}/replaced${sysd}/ssh.socket.d/override.conf")" == "# modified regular drop-in 2" \
      && -f "${arch3b}/replaced${sysd}/sshb-test.target.wants/ssh.service" \
      && "$(cat "${arch3b}/replaced${sysd}/sshb-test.target.wants/ssh.service")" == "regular-marker-2" \
      && ! -e "${arch3b}/replaced-targets" ]]; then
  ok "test 3b: normal manual restore archived replaced regular files with no replaced-targets/"
else
  bad "test 3b: normal manual restore archive mismatch"
fi
rm -rf -- "${work}/backups"/pre-restore-*

# ---------------------------------------------------------------------------
# TEST 4: Conflicting live real directories and regular files are moved aside
# (never deleted) and archived recursively on manual restore.
# ---------------------------------------------------------------------------
# 4a: Manual restore with a live real directory at a saved regular-file
# destination AND a live real directory at a saved symlink destination.
rm -rf -- "${sysd}/ssh.socket.d/override.conf" "${sysd}/sshb-test.target.wants/ssh.service"
mkdir -p "${sysd}/ssh.socket.d/override.conf" "${sysd}/sshb-test.target.wants/ssh.service"
printf 'keep this operator file\n' > "${sysd}/ssh.socket.d/override.conf/operator-note.txt"
ln -s "${work}/site/victim.conf" "${sysd}/ssh.socket.d/override.conf/nested-link"
printf 'keep this service dir file\n' > "${sysd}/sshb-test.target.wants/ssh.service/service-note.txt"

if out="$("${S}" "${snap}" 2>&1)"; then
  ok "test 4a: manual restore succeeded with conflicting real directories"
else
  bad "test 4a: manual restore failed with conflicting real directories: ${out}"
fi

disp_dropin="$(find "${sysd}/ssh.socket.d" -maxdepth 1 -name 'override.conf.sshb-displaced.*' -print | sort | tail -n 1)"
disp_svc="$(find "${sysd}/sshb-test.target.wants" -maxdepth 1 -name 'ssh.service.sshb-displaced.*' -print | sort | tail -n 1)"
arch4a="$(latest_prerestore)"

if [[ -n "${disp_dropin}" && -d "${disp_dropin}" \
      && "$(cat "${disp_dropin}/operator-note.txt" 2>/dev/null || true)" == "keep this operator file" \
      && -L "${disp_dropin}/nested-link" \
      && -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" ]] \
   && printf '%s\n' "${out}" | grep -qF "WARN: a conflicting entry at a systemd restore destination was moved aside (not deleted)."; then
  ok "test 4a: conflicting dir at saved regular drop-in was moved aside intact and drop-in restored"
else
  bad "test 4a: conflicting dir at saved regular drop-in was not preserved properly"
fi

if [[ -n "${disp_svc}" && -d "${disp_svc}" \
      && "$(cat "${disp_svc}/service-note.txt" 2>/dev/null || true)" == "keep this service dir file" \
      && -L "${sysd}/sshb-test.target.wants/ssh.service" ]]; then
  ok "test 4a: conflicting dir at saved symlink was moved aside intact and symlink restored"
else
  bad "test 4a: conflicting dir at saved symlink was not preserved properly"
fi

if [[ -n "${arch4a}" \
      && -d "${arch4a}/replaced${sysd}/ssh.socket.d/override.conf" \
      && "$(cat "${arch4a}/replaced${sysd}/ssh.socket.d/override.conf/operator-note.txt" 2>/dev/null || true)" == "keep this operator file" \
      && -L "${arch4a}/replaced${sysd}/ssh.socket.d/override.conf/nested-link" \
      && -d "${arch4a}/replaced${sysd}/sshb-test.target.wants/ssh.service" \
      && "$(cat "${arch4a}/replaced${sysd}/sshb-test.target.wants/ssh.service/service-note.txt" 2>/dev/null || true)" == "keep this service dir file" ]] \
   && grep -qxF "replaced${sysd}/ssh.socket.d/override.conf" "${arch4a}/MANIFEST" \
   && grep -qxF "replaced${sysd}/sshb-test.target.wants/ssh.service" "${arch4a}/MANIFEST"; then
  ok "test 4a: manual pre-restore archive kept both conflicting directories recursively (symlinks preserved)"
else
  bad "test 4a: manual pre-restore archive missed conflicting directory contents or MANIFEST entries"
fi
rm -rf -- "${disp_dropin}" "${disp_svc}" "${work}/backups"/pre-restore-*

# 4b: Automatic --timer restore with conflicting real directories (no pre-restore archive).
rm -rf -- "${sysd}/ssh.socket.d/override.conf" "${sysd}/sshb-test.target.wants/ssh.service"
mkdir -p "${sysd}/ssh.socket.d/override.conf" "${sysd}/sshb-test.target.wants/ssh.service"
printf 'timer operator file\n' > "${sysd}/ssh.socket.d/override.conf/timer-note.txt"
printf 'timer service file\n' > "${sysd}/sshb-test.target.wants/ssh.service/timer-svc.txt"
rm -f -- "${snap}/ROLLBACK_STARTED" "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"

if out="$("${S}" --timer "${snap}" 2>&1)"; then
  disp_dropin="$(find "${sysd}/ssh.socket.d" -maxdepth 1 -name 'override.conf.sshb-displaced.*' -print | sort | tail -n 1)"
  disp_svc="$(find "${sysd}/sshb-test.target.wants" -maxdepth 1 -name 'ssh.service.sshb-displaced.*' -print | sort | tail -n 1)"
  if [[ -n "${disp_dropin}" && "$(cat "${disp_dropin}/timer-note.txt" 2>/dev/null || true)" == "timer operator file" \
        && -n "${disp_svc}" && "$(cat "${disp_svc}/timer-svc.txt" 2>/dev/null || true)" == "timer service file" \
        && -f "${sysd}/ssh.socket.d/override.conf" && ! -L "${sysd}/ssh.socket.d/override.conf" \
        && -L "${sysd}/sshb-test.target.wants/ssh.service" ]]; then
    ok "test 4b: --timer restore moved both conflicting directories aside intact"
  else
    bad "test 4b: --timer restore failed to preserve conflicting directories"
  fi
  rm -rf -- "${disp_dropin}" "${disp_svc}"
else
  bad "test 4b: --timer restore failed with conflicting directories: ${out}"
fi

# 4c: Conflicting live regular file where snapshot holds a directory (ssh.socket.d).
rm -rf -- "${sysd}/ssh.socket.d"
printf 'operator regular file at dir path\n' > "${sysd}/ssh.socket.d"
if out="$("${S}" "${snap}" 2>&1)"; then
  disp_dirfile="$(find "${sysd}" -maxdepth 1 -name 'ssh.socket.d.sshb-displaced.*' -print | sort | tail -n 1)"
  arch4c="$(latest_prerestore)"
  if [[ -n "${disp_dirfile}" && -f "${disp_dirfile}" \
        && "$(cat "${disp_dirfile}")" == "operator regular file at dir path" \
        && -d "${sysd}/ssh.socket.d" && ! -L "${sysd}/ssh.socket.d" \
        && -f "${sysd}/ssh.socket.d/override.conf" \
        && -f "${arch4c}/replaced${sysd}/ssh.socket.d" ]] \
     && grep -qxF "replaced${sysd}/ssh.socket.d" "${arch4c}/MANIFEST"; then
    ok "test 4c: conflicting regular file at saved dir path moved aside and archived"
  else
    bad "test 4c: conflicting regular file at saved dir path not preserved"
  fi
  rm -rf -- "${disp_dirfile}" "${work}/backups"/pre-restore-*
else
  bad "test 4c: manual restore failed with conflicting file at dir path: ${out}"
fi

# ---------------------------------------------------------------------------
# TEST 5: Restore-path command failures emit only generic labels, never raw
# cp/mv/rm diagnostics naming site-defined paths (Limitation B).
# ---------------------------------------------------------------------------
real_cp="$(command -v cp)"
real_mv="$(command -v mv)"
real_rm="$(command -v rm)"

# Add a site-defined secret filename into the snapshot's socket tree,
# socket-service tree, and sshd_config.d so any raw tool diagnostic would leak it.
printf '# secret dropin\n' > "${snap}/socket${sysd}/ssh.socket.d/SITE_SECRET_DROPIN_98765.conf"
ln -s /usr/lib/systemd/system/ssh.service "${snap}/socket-service${sysd}/sshb-test.target.wants/SITE_SECRET_LINK_54321.service"
printf '# secret sshd dropin\n' > "${snap}/sshd_config.d/SITE_SECRET_SSHD_11111.conf"

# Helper to install a failing shim that emits raw stderr naming arguments.
install_fail_shim() {
  local tool="$1" real_bin="$2" match="$3" diag="$4"
  cat > "${work}/shim/${tool}" <<SH
#!/bin/sh
for a in "\$@"; do
  case "\$a" in
    *${match}*)
      echo "${tool}: ${diag}: '\$a': Permission denied" >&2
      exit 1
      ;;
  esac
done
exec "${real_bin}" "\$@"
SH
  chmod +x "${work}/shim/${tool}"
}

# 5a: revert_socket socket restore cp failure.
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
install_fail_shim cp "${real_cp}" "SITE_SECRET_DROPIN_98765.conf" "cannot create regular file"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/cp"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: restoring the socket drop-ins and links failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_DROPIN_98765.conf" \
   && ! printf '%s\n' "${out}" | grep -qF "cannot create regular file"; then
  ok "test 5a: socket restore cp failure emits generic label only (no raw path)"
else
  bad "test 5a: socket restore cp failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5b: revert_socket service-link restore cp failure.
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
install_fail_shim cp "${real_cp}" "SITE_SECRET_LINK_54321.service" "cannot create symbolic link"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/cp"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: restoring the service enablement links failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_LINK_54321.service" \
   && ! printf '%s\n' "${out}" | grep -qF "cannot create symbolic link"; then
  ok "test 5b: service-link restore cp failure emits generic label only (no raw path)"
else
  bad "test 5b: service-link restore cp failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5c: restore_config staging cp -a failure on sshd_config.d.
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
install_fail_shim cp "${real_cp}" "${snap}/sshd_config.d" "cannot copy SITE_SECRET_SSHD_11111.conf"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/cp"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: staging the snapshot sshd drop-in directory failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_SSHD_11111.conf"; then
  ok "test 5c: restore_config staging cp failure emits generic label only"
else
  bad "test 5c: restore_config staging cp failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5d: restore_config mv -T failure moving live sshd_config.d aside.
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
install_fail_shim mv "${real_mv}" "sshd_config.d" "cannot move SITE_SECRET_MV_DIAG"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/mv"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: moving the live sshd drop-in directory aside failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_MV_DIAG"; then
  ok "test 5d: restore_config mv failure emits generic label only"
else
  bad "test 5d: restore_config mv failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5e: restore_fail2ban jail removal rm -f failure.
mkdir -p "${snap}/fail2ban"
: > "${snap}/fail2ban/recorded"
rm -f -- "${snap}/fail2ban/steadyharden.local"
printf '[sshd]\nenabled = true\n' > "${work}/fail2ban/steadyharden.local"
install_fail_shim rm "${real_rm}" "steadyharden.local" "cannot remove SITE_SECRET_JAIL_RM_DIAG"
out="$(SSHB_INTERNAL=1 "${S}" --restore-fail2ban "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/rm"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: removing the fail2ban jail failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_JAIL_RM_DIAG"; then
  ok "test 5e: fail2ban jail rm failure emits generic label only"
else
  bad "test 5e: fail2ban jail rm failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5f: service_fallback rm -f failure when start ssh.socket fails.
rm -rf -- "${snap}/fail2ban"
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
: > "${work}/state/fail_socket_start"
install_fail_shim rm "${real_rm}" "ssh.service.requires/ssh.socket" "cannot remove SITE_SECRET_FALLBACK_RM_DIAG"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/rm" "${work}/state/fail_socket_start"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: removing the socket requires link failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_FALLBACK_RM_DIAG"; then
  ok "test 5f: service_fallback rm failure emits generic label only"
else
  bad "test 5f: service_fallback rm failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5g: restore_config copy of live sshd_config to trash fails.
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
rm -rf -- "${work}/ssh/.sshb-restore"
install_fail_shim cp "${real_cp}" "${work}/ssh/sshd_config" "cannot copy SITE_SECRET_LIVE_CONF_DIAG"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/cp"
if printf '%s\n' "${out}" | grep -qF "sshb-rollback: copying the live sshd configuration failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_LIVE_CONF_DIAG"; then
  ok "test 5g: restore_config live sshd_config cp failure emits generic label only"
else
  bad "test 5g: restore_config live sshd_config cp failure leaked diagnostics or lacked generic label"
  echo "${out}"
fi

# 5h: Failed move-aside on conflicting live directory leaves it intact with generic error.
rm -rf -- "${sysd}/ssh.socket.d/override.conf"
mkdir -p "${sysd}/ssh.socket.d/override.conf"
printf 'precious-untouched\n' > "${sysd}/ssh.socket.d/override.conf/must-not-delete.txt"
rm -f -- "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
install_fail_shim mv "${real_mv}" "sshb-displaced" "cannot move SITE_SECRET_DISPLACE_DIAG"
out="$("${S}" --timer "${snap}" 2>&1 || true)"
rm -f -- "${work}/shim/mv"
if [[ -d "${sysd}/ssh.socket.d/override.conf" \
      && "$(cat "${sysd}/ssh.socket.d/override.conf/must-not-delete.txt" 2>/dev/null || true)" == "precious-untouched" ]] \
   && printf '%s\n' "${out}" | grep -qF "ERROR: could not move a conflicting entry aside during systemd restore; leaving it in place." \
   && printf '%s\n' "${out}" | grep -qF "sshb-rollback: restoring the socket drop-ins and links failed (exit 1)" \
   && ! printf '%s\n' "${out}" | grep -qF "SITE_SECRET_DISPLACE_DIAG"; then
  ok "test 5h: failed displace leaves conflicting directory untouched with generic error only"
else
  bad "test 5h: failed displace did not preserve directory or leaked raw diagnostics"
  echo "${out}"
fi

exit "${fail}"
