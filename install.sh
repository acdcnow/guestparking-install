#!/usr/bin/env bash
#
# Seepark Vösendorf Nord II · Gästeparkplatzfinder
# One-command installer for a Debian/Ubuntu server or LXC container.
#
# Run inside the Debian system as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)"
#
# The application source is private. The installer asks once for a GitHub
# fine-grained token with Contents: Read-only access to acdcnow/guestparking-web.
# The token is used only for the tarball download and is never stored.
set -Eeuo pipefail

APP_REPO="${APP_REPO:-acdcnow/guestparking-web}"
APP_REF="${APP_REF:-main}"
APP_DIR="${APP_DIR:-/opt/guestparking-web}"
HTTPS_PORT="${HTTPS_PORT:-443}"
SCRIPT_URL="${SCRIPT_URL:-https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh}"
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
PROBE_ONLY=0
DRY_RUN=0
UPDATE_ONLY=0
LOCAL_REQUESTED=0
PROXY_REQUESTED=0
EXTERNAL_PROXY_REQUESTED=0
FORWARD_ARGS=()
WORK_DIR=""
SRC=""

# A failing command in an EXIT trap must not turn a successful run into
# exit status 1, so cleanup always returns 0.
cleanup() {
  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    rm -rf "$WORK_DIR"
  fi
  return 0
}
trap cleanup EXIT

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[1;33m  %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }
kv() { printf '  %-22s %s\n' "$1" "$2"; }

# Supports: bash -c "$(curl ...)" --update
if [[ "${0:-}" == -* ]]; then
  set -- "$0" "$@"
fi

usage() {
  cat <<'TEXT'
Seepark Vösendorf Nord II · One-command installer

  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)"

Options:
  --probe             check whether this system fits (no token, no changes)
  --dry-run           show what would happen without changing anything
  --update            update application files; keep data and configuration
  --token <PAT>       GitHub token (otherwise $GH_TOKEN / $GITHUB_TOKEN or prompt)
  --repo <owner/name> source repository (default: acdcnow/guestparking-web)
  --ref <branch>      source branch/tag (default: main)
  -h, --help          show this help

All other options are forwarded to install-debian.sh:
  --domain DOMAIN
  --local                     Proxmox LXC/local HTTPS using the container IP
  --local-address ADDRESS     Local IPv4 address (auto-detected usually)
  --proxy-domain DOMAIN       NGINX terminates TLS; Caddy stays on LXC port 443
  --external-proxy DOMAIN     NGINX UI terminates TLS and targets http://<lxc-ip>:3080
  --bind-address ADDRESS      Node.js bind address (use LXC IP behind external NGINX)
  --admin-email EMAIL
  --no-caddy
  --reconfigure

Environment:
  APP_DIR, DATA_DIR, ENV_DIR, SERVICE_USER, PORT, HTTPS_PORT, NODE_MAJOR
  GH_TOKEN / GITHUB_TOKEN

SMTP is not requested by this installer. After installation, sign in as admin
and configure the mail account under Admin > Email / SMTP.

Update an existing installation with:
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/refs/heads/main/update.sh)"
or, inside the container, with: sudo guestparking-update

Token creation:
  https://github.com/settings/personal-access-tokens
  Repository access: Only select repositories -> acdcnow/guestparking-web
  Repository permissions -> Contents: Read-only
TEXT
}

