#!/usr/bin/env bash
#
# setup-github-runner.sh — Install a self-hosted GitHub Actions runner on Ubuntu 24.04
# and register it as a systemd service.
#
# Usage (run as root or with sudo):
#
#   # With a short-lived registration token (Settings > Actions > Runners > New runner):
#   sudo ./setup-github-runner.sh --url https://github.com/OWNER/REPO --token AXXXXXXXX
#
#   # With a Personal Access Token (the script fetches a registration token for you):
#   sudo GITHUB_PAT=ghp_xxx ./setup-github-runner.sh --url https://github.com/OWNER/REPO
#   sudo GITHUB_PAT=ghp_xxx ./setup-github-runner.sh --url https://github.com/ORG
#
#   # Remove the runner again:
#   sudo GITHUB_PAT=ghp_xxx ./setup-github-runner.sh --url https://github.com/OWNER/REPO --uninstall
#
#   # With settings in a .env file (see .env.template):
#   sudo ./setup-github-runner.sh                      # reads .env next to the script
#   sudo ./setup-github-runner.sh --env-file /path/to/runner.env
#
# Settings are taken in this order (first wins):
#   command-line options > environment variables > .env file > built-in defaults
#
# Options:
#   --env-file FILE     Read settings from FILE    (default: .env next to the script, if present)
#   --url URL          Repository or organization URL (required)
#   --token TOKEN       Registration token (or set GITHUB_PAT instead)
#   --name NAME         Runner name                (default: hostname)
#   --labels LIST       Extra comma-separated labels (default: none)
#   --group GROUP       Runner group (orgs only)   (default: Default)
#   --user USER         Local user to run as       (default: github-runner)
#   --dir DIR           Install directory          (default: /opt/actions-runner)
#   --version VER       Runner version, e.g. 2.329.0 (default: latest)
#   --ephemeral         Runner takes a single job, then unregisters
#   --docker            Also install Docker and add the runner user to the docker group
#   --uninstall         Stop the service and unregister/remove the runner
#   -h, --help          Show this help
#
set -euo pipefail

# ---------- helpers ----------
log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0; }

as_runner() { sudo -u "$RUNNER_USER" -H bash -c "cd '$RUNNER_DIR' && $*"; }

is_true() { [[ "${1,,}" =~ ^(1|true|yes|on)$ ]]; }

# ---------- .env file ----------
# Variables this script accepts from the environment or a .env file.
ENV_VARS=(RUNNER_URL RUNNER_TOKEN GITHUB_PAT RUNNER_NAME RUNNER_LABELS RUNNER_GROUP
          RUNNER_USER RUNNER_DIR RUNNER_VERSION RUNNER_EPHEMERAL RUNNER_INSTALL_DOCKER)

