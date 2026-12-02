#!/usr/bin/env bash
# Offline check (no Docker, no VM, no root, no real host): sshb_backup_root is a
# SYMLINK, and the ACTIVE write (--begin) must agree with the comparisons made by
# --check, --status, --timer and --boot. Runs the rendered sshb-rollback script
# against stubbed systemctl/systemd-run/sshd in a temp dir.
#
# Usage: molecule/offline/symlink_root_check.sh [TEMPLATE]
#   TEMPLATE defaults to templates/sshb-rollback.sh.j2 (pass an older copy to
#   confirm the check fails there). Needs: python3 with jinja2 and PyYAML (the
#   Ansible interpreter works), flock-less hosts are fine (stubbed). On macOS
#   it uses Homebrew coreutils (grealpath, gcp, gmktemp) as GNU shims.
set -eu
here="$(cd "$(dirname "$0")/../.." && pwd)"
tpl="${1:-${here}/templates/sshb-rollback.sh.j2}"
py="${PYTHON:-}"
if [[ -z "${py}" ]]; then
  py="$(head -1 "$(command -v ansible-playbook)" | sed 's/^#!//')"
fi
work="$(mktemp -d)"
trap 'rm -rf -- "${work}"' EXIT
mkdir -p "${work}/real" "${work}/shim" "${work}/state" "${work}/ssh/sshd_config.d"
ln -s "${work}/real" "${work}/link"
echo "Port 22" > "${work}/ssh/sshd_config"

"${py}" -I - "${tpl}" "${here}" "${work}" > "${work}/script" <<'PY'
import sys, yaml, jinja2
tpl, here, work = sys.argv[1:4]
v = {}
for f in ("defaults/main.yml", "vars/Debian.yml"):
    v.update(yaml.safe_load(open(f"{here}/{f}")) or {})
v.update(sshb_backup_root=f"{work}/link", sshb_sshd_config=f"{work}/ssh/sshd_config",
         sshb_sshd_config_d=f"{work}/ssh/sshd_config.d", ansible_facts={"os_family": "Debian"})
v["sshb_port"] = v.get("sshb_port", 22)
import os
env = jinja2.Environment(undefined=jinja2.Undefined, keep_trailing_newline=True)
env.filters.update(relpath=os.path.relpath, dirname=os.path.dirname, basename=os.path.basename)
print(env.from_string(open(tpl).read()).render(**v), end="")
PY
# Test copy only: put the stubs first on the script's own PATH.
sed -i.bak "s|^PATH=|PATH=${work}/shim:|" "${work}/script"

# GNU shims (Linux has them natively; macOS needs coreutils).
for pair in "realpath:grealpath" "cp:gcp" "mktemp:gmktemp" "timeout:gtimeout"; do
  n="${pair%%:*}"; g="${pair##*:}"
  if [[ "$(uname)" == "Darwin" ]]; then ln -s "$(command -v "${g}")" "${work}/shim/${n}"; fi
done
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/flock"
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/sync"
printf '#!/bin/sh\nexit 0\n' > "${work}/shim/sshd"
cat > "${work}/shim/systemd-run" <<SH
#!/bin/sh
for a in "\$@"; do case "\$a" in --description=*) printf '%s' "\${a#--description=}" > ${work}/state/desc;; esac; done
exit 0
SH
cat > "${work}/shim/systemctl" <<SH
#!/bin/sh
case "\$*" in
  *ActiveState*) [ -e ${work}/state/desc ] && echo active || echo inactive ;;
  *SubState*) [ -e ${work}/state/desc ] && echo waiting || echo dead ;;
  *Description*) cat ${work}/state/desc 2>/dev/null ;;
  is-active*) echo inactive; exit 3 ;;
  is-failed*) echo active; exit 1 ;;
  is-enabled*) echo disabled; exit 1 ;;
esac
exit 0
SH
chmod +x "${work}"/shim/*
chmod +x "${work}/script"

fail=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; fail=1; }
S="${work}/script"
real="$(cd "${work}/real" && pwd -P)"

out="$("${S}" --begin --seconds 60 2>&1)" || { echo "${out}"; bad "--begin failed"; exit 1; }
snap="${out##*SNAPSHOT=}"; snap="$(printf '%s' "${snap}" | head -1)"
active="$(tr -d '[:space:]' < "${work}/real/ACTIVE")"
[[ "${active}" == "${snap}" && "${snap}" == "${real}"/* ]] && ok "ACTIVE holds the canonical snapshot path" || bad "ACTIVE='${active}' snap='${snap}' root='${real}'"
linksnap="${work}/link/$(basename -- "${snap}")"

"${S}" --check "${linksnap}" >/dev/null 2>&1 && ok "--check accepts the symlink spelling" || bad "--check refused ${linksnap}"
[[ "$("${S}" --status 2>&1)" == "pending" ]] && ok "--status reports pending" || bad "--status is not pending"

run_rb() { # $1 = mode args...; markers cleared first so each run is independent
  rm -f -- "${snap}/ROLLBACK_STARTED" "${snap}/ROLLBACK_DONE" "${snap}/ROLLBACK_FAILED"
  "${S}" "$@" > "${work}/out" 2>&1 || true
}
run_rb --timer "${linksnap}"
if grep -q "not the ACTIVE transaction" "${work}/out" || [[ ! -e "${snap}/ROLLBACK_STARTED" ]]; then bad "--timer declined the snapshot"; cat "${work}/out"; else ok "--timer accepts it (rollback started)"; fi
run_rb --boot
if grep -q "uncommitted transaction" "${work}/out" && [[ -e "${snap}/ROLLBACK_STARTED" ]]; then ok "--boot accepts it (rollback started)"; else bad "--boot declined the snapshot"; cat "${work}/out"; fi

# An ACTIVE file written with the symlink spelling (older runs) must still match.
printf '%s\n' "${linksnap}" > "${work}/real/ACTIVE"
run_rb --timer "${snap}"
if grep -q "not the ACTIVE transaction" "${work}/out" || [[ ! -e "${snap}/ROLLBACK_STARTED" ]]; then bad "--timer declined a symlink-spelled ACTIVE"; else ok "--timer accepts a symlink-spelled ACTIVE"; fi
run_rb --boot
[[ -e "${snap}/ROLLBACK_STARTED" ]] && ok "--boot accepts a symlink-spelled ACTIVE" || bad "--boot declined a symlink-spelled ACTIVE"

exit "${fail}"