while (( $# > 0 )); do
  case "$1" in
    --probe|--check) PROBE_ONLY=1; shift ;;
    --dry-run|--dry) DRY_RUN=1; shift ;;
    --update) UPDATE_ONLY=1; shift ;;
    --token) TOKEN="${2:-}"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --repo) APP_REPO="${2:-}"; shift 2 ;;
    --repo=*) APP_REPO="${1#*=}"; shift ;;
    --ref) APP_REF="${2:-}"; shift 2 ;;
    --ref=*) APP_REF="${1#*=}"; shift ;;
    --local) LOCAL_REQUESTED=1; FORWARD_ARGS+=("$1"); shift ;;
    --local-address) LOCAL_REQUESTED=1; FORWARD_ARGS+=("$1" "${2:-}"); shift 2 ;;
    --local-address=*) LOCAL_REQUESTED=1; FORWARD_ARGS+=("$1"); shift ;;
    --proxy-domain) PROXY_REQUESTED=1; FORWARD_ARGS+=("$1" "${2:-}"); shift 2 ;;
    --proxy-domain=*) PROXY_REQUESTED=1; FORWARD_ARGS+=("$1"); shift ;;
    --external-proxy) EXTERNAL_PROXY_REQUESTED=1; FORWARD_ARGS+=("$1" "${2:-}"); shift 2 ;;
    --external-proxy=*) EXTERNAL_PROXY_REQUESTED=1; FORWARD_ARGS+=("$1"); shift ;;
    --https-port) HTTPS_PORT="${2:-}"; FORWARD_ARGS+=("$1" "${2:-}"); shift 2 ;;
    --https-port=*) HTTPS_PORT="${1#*=}"; FORWARD_ARGS+=("$1"); shift ;;
    -h|--help) usage; exit 0 ;;
    *) FORWARD_ARGS+=("$1"); shift ;;
  esac
done

[[ "$HTTPS_PORT" =~ ^[0-9]+$ ]] || die "--https-port must be a number."
(( HTTPS_PORT >= 1 && HTTPS_PORT <= 65535 )) || die "--https-port must be between 1 and 65535."

debian_major() {
  [[ -r /etc/debian_version ]] || return 0
  sed -n 's/^\([0-9][0-9]*\).*/\1/p' /etc/debian_version | head -n 1
}

free_mb() {
  df -Pm "$1" 2>/dev/null | awk 'NR==2 {print $4}' || true
}

port_busy() {
  ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1$"
}

port_process() {
  ss -H -ltnp 2>/dev/null \
    | awk -v port=":$1" '$4 ~ port"$" {print; exit}' \
    | sed -n 's/.*users:(("\([^"]*\)".*/\1/p'
}

