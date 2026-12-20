#!/usr/bin/env bash
#
# curl -fsSL https://raw.githubusercontent.com/Lee-R-Copp/UbuntuServer/main/user.bootstrap.sh | bash
#
# User-level bootstrap: configures the invoking non-root user only.
# No package installs, no /etc changes, no services, no time/timezone changes.
set -euo pipefail

BOOTSTRAP_USER="$(id -un)"
BOOTSTRAP_HOME="${HOME:?HOME is not set}"

log()  { printf '\n[%s] %s\n' "$(date '+%F %T')" "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
die()  { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

require_normal_user() {
  [[ "${EUID}" -ne 0 ]] || die "Run this as a normal user, not root (and not with sudo)."
  [[ -d "${BOOTSTRAP_HOME}" && -w "${BOOTSTRAP_HOME}" ]] \
    || die "Home directory ${BOOTSTRAP_HOME} is missing or not writable."
}

ensure_dir()  { mkdir -p "$1"; }
ensure_file() { touch "$1"; }

ensure_line() {
  local line="$1" file="$2"
  ensure_file "$file"
  grep -Fqx -- "$line" "$file" || echo "$line" >> "$file"
}

write_file_if_changed() {
  local target="$1" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  ensure_dir "$(dirname "$target")"
  if [[ ! -f "$target" ]] || ! cmp -s "$tmp" "$target"; then
    install -m 0644 "$tmp" "$target"
    rm -f "$tmp"
    log "Updated ${target}"
  else
    rm -f "$tmp"
    log "No changes needed for ${target}"
  fi
}

configure_nanorc() {
  write_file_if_changed "${BOOTSTRAP_HOME}/.nanorc" <<'EOF'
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

configure_user_shell() {
  local profile="${BOOTSTRAP_HOME}/.profile"
  local bashrc="${BOOTSTRAP_HOME}/.bashrc"
  local marker="# bootstrap-shell-config"

  ensure_file "$profile"
  ensure_file "$bashrc"

  ensure_line '[[ -f ~/.bashrc ]] && source ~/.bashrc' "$profile"

  if ! grep -Fqx -- "$marker" "$bashrc"; then
    cat >> "$bashrc" <<'EOF'

# bootstrap-shell-config
[[ -f /etc/bash_completion ]] && . /etc/bash_completion
export EDITOR="/bin/nano"
export VISUAL="/bin/nano"
export PAGER=less
case ":$PATH:" in *":$HOME/bin:"*) ;; *) PATH="$HOME/bin:$PATH" ;; esac

alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'
alias cls='clear'
alias dir='ls -aFhl --color'
alias edit="/bin/nano -w"

PS1="\[\033[1;32m\][\$(date '+%Y-%m-%d_%H:%M:%S')]\[\033[1;35m\][\u@\h:\w]\$\[\033[0m\] "
fingerprintssh() { ssh-keygen -lf "$1" -E sha256; }
fingerprintssl() { openssl pkey -pubin -in "$1" -outform DER | openssl dgst -sha256 -c; }
EOF
    log "Appended shell config to ${bashrc}"
  else
    log "Shell config already present in ${bashrc}"
  fi
}

create_script_dirs() {
  ensure_dir "${BOOTSTRAP_HOME}/bin"
  ensure_dir "${BOOTSTRAP_HOME}/scripts"
}

configure_ssh_key_scaffold() {
  local ssh_dir="${BOOTSTRAP_HOME}/.ssh"
  local auth_keys="${ssh_dir}/authorized_keys"
  local key="${ssh_dir}/id_ed25519"

  install -d -m 700 "${ssh_dir}"

  if [[ ! -f "${auth_keys}" ]]; then
    install -m 600 /dev/null "${auth_keys}"
  fi

  if [[ ! -f "${key}" ]]; then
    log "Generating Ed25519 SSH key for ${BOOTSTRAP_USER}"
    ssh-keygen -t ed25519 -f "${key}" -N "" -C "${BOOTSTRAP_USER}@$(hostname)"
  else
    log "Ed25519 SSH key already exists"
  fi

  grep -Fqx -- "$(cat "${key}.pub")" "${auth_keys}" || cat "${key}.pub" >> "${auth_keys}"

  chmod 700 "${ssh_dir}"
  chmod 600 "${key}" "${auth_keys}"
  chmod 644 "${key}.pub"
}

configure_ssh_client() {
  local cfg="${BOOTSTRAP_HOME}/.ssh/config"
  local marker="# bootstrap-ssh-client"

  [[ -f "$cfg" ]] || install -m 600 /dev/null "$cfg"

  if ! grep -Fqx -- "$marker" "$cfg"; then
    cat >> "$cfg" <<'EOF'

# bootstrap-ssh-client
Host *
  ServerAliveInterval 300
  ServerAliveCountMax 2
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
EOF
    log "Appended client defaults to ${cfg}"
  fi
  chmod 600 "$cfg"
}

show_summary() {
  log "User bootstrap complete for ${BOOTSTRAP_USER}"
  printf 'Public key:\n%s\n' "$(cat "${BOOTSTRAP_HOME}/.ssh/id_ed25519.pub")"
  printf '\nRun "source ~/.bashrc" or log in again to apply shell changes.\n'
}

main() {
  require_normal_user

  log "Running configure_nanorc";            configure_nanorc
  log "Running create_script_dirs";          create_script_dirs
  log "Running configure_user_shell";        configure_user_shell
  log "Running configure_ssh_key_scaffold";  configure_ssh_key_scaffold
  log "Running configure_ssh_client";        configure_ssh_client

  show_summary
}

main "$@"
