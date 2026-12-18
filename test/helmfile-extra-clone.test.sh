#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLONE="${ROOT}/src/helmfile-extra-clone.sh"
GENERATE="${ROOT}/src/argo-cd-helmfile.sh"
chmod +x "${CLONE}" "${GENERATE}"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

pass() {
  printf 'PASS: %s\n' "$*"
}

make_tm_repo() {
  local repo="$1"
  local branch="${2:-main}"
  local marker="${3:-alpha18}"
  rm -rf "${repo}"
  mkdir -p "${repo}/config/targets/alpha/bos13/alpha18/head1"
  git -C "${repo}" init -q -b "${branch}"
  git -C "${repo}" config user.email "test@example.com"
  git -C "${repo}" config user.name "test"
  printf 'configuration:\n  version: %s\n' "${marker}" >"${repo}/config/targets/alpha/bos13/alpha18/head1/headzone.yml"
  git -C "${repo}" add .
  git -C "${repo}" commit -q -m "headzone ${marker}"
}

export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test
export GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test
export GIT_COMMITTER_EMAIL=test@example.com

TM="${WORKDIR}/tm.git"
make_tm_repo "${TM}" main v1
TM_URL="file://${TM}"

# --- clone: unset URL is a no-op ---
out="$(HELMFILE_EXTRA_REPO_URL= ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL= "${CLONE}" || true)"
[[ -z "${out}" ]] || fail "unset URL must print nothing, got ${out}"
pass "unset URL exits 0 with empty stdout"

# --- clone: ARGOCD_ENV_ URL clones into a unique dest ---
export HELMFILE_EXTRA_ROOT="${WORKDIR}/extra"
mkdir -p "${HELMFILE_EXTRA_ROOT}"
dest1="$(
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
    ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
    ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
    "${CLONE}"
)"
[[ -n "${dest1}" ]] || fail "clone printed empty dest"
[[ -d "${dest1}" ]] || fail "dest missing ${dest1}"
[[ "${dest1}" == "${HELMFILE_EXTRA_ROOT}/hzc.head1.alpha18.bos13."* ]] || fail "dest not unique under root: ${dest1}"
[[ "${dest1}" != "${HELMFILE_EXTRA_ROOT}/hzc.head1.alpha18.bos13" ]] || fail "dest reused the shared per-app path"
grep -q "version: v1" "${dest1}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" || fail "cloned file missing"
pass "single clone uses unique dest and cats headzone.yml"

