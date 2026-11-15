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

configure_bash_environment() {
  write_file_if_changed /etc/profile.d/99-bootstrap-shell.sh <<'EOF'
export EDITOR=nano
export VISUAL=nano
export PAGER=less

alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'
alias cls='clear'
EOF

  ensure_line '[[ -f /etc/bash_completion ]] && . /etc/bash_completion' "${BOOTSTRAP_HOME}/.bashrc"
  ensure_line 'export EDITOR=nano' "${BOOTSTRAP_HOME}/.bashrc"
  ensure_line 'export VISUAL=nano' "${BOOTSTRAP_HOME}/.bashrc"
}

configure_nanorc() {
  write_file_if_changed /etc/nanorc <<'EOF'
unset linenumbers # disabled: interferes with copy/paste
unset mouse # disabled: interferes with Putty copy/paste
set autoindent
set tabsize 2
set tabstospaces
set softwrap
set historylog
set positionlog
set indicator
set minibar
set scrollercolor brightblue
set titlecolor brightwhite,blue
set selectedcolor black,yellow
set numbercolor cyan
set keycolor cyan
set functioncolor green
EOF
}

configure_ssh() {
  local auth_keys="/root/.ssh/authorized_keys"

  if [[ ! -s "$auth_keys" ]]; then
    warn "Root authorized_keys is empty; skipping SSH hardening until a key is installed."
    return 0
  fi

  if ! prompt_yes_no "Apply SSH hardening now for root login by key only?" "N"; then
    log "Skipping SSH hardening by user choice"
    return 0
  fi

  ensure_dir /etc/ssh/sshd_config.d

  cat >/etc/ssh/sshd_config.d/99-bootstrap.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PermitRootLogin prohibit-password
PubkeyAuthentication yes
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF

  if sshd -t; then
    log "Reloading SSH service"
    systemctl reload ssh || systemctl restart ssh
  else
    die "sshd configuration test failed."
  fi
}

configure_ssh_key_scaffold() {
  local ssh_dir="/root/.ssh"
  local auth_keys="${ssh_dir}/authorized_keys"

  [[ -d "/root" ]] || die "Bootstrap user home not found."

  install -d -m 700 "${ssh_dir}"

  if [[ ! -f "${auth_keys}" ]]; then
    install -m 600 /dev/null "${auth_keys}"
  else
    chmod 600 "${auth_keys}"
  fi

  if [[ ! -f "${ssh_dir}/id_ed25519" ]]; then
    log "Generating root Ed25519 SSH key"
    ssh-keygen -t ed25519 -f "${ssh_dir}/id_ed25519" -N ""
  else
    log "Root Ed25519 SSH key already exists"
  fi

  grep -Fqx "$(cat "${ssh_dir}/id_ed25519.pub")" "${auth_keys}" || \
    cat "${ssh_dir}/id_ed25519.pub" >> "${auth_keys}"

  chmod 700 "${ssh_dir}"
  chmod 600 "${ssh_dir}/id_ed25519" "${auth_keys}"
  chmod 644 "${ssh_dir}/id_ed25519.pub"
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

configure_user_shell() {
  local profile="${BOOTSTRAP_HOME}/.profile"
  local bashrc="${BOOTSTRAP_HOME}/.bashrc"
  local marker="# bootstrap-shell-config"

  ensure_file "$profile"
  ensure_file "$bashrc"

  ensure_line '[[ -f ~/.bashrc ]] && source ~/.bashrc' "$profile"

  if ! grep -Fqx "$marker" "$bashrc"; then
    cat >> "$bashrc" <<'EOF'

# bootstrap-shell-config
alias dir='ls -aFhl --color'
alias edit="/bin/nano -w"
export EDITOR="/bin/nano"
PS1="\[\033[1;32m\][\$(date '+%Y-%m-%d_%H:%M:%S')]\[\033[1;35m\][\u@\h:\w]\$\[\033[0m\] "
fingerprintssh() { ssh-keygen -lf "$1" -E sha256; }
fingerprintssl() { openssl pkey -pubin -in "$1" -outform DER | openssl dgst -sha256 -c; }
EOF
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

  log "Running configure_nanorc"
  configure_nanorc

  log "Running configure_bash_environment"
  configure_bash_environment

  log "Running create_script_dirs"
  create_script_dirs

  log "Running configure_user_shell"
  configure_user_shell

  log "Running configure_ssh_key_scaffold"
  configure_ssh_key_scaffold

  log "Running configure_ssh"
  configure_ssh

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
