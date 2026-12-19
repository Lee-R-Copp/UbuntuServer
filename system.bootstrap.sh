#!/usr/bin/env bash
#
# curl -fsSL https://raw.githubusercontent.com/Lee-R-Copp/UbuntuServer/main/bootstrap.sh | bash
#
set -euo pipefail

BOOTSTRAP_USER="root"
BOOTSTRAP_HOME="/root"
export DEBIAN_FRONTEND=noninteractive

apt_update_once() {
  if [[ -z "${APT_UPDATED:-}" ]]; then
    log "Refreshing apt package index"
    apt-get update
    APT_UPDATED=1
  fi
}


configure_time_sync() {
  local timeout="${1:-90}"
  local elapsed=0

  log "Ensuring NTP time synchronization is enabled"
  timedatectl set-ntp true || die "Failed to enable NTP via timedatectl."

  while (( elapsed < timeout )); do
    if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]]; then
      log "NTP synchronization confirmed"
      return 0
    fi
    sleep 3
    elapsed=$((elapsed + 3))
  done

  timedatectl status >&2 || true
  die "NTP did not report synchronized within ${timeout} seconds."
}

configure_timezone() {
  local timezone="${1:-Etc/UTC}"

  if [[ -e "/usr/share/zoneinfo/${timezone}" ]]; then
    log "Setting timezone to ${timezone}"
    timedatectl set-timezone "${timezone}"
  else
    warn "Timezone ${timezone} not found. Leaving current timezone unchanged."
  fi
}

create_script_dirs() {
  ensure_dir "${BOOTSTRAP_HOME}/bin"
  ensure_dir "${BOOTSTRAP_HOME}/scripts"
  ensure_dir /usr/local/bin
}

die() {
  printf '\n[ERROR] %s\n' "$*" >&2
  exit 1
}

disable_auto_updates() {
  log "Disabling automatic apt update activity"

  systemctl disable --now unattended-upgrades 2>/dev/null || true
  systemctl disable --now apt-daily.service apt-daily.timer 2>/dev/null || true
  systemctl disable --now apt-daily-upgrade.service apt-daily-upgrade.timer 2>/dev/null || true

  write_file_if_changed /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "0";
APT::Periodic::Download-Upgradeable-Packages "0";
APT::Periodic::AutocleanInterval "0";
APT::Periodic::Unattended-Upgrade "0";
EOF

  if pkg_installed unattended-upgrades; then
    apt-get remove -y unattended-upgrades
  fi
}

ensure_dir() {
  local dir="$1"
  mkdir -p "$dir"
}

ensure_file() {
  local file="$1"
  touch "$file"
}

ensure_line() {
  local line="$1"
  local file="$2"
  ensure_file "$file"
  grep -Fqx "$line" "$file" || echo "$line" >> "$file"
}

install_packages() {
  local pkgs=()
  for pkg in \
    apt-transport-https \
    bash-completion \
    ca-certificates \
    command-not-found \
    curl \
    git \
    gnupg \
    htop \
    jq \
    less \
    lsb-release \
    nano \
    needrestart \
    rsync \
    software-properties-common \
    tree \
    unzip \
    wget \
    zip; do
    pkg_installed "$pkg" || pkgs+=("$pkg")
  done

  if (( ${#pkgs[@]} > 0 )); then
    apt_update_once
    log "Installing packages: ${pkgs[*]}"
    apt-get install -y "${pkgs[@]}"
  else
    log "Required base packages already installed."
  fi
}

log() {
  printf '\n[%s] %s\n' "$(date '+%F %T')" "$*"
}

main() {
  require_root
  require_ubuntu

  log "Running install_packages"
  install_packages

  log "Running upgrade_system"
  upgrade_system

  log "Running disable_auto_updates"
  disable_auto_updates

  log "Running configure_timezone"
  configure_timezone "Etc/UTC"

  log "Running configure_time_sync"
  configure_time_sync 90

  show_summary
}

pkg_installed() {
  dpkg -s "$1" >/dev/null 2>&1
}

prompt_yes_no() {
  local prompt="$1"
  local default="${2:-N}"
  local reply

  while true; do
    read -r -p "${prompt} [y/N]: " reply
    reply="${reply:-$default}"

    case "$reply" in
      y|Y|yes|YES)
        return 0
        ;;
      n|N|no|NO)
        return 1
        ;;
      *)
        printf 'Please answer y or n.\n'
        ;;
    esac
  done
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    die "This script must be run as root."
  fi
}

require_ubuntu() {
  [[ -r /etc/os-release ]] || die "/etc/os-release not found."
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" ]] || die "This script supports Ubuntu only."
}

show_summary() {
  log "Bootstrap complete"
}

upgrade_system() {
  apt_update_once

  log "Pre-cleaning old packages"
  apt-get autoremove -y

  log "Applying available package upgrades"
  apt-get upgrade -y

  log "Applying distribution-style upgrades"
  apt-get dist-upgrade -y

  log "Post-cleaning old packages"
  apt-get autoremove -y
}

warn() {
  printf '\n[WARN] %s\n' "$*" >&2
}

write_file_if_changed() {
  local target="$1"
  local tmp
  tmp="$(mktemp)"
  cat >"$tmp"

  if [[ ! -f "$target" ]] || ! cmp -s "$tmp" "$target"; then
    install -m 0644 "$tmp" "$target"
    rm -f "$tmp"
    log "Updated ${target}"
    return 0
  fi

  rm -f "$tmp"
  log "No changes needed for ${target}"
  return 0
}

main "$@"