probe_system() {
  local major p80 p443 ram_mb opt_mb var_mb
  major="$(debian_major)"
  p443="$(port_process "$HTTPS_PORT" || true)"
  p80="$(port_process 80 || true)"
  ram_mb="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
  opt_mb="$(free_mb /opt)"
  var_mb="$(free_mb /var)"
  printf '\n\033[1;36m== System check: is this system suitable?\033[0m\n'
  kv "Debian" "${major:-unknown} ($(cat /etc/debian_version 2>/dev/null || echo '?'))"
  kv "Architecture" "$(dpkg --print-architecture 2>/dev/null || uname -m)"
  kv "Kernel" "$(uname -r)"
  kv "systemd" "$(systemctl --version 2>/dev/null | head -n 1 || echo 'missing')"
  kv "RAM total" "${ram_mb} MB"
  kv "Free space /opt" "${opt_mb} MB"
  kv "Free space /var" "${var_mb} MB"
  kv "Node.js" "$(node --version 2>/dev/null || echo 'not installed (will be installed)')"
  if port_busy "$HTTPS_PORT"; then kv "Port $HTTPS_PORT" "busy (${p443:-unknown})"; else kv "Port $HTTPS_PORT" "free"; fi
  if port_busy 80; then kv "Port 80" "busy (${p80:-unknown})"; else kv "Port 80" "free"; fi

  if (( EXTERNAL_PROXY_REQUESTED == 1 )); then
    kv "Proxy mode" "NGINX UI -> http://<lxc-ip>:3080"
  fi

  local ok=1
  if [[ -z "$major" ]]; then
    warn "No Debian detected. This installer targets Debian 12/13 and Ubuntu."
    ok=0
  elif (( major < 12 )); then
    warn "Debian $major is older than 12. Debian 13 is recommended."
    ok=0
  fi
  if [[ ! -d /run/systemd/system ]]; then
    warn "systemd is not PID 1. The service cannot be installed here."
    ok=0
  fi
  if (( EXTERNAL_PROXY_REQUESTED == 0 )) && port_busy "$HTTPS_PORT"; then
    if [[ "$p443" == "caddy" ]]; then
      warn "Port $HTTPS_PORT is already served by Caddy. The installer will add a site and reload Caddy."
    else
      warn "Port $HTTPS_PORT is already in use by ${p443:-unknown}. Free port 443 (or the selected HTTPS port) before installing."
      ok=0
    fi
  fi
  if (( LOCAL_REQUESTED == 0 && PROXY_REQUESTED == 0 && EXTERNAL_PROXY_REQUESTED == 0 )) && port_busy 80; then
    if [[ "$p80" == "caddy" ]]; then
      warn "Port 80 is already served by Caddy. Public HTTPS can reuse it."
    else
      warn "Port 80 is already in use by ${p80:-unknown}. Public-domain HTTPS needs port 80; for a local Proxmox LXC use --local, which only needs 443."
      ok=0
    fi
  fi
  if [[ "$opt_mb" =~ ^[0-9]+$ ]] && (( opt_mb < 500 )); then
    warn "Less than 500 MB free in /opt."
    ok=0
  elif [[ "$opt_mb" =~ ^[0-9]+$ ]] && (( opt_mb < 1024 )); then
    warn "Less than 1 GB free in /opt; the install may be tight but should fit."
  fi
  if [[ "$ram_mb" =~ ^[0-9]+$ ]] && (( ram_mb < 768 )); then
    warn "${ram_mb} MB RAM is tight for Node.js, Caddy, and npm. 1 GB or more is recommended; add swap if needed."
  fi
  printf '\n'
  if (( ok == 1 )); then
    printf '\033[1;32mResult: system is suitable. Installation can start.\033[0m\n'
  else
    printf '\033[1;31mResult: resolve the points above first.\033[0m\n'
  fi
}

if (( PROBE_ONLY == 1 )); then
  probe_system
  exit 0
fi