# Parse KEY=VALUE lines without executing the file (it is read as root).
# Only known keys are used, and a variable already set in the environment wins.
load_env_file() {
  local file="$1" line key val
  [[ -r "$file" ]] || die "Cannot read env file: $file"
  log "Loading settings from $file"
  if (( 0$(stat -c '%a' "$file") & 077 )); then
    warn "$file is readable by other users; it may hold secrets. Consider: chmod 600 $file"
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"                                  # tolerate CRLF line endings
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue       # skip comments / blank lines
    line="${line#"${line%%[![:space:]]*}"}"               # trim leading whitespace
    line="${line#export }"
    [[ "$line" == *=* ]] || { warn "Ignoring malformed line in $file: $line"; continue; }
    key="${line%%=*}"; key="${key%"${key##*[![:space:]]}"}"
    val="${line#*=}";  val="${val#"${val%%[![:space:]]*}"}"
    if [[ "$val" =~ ^\"(.*)\"[[:space:]]*$ || "$val" =~ ^\'(.*)\'[[:space:]]*$ ]]; then
      val="${BASH_REMATCH[1]}"                            # quoted value: keep as-is
    else
      val="${val%%[[:space:]]#*}"                         # unquoted: strip inline comment
      val="${val%"${val##*[![:space:]]}"}"
    fi
    if [[ " ${ENV_VARS[*]} " != *" $key "* ]]; then
      warn "Ignoring unknown variable in $file: $key"
      continue
    fi
    [[ -n "${!key:-}" ]] || printf -v "$key" '%s' "$val"
  done < "$file"
}

# Find --env-file before the main option parsing, so command-line options still win.
ENV_FILE=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  if [[ "${args[i]}" == "--env-file" ]]; then
    ENV_FILE="${args[i+1]:-}"; [[ -n "$ENV_FILE" ]] || die "--env-file needs a path"
  fi
done
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -n "$ENV_FILE" ]]; then
  load_env_file "$ENV_FILE"
elif [[ -f "$SCRIPT_DIR/.env" ]]; then
  load_env_file "$SCRIPT_DIR/.env"
fi

# ---------- defaults ----------
GH_URL="${RUNNER_URL:-}"
REG_TOKEN="${RUNNER_TOKEN:-}"
GITHUB_PAT="${GITHUB_PAT:-}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname)}"
RUNNER_LABELS="${RUNNER_LABELS:-}"
RUNNER_GROUP="${RUNNER_GROUP:-Default}"
RUNNER_USER="${RUNNER_USER:-github-runner}"
RUNNER_DIR="${RUNNER_DIR:-/opt/actions-runner}"
RUNNER_VERSION="${RUNNER_VERSION:-latest}"; RUNNER_VERSION="${RUNNER_VERSION#v}"
EPHEMERAL=false;      is_true "${RUNNER_EPHEMERAL:-false}"      && EPHEMERAL=true
INSTALL_DOCKER=false; is_true "${RUNNER_INSTALL_DOCKER:-false}" && INSTALL_DOCKER=true
UNINSTALL=false

# ---------- parse args ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)  shift 2 ;;   # already handled above
    --url)      GH_URL="${2:?}"; shift 2 ;;
    --token)     REG_TOKEN="${2:?}"; shift 2 ;;
    --name)      RUNNER_NAME="${2:?}"; shift 2 ;;
    --labels)    RUNNER_LABELS="${2:?}"; shift 2 ;;
    --group)     RUNNER_GROUP="${2:?}"; shift 2 ;;
    --user)      RUNNER_USER="${2:?}"; shift 2 ;;
    --dir)       RUNNER_DIR="${2:?}"; shift 2 ;;
    --version)   RUNNER_VERSION="${2#v}"; shift 2 ;;
    --ephemeral) EPHEMERAL=true; shift ;;
    --docker)    INSTALL_DOCKER=true; shift ;;
    --uninstall) UNINSTALL=true; shift ;;
    -h|--help)   usage ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
done

# ---------- sanity checks ----------
[[ $EUID -eq 0 ]] || die "Run this script as root (sudo)."
[[ -n "$GH_URL" ]] || die "No runner URL: pass --url or set RUNNER_URL in .env."
GH_URL="${GH_URL%/}"

if [[ -r /etc/os-release ]]; then
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" && "${VERSION_ID:-}" == "24.04" ]] \
    || warn "Tested on Ubuntu 24.04; detected ${PRETTY_NAME:-unknown}. Continuing anyway."
fi

case "$(uname -m)" in
  x86_64)  RUNNER_ARCH="x64" ;;
  aarch64) RUNNER_ARCH="arm64" ;;
  armv7l)  RUNNER_ARCH="arm" ;;
  *) die "Unsupported architecture: $(uname -m)" ;;
esac

