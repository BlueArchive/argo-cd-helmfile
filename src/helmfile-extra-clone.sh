#!/usr/bin/env bash
set -euo pipefail

url="${ARGOCD_ENV_HELMFILE_EXTRA_REPO_URL:-${HELMFILE_EXTRA_REPO_URL:-}}"
rev="${ARGOCD_ENV_HELMFILE_EXTRA_REPO_REV:-${HELMFILE_EXTRA_REPO_REV:-main}}"

if [[ -z "${url}" ]]; then
  exit 0
fi

user="${HELMFILE_GIT_USERNAME:-${GIT_USER:-x-access-token}}"
token="${HELMFILE_GIT_PASSWORD:-${GIT_TOKEN:-}}"

if [[ -n "${token}" ]]; then
  case "${url}" in
    https://*|file://*) ;;
    *)
      echo "helmfile-extra-clone: credentials require an https:// URL" >&2
      exit 1
      ;;
  esac
fi

root="${HELMFILE_EXTRA_ROOT:-/tmp/helmfile-extra}"
mkdir -p "${root}"

safe="${ARGOCD_APP_NAME:-app}"
safe="${safe//[^A-Za-z0-9._-]/_}"
dest="$(mktemp -d "${root}/${safe}.XXXXXX")"

cloned=0
askpass=""
cleanup() {
  if [[ -n "${askpass}" && -f "${askpass}" ]]; then
    rm -f "${askpass}"
  fi
  if [[ "${cloned}" -eq 0 && -n "${dest}" && -d "${dest}" ]]; then
    case "${dest}" in
      "${root}"/*) rm -rf -- "${dest}" ;;
    esac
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
  export GIT_ALLOW_PROTOCOL=https:file
fi

if [[ -n "${token}" ]]; then
  git -c http.followRedirects=false clone --quiet --depth 1 --branch "${rev}" --single-branch "${url}" "${dest}" >&2
else
  git clone --quiet --depth 1 --branch "${rev}" --single-branch "${url}" "${dest}" >&2
fi
cloned=1
printf '%s\n' "${dest}"
