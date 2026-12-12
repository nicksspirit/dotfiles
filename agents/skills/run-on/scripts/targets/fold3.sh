#!/usr/bin/env bash
# fold3.sh — run-on adapter for Galaxy Z Fold3 (Termux + kwadobot-ssh-gate + isolated Debian).
set -euo pipefail

SSH_BIN="${RUN_ON_SSH_BIN:-ssh}"
RSYNC_BIN="${RUN_ON_RSYNC_BIN:-rsync}"
if [[ -n "${RUN_ON_FOLD3_SSH_CONFIG:-}" ]]; then
  SSH_CONFIG="$RUN_ON_FOLD3_SSH_CONFIG"
elif [[ -r /var/lib/kwadobot/.ssh/config ]]; then
  SSH_CONFIG="/var/lib/kwadobot/.ssh/config"
else
  SSH_CONFIG="$HOME/.ssh/config"
fi
SSH_HOST="${RUN_ON_FOLD3_SSH_HOST:-sm-fold3}"

ssh_fold3() {
  if [[ ! -r "$SSH_CONFIG" ]]; then
    echo "fold3: SSH config not readable: $SSH_CONFIG" >&2
    exit 1
  fi
  "$SSH_BIN" -F "$SSH_CONFIG" "$SSH_HOST" "$1"
}

validate_app() {
  local app="$1"
  case "$app" in
    sshd|homeassistant)
      echo "fold3: managing '$app' is forbidden by AAF boundary" >&2
      exit 2
      ;;
    *[!a-z0-9_-]*|-*|"")
      echo "fold3: invalid app name '$app' (use lowercase a-z, 0-9, _, -)" >&2
      exit 2
      ;;
  esac
}

resolve_hostname() {
  awk -v target="$SSH_HOST" '
    /^[[:space:]]*Host[[:space:]]+/ {
      matched = 0
      for (i = 2; i <= NF; i++) if ($i == target) matched = 1
      next
    }
    matched && /^[[:space:]]*HostName[[:space:]]+/ {
      print $2
      exit
    }
  ' "$SSH_CONFIG"
}

cmd_describe() {
  echo "Termux + kwadobot-ssh-gate + isolated Debian (/home/kwadobot/, <45C fail-closed) [actions: status, exec, put, sync, up, down, sv]"
}