# Work out the API path for registration/removal tokens from the URL.
# https://github.com/OWNER/REPO -> repos/OWNER/REPO ; https://github.com/ORG -> orgs/ORG
url_path="${GH_URL#https://github.com/}"
if [[ "$url_path" == */* ]]; then
  API_SCOPE="repos/${url_path}"
else
  API_SCOPE="orgs/${url_path}"
fi

gh_api_token() {   # $1 = registration-token | remove-token
  [[ -n "$GITHUB_PAT" ]] || return 1
  curl -fsSL -X POST \
    -H "Accept: application/vnd.github+json" \
    -H "Authorization: Bearer ${GITHUB_PAT}" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "https://api.github.com/${API_SCOPE}/actions/runners/$1" | jq -r '.token'
}

# ---------- uninstall ----------
if $UNINSTALL; then
  [[ -d "$RUNNER_DIR" ]] || die "No runner found in $RUNNER_DIR"
  RUNNER_DIR="$(realpath -e -- "$RUNNER_DIR")" || die "Cannot resolve runner directory."
  [[ "$RUNNER_DIR" == /opt/* ]] || die "Refusing to remove runner directory outside /opt: $RUNNER_DIR"
  [[ -f "$RUNNER_DIR/.runner" ]] || die "No runner configuration found in $RUNNER_DIR"
  log "Stopping and removing service"
  (cd "$RUNNER_DIR" && ./svc.sh stop || true; ./svc.sh uninstall || true)
  if [[ -z "$REG_TOKEN" ]]; then
    REG_TOKEN="$(gh_api_token remove-token)" \
      || die "Provide --token (a removal token) or GITHUB_PAT to unregister."
  fi
  log "Unregistering runner from GitHub"
if ! as_runner "./config.sh remove --token '$REG_TOKEN'"; then
    die "Unregister failed; runner directory was retained."
fi
rm -rf "$RUNNER_DIR"
  log "Runner removed. (User '$RUNNER_USER' was left in place.)"
  exit 0
fi

# ---------- install base packages ----------
log "Installing base packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends \
  curl ca-certificates tar gzip jq git sudo unzip build-essential

if $INSTALL_DOCKER; then
  log "Installing Docker"
  apt-get install -y docker.io
  systemctl enable --now docker
fi

# ---------- runner user ----------
if ! id "$RUNNER_USER" &>/dev/null; then
  log "Creating user $RUNNER_USER"
  useradd --create-home --shell /bin/bash "$RUNNER_USER"
fi
if $INSTALL_DOCKER; then
  usermod -aG docker "$RUNNER_USER"
fi

# ---------- registration token ----------
if [[ -z "$REG_TOKEN" ]]; then
  log "Requesting registration token via GitHub API"
  REG_TOKEN="$(gh_api_token registration-token)" \
    || die "Could not get a registration token. Pass --token or set GITHUB_PAT."
  [[ -n "$REG_TOKEN" && "$REG_TOKEN" != "null" ]] || die "GitHub API returned no token (check PAT scopes)."
fi

# ---------- download runner ----------
if [[ "$RUNNER_VERSION" == "latest" ]]; then
  log "Looking up latest runner version"
  RUNNER_VERSION="$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r '.tag_name' | sed 's/^v//')"
  [[ -n "$RUNNER_VERSION" && "$RUNNER_VERSION" != "null" ]] || die "Failed to determine latest runner version."
fi
log "Runner version: $RUNNER_VERSION ($RUNNER_ARCH)"

TARBALL="actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz"
DL_URL="https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${TARBALL}"

if [[ -f "$RUNNER_DIR/.runner" ]]; then
  die "A runner is already configured in $RUNNER_DIR. Use --uninstall first or choose another --dir."
fi

mkdir -p "$RUNNER_DIR"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

log "Downloading $TARBALL"
curl -fsSL -o "$TMP_DIR/$TARBALL" "$DL_URL"

# Verify SHA-256 against the value published in the release notes.
EXPECTED_SHA="$(curl -fsSL "https://api.github.com/repos/actions/runner/releases/tags/v${RUNNER_VERSION}" \
  | jq -r '.body' \
  | grep -oP "(?<=<!-- BEGIN SHA linux-${RUNNER_ARCH} -->)[0-9a-f]{64}" || true)"
if [[ -n "$EXPECTED_SHA" ]]; then
  echo "${EXPECTED_SHA}  $TMP_DIR/$TARBALL" | sha256sum -c - >/dev/null \
    || die "Checksum mismatch for $TARBALL"
  log "Checksum verified"
else
  die "Could not find published checksum; refusing to install."
fi

tar -xzf "$TMP_DIR/$TARBALL" -C "$RUNNER_DIR"
chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_DIR"

# ---------- runner OS dependencies (libicu, etc.) ----------
log "Installing runner dependencies"
"$RUNNER_DIR/bin/installdependencies.sh"

# ---------- configure ----------
log "Configuring runner '$RUNNER_NAME'"
CONFIG_ARGS=(
  --unattended
  --url "$GH_URL"
  --token "$REG_TOKEN"
  --name "$RUNNER_NAME"
  --work _work
  --replace
)
[[ -n "$RUNNER_LABELS" ]] && CONFIG_ARGS+=(--labels "$RUNNER_LABELS")
[[ "$API_SCOPE" == orgs/* ]] && CONFIG_ARGS+=(--runnergroup "$RUNNER_GROUP")
$EPHEMERAL && CONFIG_ARGS+=(--ephemeral)

sudo -u "$RUNNER_USER" -H bash -c 'cd "$0" && ./config.sh "${@}"' "$RUNNER_DIR" "${CONFIG_ARGS[@]}"

# ---------- systemd service ----------
log "Installing systemd service"
cd "$RUNNER_DIR"
./svc.sh install "$RUNNER_USER"
./svc.sh start
./svc.sh status || true

log "Done. Runner '$RUNNER_NAME' is installed in $RUNNER_DIR and running as '$RUNNER_USER'."
log "Check it under Settings > Actions > Runners on GitHub."
