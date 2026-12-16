#!/usr/bin/env bash
# adapter.sh — run-on adapter for the fold3 target: a phone running Termux, whose SSH forced-command
# gate puts every command into an isolated Debian guest as one sandbox user.
# Target rules for the agent live in TARGET.md next to this file.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT_OWNERS_PY="$SCRIPT_DIR/port_owners.py"

# Per-machine settings: KEY=VALUE lines in fold3.env; environment variables win.
CONFIG_FILE="${RUN_ON_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/run-on}/fold3.env"
CONFIG_KEYS=" RUN_ON_FOLD3_SANDBOX RUN_ON_FOLD3_SSH_CONFIG RUN_ON_FOLD3_SSH_HOST RUN_ON_FOLD3_URL_HOST RUN_ON_FOLD3_REGISTRY RUN_ON_FOLD3_DOMAIN RUN_ON_FOLD3_PORT_MIN RUN_ON_FOLD3_PORT_MAX "
if [[ -r "$CONFIG_FILE" ]]; then
  while IFS='=' read -r key value; do
    [[ "$CONFIG_KEYS" == *" $key "* && -z "${!key:-}" ]] && printf -v "$key" '%s' "$value"
  done < "$CONFIG_FILE"
fi

SSH_BIN="${RUN_ON_SSH_BIN:-ssh}"
RSYNC_BIN="${RUN_ON_RSYNC_BIN:-rsync}"
SSH_CONFIG="${RUN_ON_FOLD3_SSH_CONFIG:-$HOME/.ssh/config}"
SSH_HOST="${RUN_ON_FOLD3_SSH_HOST:-sm-fold3}"
# Host name printed in direct app URLs (e.g. the phone's MagicDNS name); the SSH alias by default.
URL_HOST="${RUN_ON_FOLD3_URL_HOST:-$SSH_HOST}"
# The guest user the phone's gate allows. It names the workspace (/home/<sandbox>) and the
# gate's helper commands (<sandbox>-put, <sandbox>-sv, <sandbox>-status).
SANDBOX="${RUN_ON_FOLD3_SANDBOX:-}"
WS="/home/${SANDBOX}"

# App registry (app<TAB>port): the single source of truth for which port an app owns.
# A name service on this machine may turn it into http://<app>.<domain> routes; with no
# domain configured, apps are reached at http://<url-host>:<port>.
REGISTRY="${RUN_ON_FOLD3_REGISTRY:-${XDG_STATE_HOME:-$HOME/.local/state}/run-on/fold3-apps.tsv}"
APPS_DOMAIN="${RUN_ON_FOLD3_DOMAIN:-}"
PORT_MIN="${RUN_ON_FOLD3_PORT_MIN:-5000}"
PORT_MAX="${RUN_ON_FOLD3_PORT_MAX:-5099}"
READY_SECS="${RUN_ON_FOLD3_READY_SECS:-30}"
GUEST="proot-distro login --isolated --user ${SANDBOX} debian --"

die() {
  echo "fold3: $*" >&2
  exit 1
}

ssh_fold3() {
  if [[ ! -r "$SSH_CONFIG" ]]; then
    die "SSH config not readable: $SSH_CONFIG"
  fi
  "$SSH_BIN" -F "$SSH_CONFIG" "$SSH_HOST" "$1"
}

# Run port_owners.py inside the guest by streaming it over stdin.
port_owners() {
  local out
  out="$(ssh_fold3 "$GUEST python3 - --home ${WS} $*" < "$PORT_OWNERS_PY")" || true
  [[ -n "$out" ]] || die "port_owners.py returned nothing; the guest needs python3 for port management. Tell the user."
  printf '%s\n' "$out"
}

validate_app() {
  local app="$1"
  case "$app" in
    sshd|homeassistant|apps)
      echo "fold3: app name '$app' is reserved" >&2
      exit 2
      ;;
    *[!a-z0-9_-]*|-*|"")
      echo "fold3: invalid app name '$app' (use lowercase a-z, 0-9, _, -)" >&2
      exit 2
      ;;
  esac
}

