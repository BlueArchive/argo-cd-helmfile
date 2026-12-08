#!/usr/bin/env bash
set -euo pipefail

url="${ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL:-${HELMFILE_EXTRA_REPO_URL:-}}"
rev="${ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV:-${HELMFILE_EXTRA_REPO_REV:-main}}"

if [[ -z "${url}" ]]; then
  exit 0
fi

dest="/tmp/helmfile-extra/${ARGOCD_APP_NAME:-app}"
rm -rf "${dest}"
mkdir -p "${dest}"

user="${HELMFILE_GIT_USERNAME:-${GIT_USER:-x-access-token}}"
token="${HELMFILE_GIT_PASSWORD:-${GIT_TOKEN:-}}"

askpass=""
cleanup() {
  if [[ -n "${askpass}" && -f "${askpass}" ]]; then
    rm -f "${askpass}"
  fi
}
trap cleanup EXIT

if [[ -n "${token}" ]]; then
  askpass="$(mktemp)"
  chmod 700 "${askpass}"
  cat >"${askpass}" <<'EOF'
#!/bin/sh
case "$1" in
  *sername*) printf '%s\n' "${HELMFILE_GIT_ASK_USER}" ;;
  *) printf '%s\n' "${HELMFILE_GIT_ASK_PASS}" ;;
esac
EOF
  chmod 700 "${askpass}"
  export HELMFILE_GIT_ASK_USER="${user}"
  export HELMFILE_GIT_ASK_PASS="${token}"
  export GIT_ASKPASS="${askpass}"
  export GIT_TERMINAL_PROMPT=0
fi

git clone --quiet --depth 1 --branch "${rev}" --single-branch "${url}" "${dest}" >&2

printf '%s\n' "${dest}"