# --- clone: two overlapping generates for the same app keep both checkouts ---
(
  export ARGOCD_APP_NAME="hzc.head1.alpha18.bos13"
  export ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}"
  export ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main
  dest_a="$("${CLONE}")"
  printf '%s\n' "${dest_a}" >"${WORKDIR}/dest_a"
  sleep 2
  [[ -f "${dest_a}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]] || exit 11
) &
pid_a=$!
sleep 0.2
(
  export ARGOCD_APP_NAME="hzc.head1.alpha18.bos13"
  export ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}"
  export ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main
  dest_b="$("${CLONE}")"
  printf '%s\n' "${dest_b}" >"${WORKDIR}/dest_b"
  [[ -f "${dest_b}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]] || exit 12
) &
pid_b=$!
wait "${pid_a}" || fail "first overlapping clone lost its checkout (shared dest race)"
wait "${pid_b}" || fail "second overlapping clone failed"
dest_a="$(cat "${WORKDIR}/dest_a")"
dest_b="$(cat "${WORKDIR}/dest_b")"
[[ "${dest_a}" != "${dest_b}" ]] || fail "overlapping clones shared dest ${dest_a}"
[[ -d "${dest_a}" && -d "${dest_b}" ]] || fail "one overlapping dest was deleted"
pass "overlapping clones for one app keep distinct checkouts"

# --- clone: failed clone does not leave a dest ---
before="$(find "${HELMFILE_EXTRA_ROOT}" -mindepth 1 -maxdepth 1 -type d | wc -l)"
if ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="file://${WORKDIR}/missing.git" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
  "${CLONE}" >/dev/null 2>"${WORKDIR}/clone.err"; then
  fail "clone of missing repo must fail"
fi
after="$(find "${HELMFILE_EXTRA_ROOT}" -mindepth 1 -maxdepth 1 -type d | wc -l)"
[[ "${after}" -eq "${before}" ]] || fail "failed clone left dest dirs (${before} -> ${after})"
pass "failed clone removes its dest"

# --- clone: credentials env does not break file:// ---
dest_cred="$(
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
    ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
    HELMFILE_GIT_USERNAME=x-access-token \
    HELMFILE_GIT_PASSWORD=not-a-real-token \
    "${CLONE}"
)"
[[ -f "${dest_cred}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]] || fail "credentialed file:// clone failed"
pass "GIT_ASKPASS path still clones a local file:// repo"

# --- clone: credentialed git clone disables HTTP redirects ---
GITWRAP="${WORKDIR}/gitwrap"
mkdir -p "${GITWRAP}"
REAL_GIT="$(command -v git)"
cat >"${GITWRAP}/git" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "\$*" >"${WORKDIR}/git.args"
printf '%s\\n' "\${GIT_ALLOW_PROTOCOL-}" >"${WORKDIR}/git.allow"
exec "${REAL_GIT}" "\$@"
EOF
chmod +x "${GITWRAP}/git"
PATH="${GITWRAP}:${PATH}" \
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  HELMFILE_GIT_PASSWORD=not-a-real-token \
  "${CLONE}" >/dev/null
grep -q 'http.followRedirects=false' "${WORKDIR}/git.args" || fail "credentialed clone did not disable HTTP redirects"
[[ "$(cat "${WORKDIR}/git.allow")" == "https:file" ]] || fail "GIT_ALLOW_PROTOCOL was not https:file"
pass "credentialed clone forbids HTTP redirects and non-https protocols"

# --- clone: credentials + http:// must fail before git clone ---
if ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="http://example.invalid/tm.git" \
  HELMFILE_GIT_PASSWORD=not-a-real-token \
  "${CLONE}" >/dev/null 2>"${WORKDIR}/http.err"; then
  fail "credentialed http:// clone must be rejected"
fi
grep -q "credentials require an https:// URL" "${WORKDIR}/http.err" || fail "http:// reject missing expected error"
pass "credentialed http:// extra repo is rejected"

# --- clone: credentials + https:// pass the scheme guard (clone itself may fail) ---
if ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="https://127.0.0.1:1/tm.git" \
  HELMFILE_GIT_PASSWORD=not-a-real-token \
  "${CLONE}" >/dev/null 2>"${WORKDIR}/https.err"; then
  fail "https:// to a closed port should fail at git clone, not succeed"
fi
grep -q "credentials require an https:// URL" "${WORKDIR}/https.err" && fail "https:// URL was rejected by the scheme guard"
pass "credentialed https:// is allowed by the scheme guard"

# --- clone: http:// without credentials is not blocked by the scheme guard ---
if ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="http://127.0.0.1:1/tm.git" \
  "${CLONE}" >/dev/null 2>"${WORKDIR}/http-anon.err"; then
  fail "anonymous http:// to a closed port should fail at git clone"
fi
grep -q "credentials require an https:// URL" "${WORKDIR}/http-anon.err" && fail "anonymous http:// was rejected by the credential scheme guard"
pass "anonymous http:// is not blocked by the credential scheme guard"

# --- clone: HELMFILE_EXTRA_REPO_URL without ARGOCD_ENV_ prefix ---
dest_plain="$(
  unset ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL
  ARGOCD_APP_NAME="plain" \
    HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
    HELMFILE_EXTRA_REPO_REV=main \
    "${CLONE}"
)"
[[ -d "${dest_plain}" ]] || fail "unprefixed HELMFILE_EXTRA_REPO_URL did not clone"
pass "unprefixed HELMFILE_EXTRA_REPO_URL works"

# --- generate: extra dir exists during template and is removed after ---
BIN="${WORKDIR}/bin"
mkdir -p "${BIN}"
cat >"${BIN}/helm" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "version" ]]; then
  echo "v3.14.0+gdeadbeef"
  exit 0
fi
exit 0
EOF
cat >"${BIN}/helmfile" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "${arg}" == "--version" ]]; then
    echo "helmfile version v0.1.0"
    exit 0
  fi
done
if [[ -z "${HELMFILE_EXTRA_DIR:-}" ]]; then
  echo "HELMFILE_EXTRA_DIR unset" >&2
  exit 21
