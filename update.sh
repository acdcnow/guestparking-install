#!/usr/bin/env bash
#
# One-command update for an existing Seepark Vösendorf Nord II installation.
#
# Run inside the Debian/Ubuntu LXC container or server as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/refs/heads/main/update.sh)"
#
# Data, configuration, and the encryption key are preserved. Only application
# files are replaced. The same helper is shipped as /opt/guestparking-web/update.sh
# and is available as `guestparking-update` after installation.
set -Eeuo pipefail

INSTALLER_URL="${INSTALLER_URL:-https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh}"

FORWARD_ARGS=()

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

# Supports: bash -c "$(curl .../update.sh)" --update
if [[ "${0:-}" == -* ]]; then
  set -- "$0" "$@"
fi

usage() {
  cat <<'TEXT'
Seepark Vösendorf Nord II · one-command update

  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/refs/heads/main/update.sh)"

Options:
  --token <PAT>       GitHub token (otherwise $GH_TOKEN / $GITHUB_TOKEN or prompt)
  --repo <owner/name> source repository (default: acdcnow/guestparking-web)
  --ref <branch/tag>  source branch or tag (default: main)
  --dry-run           show the update plan without changing anything
  -h, --help          show this help

All other options are forwarded to install-debian.sh. The update keeps the
existing /etc/guestparking/guestparking.env and the protected data directory.
TEXT
}

for argument in "$@"; do
  case "$argument" in
    -h|--help) usage; exit 0 ;;
  esac
done

while (( $# > 0 )); do
  case "$1" in
    --token|--repo|--ref)
      FORWARD_ARGS+=("$1" "${2:-}")
      shift 2
      ;;
    --token=*|--repo=*|--ref=*|--dry-run)
      FORWARD_ARGS+=("$1")
      shift
      ;;
    --update)
      shift
      ;;
    *)
      FORWARD_ARGS+=("$1")
      shift
      ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Run this update as root inside the Debian container."
command -v curl >/dev/null || die "curl is required. Install it with: apt-get install -y curl"
[[ -f /opt/guestparking-web/server.mjs ]] || die "/opt/guestparking-web does not contain an installation. Run install.sh first."

say "Loading the update installer"
INSTALLER="$(curl -fsSL "$INSTALLER_URL")" || die "Could not download $INSTALLER_URL"
exec bash -c "$INSTALLER" --update "${FORWARD_ARGS[@]}"