validate_port() {
  local port="$1"
  if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port <= 1024 || port > 65535 )) || (( port == 8022 || port == 8123 )); then
    echo "fold3: invalid port '$port' (must be 1025-65535, excluding 8022 and 8123)" >&2
    exit 2
  fi
}

# app_url <app> <port>: the name URL when a domain is configured, else the direct URL.
app_url() {
  if [[ -n "$APPS_DOMAIN" ]]; then
    printf 'http://%s.%s' "${1//_/-}" "$APPS_DOMAIN"
  else
    direct_url "$2"
  fi
}

direct_url() {
  printf 'http://%s:%s' "$URL_HOST" "$1"
}

# --- registry -----------------------------------------------------------------

registry_lock() {
  mkdir -p "$(dirname "$REGISTRY")"
  exec 9>"$REGISTRY.lock"
  flock -w 60 9 || die "registry is locked by another run-on command; retry in a minute"
}

registry_get() {
  [[ -f "$REGISTRY" ]] || return 0
  awk -F'\t' -v a="$1" '$1 == a { print $2; exit }' "$REGISTRY"
}

registry_app_for_port() {
  [[ -f "$REGISTRY" ]] || return 0
  awk -F'\t' -v p="$1" '$2 == p { print $1; exit }' "$REGISTRY"
}

registry_csv() {
  [[ -f "$REGISTRY" ]] || return 0
  awk -F'\t' 'NF == 2 { printf "%s%s:%s", (n++ ? "," : ""), $1, $2 }' "$REGISTRY"
}

registry_write() {
  # registry_write <app> [port]: set (with port) or delete (without) one row, atomically.
  local app="$1" port="${2:-}" tmp
  tmp="$(mktemp "$REGISTRY.XXXXXX")"
  if [[ -f "$REGISTRY" ]]; then
    awk -F'\t' -v a="$app" 'NF == 2 && $1 != a' "$REGISTRY" > "$tmp"
  fi
  if [[ -n "$port" ]]; then
    printf '%s\t%s\n' "$app" "$port" >> "$tmp"
  fi
  sort -o "$tmp" "$tmp"
  chmod 644 "$tmp"
  mv -f "$tmp" "$REGISTRY"
}

# --- guest bookkeeping --------------------------------------------------------

ports_md_set() {
  # ports_md_set <app> <port> <state>   (state "remove" deletes the row)
  local app="$1" port="$2" state="$3" row=""
  if [[ "$state" != remove ]]; then
    row="printf '| %s | %s | %s | runit | %s | %s |\n' '${app}' '${port}' '$(app_url "$app" "$port")' \"\$(date -Iseconds)\" '${state}' >> ${WS}/servers/PORTS.md.tmp && "
  fi
  ssh_fold3 "$GUEST touch ${WS}/servers/PORTS.md && (grep -v '^| ${app} |' ${WS}/servers/PORTS.md > ${WS}/servers/PORTS.md.tmp || true) && ${row}mv ${WS}/servers/PORTS.md.tmp ${WS}/servers/PORTS.md"
}

sv_quiet() {
  ssh_fold3 "${SANDBOX}-sv $1 $2" >/dev/null 2>&1 || true
}

sv_up_with_retry() {
  local app="$1" i
  # termux-services runsvdir scans new services every ~5s before supervise/ok exists.
  for i in 1 2 3 4 5 6; do
    if ssh_fold3 "${SANDBOX}-sv up ${app}" >/dev/null 2>&1; then
      return 0
    fi
    sleep "${RUN_ON_FOLD3_SV_RETRY_SECS:-2}"
  done
  ssh_fold3 "${SANDBOX}-sv up ${app}"
}

# Stop supervision and every process of the app; fail if anything survives.
stop_app() {
  local app="$1" out
  sv_quiet down "$app"
  out="$(port_owners stop-app "$app")"
  if [[ "$(jq -r '.ok' <<<"$out" 2>/dev/null)" != true ]]; then
    echo "$out" >&2
    die "could not stop every process of '$app' (survivors above). Tell the user."
  fi
  jq -r '"fold3: stopped \(.stopped | length) process(es) of \(.app)"' <<<"$out"
}