fi
if [[ ! -f "${HELMFILE_EXTRA_DIR}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]]; then
  echo "missing headzone in ${HELMFILE_EXTRA_DIR}" >&2
  exit 22
fi
printf '%s\n' "${HELMFILE_EXTRA_DIR}" >"${HELMFILE_STUB_DEST_FILE}"
sleep "${HELMFILE_STUB_SLEEP:-0}"
if [[ ! -f "${HELMFILE_EXTRA_DIR}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]]; then
  echo "headzone vanished during template" >&2
  exit 23
fi
printf '%s\n' "kind: ConfigMap"
EOF
chmod +x "${BIN}/helm" "${BIN}/helmfile"
export PATH="${BIN}:${ROOT}/src:${PATH}"

gen_home="${WORKDIR}/gen-home"
mkdir -p "${gen_home}"
stub_dest="${WORKDIR}/gen-dest"
HELMFILE_STUB_DEST_FILE="${stub_dest}" \
  HELMFILE_STUB_SLEEP=0 \
  HELM_HOME="${gen_home}" \
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_APP_NAMESPACE=hzc \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
  HELMFILE_EXTRA_ROOT="${HELMFILE_EXTRA_ROOT}" \
  "${GENERATE}" generate >/dev/null
gen_dir="$(cat "${stub_dest}")"
[[ -n "${gen_dir}" ]] || fail "generate did not export HELMFILE_EXTRA_DIR"
[[ ! -d "${gen_dir}" ]] || fail "generate left checkout ${gen_dir}"
pass "generate exposes extra dir to helmfile then deletes it"

# --- generate: overlapping generates do not delete each other's checkout ---
dest_file_a="${WORKDIR}/gen-a"
dest_file_b="${WORKDIR}/gen-b"
HELMFILE_STUB_DEST_FILE="${dest_file_a}" \
  HELMFILE_STUB_SLEEP=2 \
  HELM_HOME="${WORKDIR}/home-a" \
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_APP_NAMESPACE=hzc \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
  HELMFILE_EXTRA_ROOT="${HELMFILE_EXTRA_ROOT}" \
  "${GENERATE}" generate >/dev/null &
pid_ga=$!
sleep 0.3
HELMFILE_STUB_DEST_FILE="${dest_file_b}" \
  HELMFILE_STUB_SLEEP=0 \
  HELM_HOME="${WORKDIR}/home-b" \
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_APP_NAMESPACE=hzc \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
  HELMFILE_EXTRA_ROOT="${HELMFILE_EXTRA_ROOT}" \
  "${GENERATE}" generate >/dev/null &
pid_gb=$!
wait "${pid_ga}" || fail "overlapping generate A lost its extra checkout"
wait "${pid_gb}" || fail "overlapping generate B failed"
dir_a="$(cat "${dest_file_a}")"
dir_b="$(cat "${dest_file_b}")"
[[ "${dir_a}" != "${dir_b}" ]] || fail "overlapping generate shared dest"
[[ ! -d "${dir_a}" && ! -d "${dir_b}" ]] || fail "generate overlap left dests behind"
pass "overlapping generate keeps both templates and cleans both dests"

# --- generate: no extra URL still templates ---
cat >"${BIN}/helmfile" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "${arg}" == "--version" ]]; then
    echo "helmfile version v0.1.0"
    exit 0
  fi
done
if [[ -n "${HELMFILE_EXTRA_DIR:-}" ]]; then
  echo "did not expect HELMFILE_EXTRA_DIR" >&2
  exit 31
fi
printf '%s\n' "kind: ConfigMap"
EOF
chmod +x "${BIN}/helmfile"
HELM_HOME="${WORKDIR}/home-none" \
  ARGOCD_APP_NAME="other.app" \
  ARGOCD_APP_NAMESPACE=hzc \
  "${GENERATE}" generate >/dev/null
pass "generate without extra URL is unchanged"

# --- generate: helper missing on PATH is unchanged ---
PATH="${BIN}:/usr/bin:/bin" \
  HELM_HOME="${WORKDIR}/home-nopath" \
  ARGOCD_APP_NAME="other.app" \
  ARGOCD_APP_NAMESPACE=hzc \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  "${GENERATE}" generate >/dev/null
pass "generate without helmfile-extra-clone.sh on PATH is unchanged"

# --- init: extra dir exists for helmfile repos then is removed ---
cat >"${BIN}/helmfile" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "${arg}" == "--version" ]]; then
    echo "helmfile version v0.1.0"
    exit 0
  fi
done
if [[ -z "${HELMFILE_EXTRA_DIR:-}" ]]; then
  echo "init helmfile repos missing HELMFILE_EXTRA_DIR" >&2
  exit 41
fi
if [[ ! -f "${HELMFILE_EXTRA_DIR}/config/targets/alpha/bos13/alpha18/head1/headzone.yml" ]]; then
  echo "init missing headzone in ${HELMFILE_EXTRA_DIR}" >&2
  exit 42
fi
printf '%s\n' "${HELMFILE_EXTRA_DIR}" >"${HELMFILE_STUB_DEST_FILE}"
exit 0
EOF
chmod +x "${BIN}/helmfile"
init_dest="${WORKDIR}/init-dest"
PATH="${BIN}:${ROOT}/src:${PATH}" \
  HELMFILE_STUB_DEST_FILE="${init_dest}" \
  HELM_HOME="${WORKDIR}/home-init" \
  ARGOCD_APP_NAME="hzc.head1.alpha18.bos13" \
  ARGOCD_APP_NAMESPACE=hzc \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL="${TM_URL}" \
  ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV=main \
  HELMFILE_EXTRA_ROOT="${HELMFILE_EXTRA_ROOT}" \
  "${GENERATE}" init >/dev/null
init_dir="$(cat "${init_dest}")"
[[ -n "${init_dir}" ]] || fail "init did not export HELMFILE_EXTRA_DIR for helmfile repos"
[[ ! -d "${init_dir}" ]] || fail "init left checkout ${init_dir}"
pass "init exposes extra dir to helmfile repos then deletes it"

printf '\nAll extra-clone scenarios passed.\n'