cmd_status() {
  if (( $# != 0 )); then
    echo "fold3: status takes no arguments" >&2
    exit 2
  fi
  local out temp whole
  out="$(ssh_fold3 "kwadobot-status")"
  printf '%s\n' "$out"

  temp="$(printf '%s' "$out" | grep -oE '"temperature":[[:space:]]*[0-9]+(\.[0-9]+)?' | grep -oE '[0-9]+(\.[0-9]+)?' | head -n1 || true)"
  if [[ -z "$temp" ]]; then
    echo "fold3: ERROR: could not parse battery temperature from kwadobot-status" >&2
    exit 1
  fi
  whole="${temp%%.*}"
  if (( whole >= 45 )); then
    echo "fold3: ERROR: battery temperature ${temp}C >= 45C — refusing work. Tell Nick." >&2
    exit 1
  fi
}

cmd_exec() {
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  if (( $# == 0 )); then
    echo "fold3: usage: run-on.sh fold3 exec -- '<bash-command>'" >&2
    exit 2
  fi
  local cmd="$*"
  if [[ -z "${cmd// }" ]]; then
    echo "fold3: empty command refused" >&2
    exit 2
  fi
  ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- $cmd"
}

cmd_put() {
  if (( $# != 2 )); then
    echo "fold3: usage: run-on.sh fold3 put <local-file|-> <projects|servers|work>/<relpath>" >&2
    exit 2
  fi
  local src="$1"
  local rel="$2"

  case "$rel" in
    projects/*|servers/*|work/*) ;;
    *)
      echo "fold3: remote path must start with projects/, servers/, or work/" >&2
      exit 2
      ;;
  esac
  case "$rel" in
    *..*|/*|*/|*//*|*[!A-Za-z0-9._/-]*)
      echo "fold3: invalid characters or traversal in remote path '$rel'" >&2
      exit 2
      ;;
  esac

  if [[ "$src" == "-" ]]; then
    ssh_fold3 "kwadobot-put $rel"
  else
    if [[ ! -f "$src" || ! -r "$src" ]]; then
      echo "fold3: local file not readable: $src" >&2
      exit 1
    fi
    ssh_fold3 "kwadobot-put $rel" < "$src"
  fi
}

cmd_sync() {
  if (( $# != 2 )); then
    echo "fold3: usage: run-on.sh fold3 sync <local-dir> <app>" >&2
    exit 2
  fi
  local local_dir="$1"
  local app="$2"
  if [[ ! -d "$local_dir" ]]; then
    echo "fold3: local directory not found: $local_dir" >&2
    exit 2
  fi
  validate_app "$app"
  if [[ ! -r "$SSH_CONFIG" ]]; then
    echo "fold3: SSH config not readable: $SSH_CONFIG" >&2
    exit 1
  fi

  local remote_has_rsync
  remote_has_rsync="$(ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- mkdir -p /home/kwadobot/projects/$app && (command -v rsync >/dev/null 2>&1 && echo YES || echo NO)")"

  if command -v "$RSYNC_BIN" >/dev/null 2>&1 && [[ "$remote_has_rsync" == *YES* ]]; then
    # shortcut: rsync :- .gitignore covers standard globs/dirs but not rare git !negation rules; switch to git ls-files if needed.
    "$RSYNC_BIN" -az --delete \
      --exclude='.git' --exclude='.venv' --exclude='node_modules' --filter=':- .gitignore' \
      -e "$SSH_BIN -F $SSH_CONFIG" \
      --rsync-path="proot-distro login --isolated --user kwadobot debian -- rsync" \
      "${local_dir%/}/" "${SSH_HOST}:/home/kwadobot/projects/${app}/"
    echo "fold3: synced ${local_dir} -> /home/kwadobot/projects/${app} (via rsync)"
  else
    echo "fold3: remote rsync not installed; falling back to tar via kwadobot-put" >&2
    tar -czf - \
      --exclude='.git' --exclude='.venv' --exclude='node_modules' --exclude-ignore='.gitignore' \
      -C "$local_dir" . | ssh_fold3 "kwadobot-put projects/${app}/.sync.tar.gz"
    ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- tar -xzf /home/kwadobot/projects/${app}/.sync.tar.gz -C /home/kwadobot/projects/${app} && rm -f /home/kwadobot/projects/${app}/.sync.tar.gz"
    echo "fold3: synced ${local_dir} -> /home/kwadobot/projects/${app} (via tar)"
  fi
}

cmd_up() {
  if (( $# < 3 )); then
    echo "fold3: usage: run-on.sh fold3 up <app> <port> -- '<start-command>'" >&2
    exit 2
  fi
  local app="$1"
  local port="$2"
  shift 2
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  if (( $# == 0 )); then
    echo "fold3: missing start command" >&2
    exit 2
  fi
  local start_cmd="$*"
  validate_app "$app"

  if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port <= 1024 || port > 65535 )) || (( port == 8022 || port == 8123 )); then
    echo "fold3: invalid port '$port' (must be 1025-65535, excluding 8022 and 8123)" >&2
    exit 2
  fi

  local host_ip url
  host_ip="$(resolve_hostname || true)"
  url="http://${host_ip:-$SSH_HOST}:${port}"

  # Write executable foreground runner inside isolated Debian via kwadobot-put.
  cat <<RUNSCRIPT | ssh_fold3 "kwadobot-put servers/${app}/run"
#!/usr/bin/env bash
set -euo pipefail
export PATH="\$HOME/.local/bin:\$PATH"
echo "\$\$" > "/home/kwadobot/servers/${app}/pid"
cd "/home/kwadobot/projects/${app}"
exec ${start_cmd}
RUNSCRIPT

  ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- chmod 755 /home/kwadobot/servers/${app}/run && mkdir -p /home/kwadobot/servers/${app}/logs && touch /home/kwadobot/servers/PORTS.md && (grep -v '^| ${app} |' /home/kwadobot/servers/PORTS.md > /home/kwadobot/servers/PORTS.md.tmp || true) && printf '| %s | %s | %s | runit | %s | up |\n' '${app}' '${port}' '${url}' \"\$(date -Iseconds)\" >> /home/kwadobot/servers/PORTS.md.tmp && mv /home/kwadobot/servers/PORTS.md.tmp /home/kwadobot/servers/PORTS.md"
  ssh_fold3 "kwadobot-sv register ${app}"
  # termux-services runsvdir scans new services every ~5s before supervise/ok exists.
  local started=0 i
  for i in 1 2 3 4 5 6; do
    if ssh_fold3 "kwadobot-sv up ${app}" >/dev/null 2>&1; then
      started=1
      break
    fi
    sleep 2
  done
  if (( started == 0 )); then
    ssh_fold3 "kwadobot-sv up ${app}"
  fi
  echo "fold3: app '${app}' started at ${url}"
}

cmd_down() {
  if (( $# < 1 || $# > 2 )); then
    echo "fold3: usage: run-on.sh fold3 down <app> [--rm]" >&2
    exit 2
  fi
  local app="$1"
  local remove=0
  if [[ "${2:-}" == "--rm" ]]; then
    remove=1
  elif [[ -n "${2:-}" ]]; then
    echo "fold3: unknown option '$2' (expected --rm)" >&2
    exit 2
  fi
  validate_app "$app"

  ssh_fold3 "kwadobot-sv disable ${app}" || true
  ssh_fold3 "kwadobot-sv down ${app}" || true
  # Terminate the app PID and any child processes inside proot (proot does not always forward SIGTERM).
  local kill_py="import glob,os,signal; pf='/home/kwadobot/servers/${app}/pid'; root=int(open(pf).read()) if os.path.isfile(pf) else 0; tree={root} if root else set(); [tree.update(int(s.split('/')[2]) for s in glob.glob('/proc/[0-9]*/stat') if int(open(s).read().rsplit(')',1)[1].split()[1]) in tree) for _ in range(4)]; [os.kill(pid,signal.SIGTERM) for pid in sorted(tree,reverse=True) if pid!=os.getpid()]"
  ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- python3 -c \"${kill_py}\"" >/dev/null 2>&1 || true
  if (( remove )); then
    ssh_fold3 "proot-distro login --isolated --user kwadobot debian -- rm -rf /home/kwadobot/projects/${app} /home/kwadobot/servers/${app} && if [ -f /home/kwadobot/servers/PORTS.md ]; then (grep -v '^| ${app} |' /home/kwadobot/servers/PORTS.md > /home/kwadobot/servers/PORTS.md.tmp || true) && mv /home/kwadobot/servers/PORTS.md.tmp /home/kwadobot/servers/PORTS.md; fi"
    echo "fold3: stopped and removed '${app}'"
  else
    echo "fold3: stopped '${app}'"
  fi
}

cmd_sv() {
  if (( $# != 2 )); then
    echo "fold3: usage: run-on.sh fold3 sv <register|up|down|restart|status|disable> <app>" >&2
    exit 2
  fi
  local action="$1"
  local app="$2"

  case "$action" in
    register|up|down|restart|status|disable) ;;
    *)
      echo "fold3: invalid sv action '$action'" >&2
      exit 2
      ;;
  esac
  validate_app "$app"

  ssh_fold3 "kwadobot-sv $action $app"
}

main() {
  if (( $# < 1 )); then
    echo "fold3: missing action" >&2
    exit 2
  fi
  local action="$1"
  shift
  case "$action" in
    describe) cmd_describe "$@" ;;
    status)   cmd_status "$@" ;;
    exec)     cmd_exec "$@" ;;
    put)      cmd_put "$@" ;;
    sync)     cmd_sync "$@" ;;
    up)       cmd_up "$@" ;;
    down)     cmd_down "$@" ;;
    sv)       cmd_sv "$@" ;;
    *)
      echo "fold3: unsupported action '$action'" >&2
      exit 2
      ;;
  esac
}

main "$@"