wait_ready() {
  local app="$1" port="$2" out
  out="$(port_owners wait-port "$port" "$READY_SECS")"
  if [[ "$(jq -r '.ok' <<<"$out" 2>/dev/null)" != true ]]; then
    echo "fold3: '${app}' did not start listening on port ${port} within ${READY_SECS}s. Last log lines:" >&2
    ssh_fold3 "$GUEST tail -n 30 ${WS}/servers/${app}/logs/app.log" >&2 || true
    sv_quiet down "$app"
    ports_md_set "$app" "$port" down
    echo "fold3: stopped '${app}' (it keeps port ${port}). Fix the cause, then: run-on.sh fold3 restart ${app}" >&2
    exit 1
  fi
}

port_state() {
  # State of <app>:<port> once the app's own processes are gone: down = port is free.
  port_owners status "$1:$2" | jq -c '.apps[0]'
}

assign_port() {
  local status_json="$1" used p
  used=" $(jq -r '[.apps[].port, .other_listeners[].port] | map(tostring) | join(" ")' <<<"$status_json") "
  # Other sandboxes' listeners are invisible to status, so also skip every port that answers.
  used+="$(port_owners open-ports "$PORT_MIN" "$PORT_MAX" | jq -r '.open | map(tostring) | join(" ")') "
  if [[ -f "$REGISTRY" ]]; then
    used+="$(awk -F'\t' '{ printf "%s ", $2 }' "$REGISTRY")"
  fi
  for (( p = PORT_MIN; p <= PORT_MAX; p++ )); do
    (( p == 8022 || p == 8123 )) && continue
    [[ "$used" == *" $p "* ]] && continue
    echo "$p"
    return 0
  done
  die "no free port in ${PORT_MIN}-${PORT_MAX}; run 'run-on.sh fold3 apps' and stop orphans or remove unused apps"
}

# --- verbs ----------------------------------------------------------------------

cmd_describe() {
  echo "Galaxy Z Fold3 phone: isolated Debian sandbox over Termux SSH ($SSH_HOST)"
}