[[ $EUID -eq 0 ]] || die "Run this installer as root in the Debian container."
command -v apt-get >/dev/null || die "This installer supports Debian/Ubuntu systems with apt."
[[ -d /run/systemd/system ]] || die "systemd is not running; the service cannot be installed."
[[ -n "$APP_REPO" && "$APP_REPO" == */* ]] || die "APP_REPO must have the form owner/name."
[[ -n "$APP_REF" ]] || die "APP_REF must not be empty."

DEB_MAJOR="$(debian_major)"
if [[ -n "$DEB_MAJOR" ]] && (( DEB_MAJOR < 12 )); then
  warn "Debian $DEB_MAJOR detected; Debian 13 is recommended."
fi

say "Installing bootstrap packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq ca-certificates curl gnupg tar >/dev/null

token_hint() {
  cat >&2 <<'HINT'

  Create the token once (about two minutes):
    1. https://github.com/settings/personal-access-tokens -> Fine-grained tokens
    2. Repository access: Only select repositories -> acdcnow/guestparking-web
    3. Repository permissions -> Contents: Read-only
    4. Generate token and copy it (starts with github_pat_)

  The token is only used for this download and is not stored.
HINT
}

api_status() {
  curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$APP_REPO" 2>/dev/null || true
}

preflight_access() {
  local code
  code="$(api_status)"
  case "$code" in
    200) info "Access to $APP_REPO confirmed." ;;
    401)
      printf '\n\033[1;31m!! The GitHub token is invalid or expired.\033[0m\n' >&2
      token_hint
      exit 1
      ;;
    404)
      printf '\n\033[1;31m!! The GitHub token cannot access %s.\033[0m\n' "$APP_REPO" >&2
      printf '   Fine-grained tokens return 404 when the repository is not included.\n' >&2
      token_hint
      exit 1
      ;;
    403)
      printf '\n\033[1;31m!! GitHub denied access (403), usually a rate limit.\033[0m\n' >&2
      exit 1
      ;;
    000)
      die "api.github.com is not reachable. Check internet/DNS in the container."
      ;;
    *)
      die "GitHub returned HTTP $code. Check the token and repository name."
      ;;
  esac
}

get_token() {
  if [[ -n "$TOKEN" ]]; then
    printf '%s' "$TOKEN"
    return 0
  fi
  if (( DRY_RUN == 1 )); then
    printf ''
    return 0
  fi
  local value
  printf '\n  GitHub token for %s (input is hidden): ' "$APP_REPO" >&2
  if ! read -rs value; then
    printf '\n' >&2
    return 1
  fi
  printf '\n' >&2
  printf '%s' "$value"
}

download_app() {
  local tarball="$WORK_DIR/app.tar.gz" code src
  mkdir -p "$WORK_DIR"
  SRC=""
  say "Downloading application ($APP_REPO @ $APP_REF)"
  if [[ -n "$TOKEN" ]]; then
    code="$(curl -sS -L --max-time 300 -o "$tarball" -w '%{http_code}' \
      -H "Authorization: Bearer $TOKEN" \
      -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/repos/$APP_REPO/tarball/$APP_REF" 2>/dev/null || true)"
    if [[ "$code" != "200" || ! -s "$tarball" ]]; then
      printf '\n\033[1;31m!! Download from %s failed (HTTP %s).\033[0m\n' "$APP_REPO" "${code:-000}" >&2
      token_hint
      exit 1
    fi
  else
    if ! curl -fsSL --max-time 300 -o "$tarball" \
      "https://github.com/$APP_REPO/archive/refs/heads/$APP_REF.tar.gz"; then
      printf '\n\033[1;31m!! %s is private (or offline); a token is required.\033[0m\n' "$APP_REPO" >&2
      token_hint
      exit 1
    fi
  fi

  say "Extracting application"
  mkdir -p "$WORK_DIR/src"
  tar -xzf "$tarball" -C "$WORK_DIR/src"
  src="$(find "$WORK_DIR/src" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [[ -n "$src" && -f "$src/server.mjs" ]] || die "Application package is missing server.mjs."
  [[ -f "$src/install-debian.sh" ]] || die "Application package is missing install-debian.sh."
  SRC="$src"
}

if (( UPDATE_ONLY == 1 )); then
  [[ -f "$APP_DIR/server.mjs" ]] || die "$APP_DIR does not contain an installation (server.mjs missing)."
  say "Updating the existing installation in $APP_DIR"
fi

if (( DRY_RUN == 1 )); then
  say "Dry run — nothing will be changed"
  info "Repository:  $APP_REPO @ $APP_REF"
  info "App:         $APP_DIR"
  info "Data:        ${DATA_DIR:-/var/lib/guestparking}/state.json"
  info "Environment: ${ENV_DIR:-/etc/guestparking}/guestparking.env"
  info "Service:     ${SERVICE_NAME:-guestparking}.service"
  info "HTTPS port:  $HTTPS_PORT"
  info "Node.js:     ${NODE_MAJOR:-22}"
  info "Installer options: ${FORWARD_ARGS[*]:-none}"
  exit 0
fi

if [[ -z "$TOKEN" ]]; then
  TOKEN="$(get_token)" || die "A token is required to load the private repository."
fi

preflight_access
WORK_DIR="$(mktemp -d)"
download_app
[[ -n "$SRC" ]] || die "Application package could not be extracted."

say "Running the Debian application installer"
cd "$SRC"
if (( ${#FORWARD_ARGS[@]} > 0 )); then
  bash ./install-debian.sh "${FORWARD_ARGS[@]}"
else
  bash ./install-debian.sh
fi