# available: exit 0 when this machine can use fold3 (no network call).
cmd_available() {
  if [[ ! "$SANDBOX" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    echo "RUN_ON_FOLD3_SANDBOX (the phone's sandbox user) is not set in $CONFIG_FILE; set fold3 up with $SCRIPT_DIR/bootstrap.sh"
    return 1
  fi
  if [[ ! -r "$SSH_CONFIG" ]]; then
    echo "no readable SSH config at $SSH_CONFIG"
    return 1
  fi
  if ! grep -qiE "^[[:space:]]*Host([[:space:]]+[^#]*)?[[:space:]]${SSH_HOST}([[:space:]]|\$)" "$SSH_CONFIG"; then
    echo "no 'Host $SSH_HOST' entry in $SSH_CONFIG"
    return 1
  fi
}

cmd_status() {
  if (( $# != 0 )); then
    echo "fold3: status takes no arguments" >&2
    exit 2
  fi
  local out temp whole
  out="$(ssh_fold3 "${SANDBOX}-status")"
  printf '%s\n' "$out"

  temp="$(printf '%s' "$out" | grep -oE '"temperature":[[:space:]]*[0-9]+(\.[0-9]+)?' | grep -oE '[0-9]+(\.[0-9]+)?' | head -n1 || true)"
  if [[ -z "$temp" ]]; then
    die "ERROR: could not parse battery temperature from ${SANDBOX}-status"
  fi
  whole="${temp%%.*}"
  if (( whole >= 45 )); then
    die "ERROR: battery temperature ${temp}C >= 45C — refusing work. Tell the user."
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
  # Background servers started here have no owner and leak ports; servers go through `up`.
  if [[ "$cmd" =~ (^|[^[:alnum:]_])(nohup|setsid|disown)([^[:alnum:]_]|$) || "$cmd" =~ \&[[:space:]]*$ ]]; then
    echo "fold3: exec refuses background processes (nohup/setsid/disown/trailing &). Start servers with: run-on.sh fold3 up <app> -- '<cmd>'" >&2
    exit 2
  fi
  ssh_fold3 "$GUEST $cmd"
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
    ssh_fold3 "${SANDBOX}-put $rel"
  else
    if [[ ! -f "$src" || ! -r "$src" ]]; then
      die "local file not readable: $src"
    fi
    ssh_fold3 "${SANDBOX}-put $rel" < "$src"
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
    die "SSH config not readable: $SSH_CONFIG"
  fi

  local remote_has_rsync
  remote_has_rsync="$(ssh_fold3 "$GUEST mkdir -p ${WS}/projects/$app && (command -v rsync >/dev/null 2>&1 && echo YES || echo NO)")"

  if command -v "$RSYNC_BIN" >/dev/null 2>&1 && [[ "$remote_has_rsync" == *YES* ]]; then
    # shortcut: rsync :- .gitignore covers standard globs/dirs but not rare git !negation rules; switch to git ls-files if needed.
    "$RSYNC_BIN" -az --delete \
      --exclude='.git' --exclude='.venv' --exclude='node_modules' --filter=':- .gitignore' \
      -e "$SSH_BIN -F $SSH_CONFIG" \
      --rsync-path="$GUEST rsync" \
      "${local_dir%/}/" "${SSH_HOST}:${WS}/projects/${app}/"
    echo "fold3: synced ${local_dir} -> ${WS}/projects/${app} (via rsync)"
  else
    echo "fold3: remote rsync not installed; falling back to tar via ${SANDBOX}-put" >&2
    tar -czf - \
      --exclude='.git' --exclude='.venv' --exclude='node_modules' --exclude-ignore='.gitignore' \
      -C "$local_dir" . | ssh_fold3 "${SANDBOX}-put projects/${app}/.sync.tar.gz"
    ssh_fold3 "$GUEST tar -xzf ${WS}/projects/${app}/.sync.tar.gz -C ${WS}/projects/${app} && rm -f ${WS}/projects/${app}/.sync.tar.gz"
    echo "fold3: synced ${local_dir} -> ${WS}/projects/${app} (via tar)"
  fi
}

cmd_up() {
  local usage="usage: run-on.sh fold3 up <app> [--port <port>] -- '<start-command>'"
  if (( $# < 2 )); then
    echo "fold3: $usage" >&2
    exit 2
  fi
  local app="$1" requested=""
  shift
  if [[ "$1" == "--port" ]]; then
    (( $# >= 2 )) || { echo "fold3: $usage" >&2; exit 2; }
    requested="$2"
    shift 2
  elif [[ "$1" =~ ^[0-9]+$ ]]; then
    requested="$1"   # legacy positional port
    shift
  fi
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  if (( $# == 0 )); then
    echo "fold3: missing start command; $usage" >&2
    exit 2
  fi
  local start_cmd="$*"
  validate_app "$app"
  [[ -z "$requested" ]] || validate_port "$requested"

  registry_lock
  local owned port other state
  owned="$(registry_get "$app")"
  if [[ -n "$requested" && -n "$owned" && "$requested" != "$owned" ]]; then
    die "'${app}' already owns port ${owned}. Keep it (omit --port), or move it with: run-on.sh fold3 down ${app} --rm, then up again."
  fi
  if [[ -n "$requested" ]]; then
    other="$(registry_app_for_port "$requested")"
    if [[ -n "$other" && "$other" != "$app" ]]; then
      die "port ${requested} belongs to app '${other}'. Omit --port to get a free one."
    fi
  fi

  if [[ -n "$requested" ]]; then
    port="$requested"
  elif [[ -n "$owned" ]]; then
    port="$owned"
  else
    port="$(assign_port "$(port_owners status "$(registry_csv)")")"
  fi

  # Restart semantics: the previous instance of this app goes first, whatever port it used.
  stop_app "$app"

  local holder
  holder="$(port_state "$app" "$port")"
  state="$(jq -r '.state' <<<"$holder")"
  if [[ "$state" != down ]]; then
    jq . <<<"$holder" >&2
    die "port ${port} is still held by another process (above). Inspect with 'run-on.sh fold3 apps'; free an orphan with 'run-on.sh fold3 stop-port ${port}'. Do not pick a different port."
  fi

  cat <<RUNSCRIPT | ssh_fold3 "${SANDBOX}-put servers/${app}/run"
#!/usr/bin/env bash
set -euo pipefail
export PATH="\$HOME/.local/bin:\$PATH"
# HOME marks the process as the sandbox's; RUN_ON_APP names its app (see port_owners.py).
export HOME=${WS} RUN_ON_APP=${app} PORT=${port} HOST=0.0.0.0
srv=${WS}/servers/${app}
echo "\$\$" > "\$srv/pid"
mkdir -p "\$srv/logs"
log="\$srv/logs/app.log"
if [ -f "\$log" ] && [ "\$(stat -c %s "\$log")" -gt 5242880 ]; then mv -f "\$log" "\$log.1"; fi
exec >>"\$log" 2>&1
echo "=== \$(date -Iseconds) starting ${app} on port \$PORT"
cd "${WS}/projects/${app}"
exec bash -c $(printf '%q' "$start_cmd")
RUNSCRIPT

  ssh_fold3 "$GUEST chmod 755 ${WS}/servers/${app}/run && mkdir -p ${WS}/servers/${app}/logs"
  ssh_fold3 "${SANDBOX}-sv register ${app}" >/dev/null
  registry_write "$app" "$port"
  ports_md_set "$app" "$port" up
  sv_up_with_retry "$app"
  wait_ready "$app" "$port"

  echo "fold3: app '${app}' is up on port ${port}"
  echo "fold3: url    $(app_url "$app" "$port")"
  echo "fold3: direct $(direct_url "$port")"
}

cmd_restart() {
  if (( $# != 1 )); then
    echo "fold3: usage: run-on.sh fold3 restart <app>" >&2
    exit 2
  fi
  local app="$1" port state
  validate_app "$app"
  registry_lock
  port="$(registry_get "$app")"
  [[ -n "$port" ]] || die "'${app}' is not registered; start it with: run-on.sh fold3 up ${app} -- '<cmd>'"

  stop_app "$app"
  state="$(port_state "$app" "$port" | jq -r '.state')"
  if [[ "$state" != down ]]; then
    die "port ${port} is held by another process; run 'run-on.sh fold3 apps' and 'run-on.sh fold3 stop-port ${port}'"
  fi
  ssh_fold3 "${SANDBOX}-sv register ${app}" >/dev/null
  ports_md_set "$app" "$port" up
  sv_up_with_retry "$app"
  wait_ready "$app" "$port"
  echo "fold3: app '${app}' restarted on port ${port}: $(app_url "$app" "$port")"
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
  registry_lock

  local port state
  port="$(registry_get "$app")"
  sv_quiet disable "$app"
  stop_app "$app"
  if [[ -n "$port" ]]; then
    state="$(port_state "$app" "$port" | jq -r '.state')"
    if [[ "$state" != down ]]; then
      echo "fold3: WARNING: port ${port} is still held by a process outside '${app}'; see 'run-on.sh fold3 apps'" >&2
    fi
  fi

  if (( remove )); then
    ssh_fold3 "$GUEST rm -rf ${WS}/projects/${app} ${WS}/servers/${app}"
    ports_md_set "$app" "${port:--}" remove
    registry_write "$app"
    echo "fold3: stopped and removed '${app}' (port ${port:-none} released)"
  else
    [[ -z "$port" ]] || ports_md_set "$app" "$port" down
    echo "fold3: stopped '${app}' (keeps port ${port:-none}; 'restart ${app}' brings it back)"
  fi
}

cmd_apps() {
  if (( $# != 0 )); then
    echo "fold3: apps takes no arguments" >&2
    exit 2
  fi
  local out
  out="$(port_owners status "$(registry_csv)")"
  if [[ "$(jq -r '.net_visible' <<<"$out")" != true ]]; then
    echo "NOTE: Android hides /proc/net/tcp, so ports come from how each process was started (PORT, --port)."
    echo "      Foreign listeners are not shown; port ? means a sandbox server whose port is unknown."
    echo
  fi
  jq -r --arg dom "$APPS_DOMAIN" --arg host "$SSH_HOST" '
    def pids: map(.pid | tostring) | join(",");
    def cmd: .procs[0].cmd | if length > 60 then .[:57] + "..." else . end;
    "APP\tPORT\tSTATE\tPIDS\tURL / COMMAND",
    (.apps[] | "\(.app)\t\(.port)\t\(.state)\t\(.holder.procs // [] | pids | if . == "" then "-" else . end)\t"
       + (if $dom == "" then "http://\($host):\(.port)" else "http://\(.app | gsub("_"; "-")).\($dom)" end)),
    (.other_listeners[] | select(.owned) | "\(.app // "-")\t\(.port // "?")\torphan\t\(.procs | pids)\t\(cmd)"),
    (.other_listeners[] | select(.owned | not) | "-\t\(.port)\tforeign\t-\tleave alone")
  ' <<<"$out" | column -t -s $'\t'
  if jq -e '[.other_listeners[] | select(.owned)] | length > 0' <<<"$out" >/dev/null; then
    echo
    echo "Orphans: free one port with 'stop-port <port>'; 'down <app>' stops every copy of an app, port ? included."
  fi
}

cmd_stop_port() {
  if (( $# != 1 )); then
    echo "fold3: usage: run-on.sh fold3 stop-port <port>" >&2
    exit 2
  fi
  local port="$1" app out
  validate_port "$port"
  registry_lock
  app="$(registry_app_for_port "$port")"
  if [[ -n "$app" ]]; then
    # Supervised apps respawn when killed; take runit out of the loop first.
    sv_quiet down "$app"
    ports_md_set "$app" "$port" down
    echo "fold3: port ${port} belongs to app '${app}'; supervision stopped (bring it back with: restart ${app})"
  fi
  out="$(port_owners stop-port "$port")"
  jq . <<<"$out"
  [[ "$(jq -r '.ok' <<<"$out")" == true ]] || die "port ${port} was not freed (see above). Tell the user."
}

cmd_logs() {
  if (( $# < 1 || $# > 2 )); then
    echo "fold3: usage: run-on.sh fold3 logs <app> [lines]" >&2
    exit 2
  fi
  local app="$1" lines="${2:-50}"
  validate_app "$app"
  [[ "$lines" =~ ^[0-9]+$ ]] || { echo "fold3: lines must be a number" >&2; exit 2; }
  ssh_fold3 "$GUEST tail -n ${lines} ${WS}/servers/${app}/logs/app.log"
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

  ssh_fold3 "${SANDBOX}-sv $action $app"
}

main() {
  if (( $# < 1 )); then
    echo "fold3: missing action" >&2
    exit 2
  fi
  local action="$1"
  shift
  case "$action" in
    describe)  cmd_describe "$@" ;;
    available) cmd_available "$@" ;;
    status)    cmd_status "$@" ;;
    exec)      cmd_exec "$@" ;;
    put)       cmd_put "$@" ;;
    sync)      cmd_sync "$@" ;;
    up)        cmd_up "$@" ;;
    restart)   cmd_restart "$@" ;;
    down)      cmd_down "$@" ;;
    apps)      cmd_apps "$@" ;;
    stop-port) cmd_stop_port "$@" ;;
    logs)      cmd_logs "$@" ;;
    sv)        cmd_sv "$@" ;;
    *)
      echo "fold3: unsupported action '$action'" >&2
      exit 2
      ;;
  esac
}

main "$@"
