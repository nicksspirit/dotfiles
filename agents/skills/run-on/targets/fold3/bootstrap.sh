#!/usr/bin/env bash
# bootstrap.sh — one-time setup that lets this machine use fold3 as one sandbox user.
# Run by the phone's owner from this machine (it uses the owner's admin SSH access once).
#
#   bootstrap.sh --sandbox <user> --admin-host <ssh-host> [--url-host <host>] [--ports <min>-<max>]
#
#   --sandbox     Debian guest user that owns the workspace /home/<user> on the phone.
#   --admin-host  SSH host (from your SSH config) with an UNGATED Termux login, used only here.
#   --url-host    Host name printed in app URLs (e.g. the phone's Tailscale name).
#                 Default: the admin host's HostName.
#   --ports       App port range. Default: the adapter's (5000-5099). Ports that already
#                 answer, other sandboxes' included, are skipped when assigning.
#
# Steps (idempotent):
#   1. Create the gated key ~/.ssh/run-on-fold3-<user> (no passphrase: the gate is its limit).
#   2. Add "Host run-on-fold3-<user>" to the SSH config, copying the admin host's address.
#   3. Copy ssh-gate.sh + install-ssh-gate.sh + the public key to the phone and run install-ssh-gate.sh.
#   4. Write the run-on settings to fold3.env.
#   5. Check: ssh run-on-fold3-<user> <user>-status
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH_BIN="${RUN_ON_SSH_BIN:-ssh}"
SSH_CONFIG="${RUN_ON_FOLD3_SSH_CONFIG:-$HOME/.ssh/config}"
CONFIG_FILE="${RUN_ON_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/run-on}/fold3.env"

die() { echo "bootstrap: $*" >&2; exit 1; }
usage() { sed -n '4,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }

sandbox="" admin="" ports="" url_host=""
while (( $# )); do
  case "$1" in
    --sandbox) sandbox="${2:-}"; shift 2 ;;
    --admin-host) admin="${2:-}"; shift 2 ;;
    --ports) ports="${2:-}"; shift 2 ;;
    --url-host) url_host="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "bootstrap: unknown option '$1'" >&2; usage ;;
  esac
done

[[ -n "$sandbox" && -n "$admin" ]] || usage
[[ "$sandbox" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$sandbox" != root ]] || die "invalid sandbox user '$sandbox'"
[[ "$admin" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid admin host '$admin'"
port_min="" port_max=""
if [[ -n "$ports" ]]; then
  [[ "$ports" =~ ^([0-9]+)-([0-9]+)$ ]] || die "--ports must look like 5100-5199"
  port_min="${BASH_REMATCH[1]}" port_max="${BASH_REMATCH[2]}"
  (( port_min > 1024 && port_max <= 65535 && port_min <= port_max )) || die "port range must be within 1025-65535"
  (( !(port_min <= 8022 && 8022 <= port_max) && !(port_min <= 8123 && 8123 <= port_max) )) \
    || die "port range must exclude 8022 (sshd) and 8123 (Home Assistant)"
fi

alias_host="run-on-fold3-$sandbox"
key="$HOME/.ssh/run-on-fold3-$sandbox"

# Address of the phone, from the admin host's effective SSH settings.
ssh_g() { "$SSH_BIN" -F "$SSH_CONFIG" -G "$admin" | awk -v k="$1" '$1 == k { print $2; exit }'; }
hostname="$(ssh_g hostname)" port="$(ssh_g port)" user="$(ssh_g user)"
[[ -n "$hostname" && -n "$user" ]] || die "could not read HostName/User for '$admin' from $SSH_CONFIG"
url_host="${url_host:-$hostname}"
[[ "$url_host" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid url host '$url_host'"

echo "== 1. gated key $key"
[[ -f "$key" ]] || ssh-keygen -q -t ed25519 -N '' -C "run-on fold3 sandbox $sandbox" -f "$key"

echo "== 2. SSH config: Host $alias_host"
begin="# >>> run-on fold3 sandbox $sandbox"
end="# <<< run-on fold3 sandbox $sandbox"
tmp="$(mktemp)"
if [[ -f "$SSH_CONFIG" ]]; then
  awk -v b="$begin" -v e="$end" '$0 == b { skip = 1 } !skip { print } $0 == e { skip = 0 }' "$SSH_CONFIG" > "$tmp"
fi
cat >> "$tmp" <<EOF
$begin
Host $alias_host
  HostName $hostname
  Port ${port:-8022}
  User $user
  IdentityAgent none
  IdentityFile $key
  IdentitiesOnly yes
$end
EOF
install -m 600 "$tmp" "$SSH_CONFIG"
rm -f "$tmp"

echo "== 3. install the gate on the phone (via $admin; one SSH login)"
stage="$(mktemp -d)"
cp "$HERE/ssh-gate.sh" "$HERE/install-ssh-gate.sh" "$stage/"
cp "$key.pub" "$stage/key.pub"
remote_dir="\$HOME/.run-on-bootstrap-$sandbox"
tar -czf - -C "$stage" . | "$SSH_BIN" -F "$SSH_CONFIG" "$admin" \
  "d=$remote_dir; rm -rf \"\$d\" && mkdir -p \"\$d\" && tar -xzf - -C \"\$d\" && bash \"\$d/install-ssh-gate.sh\" $sandbox \"\$d/key.pub\"; rc=\$?; rm -rf \"\$d\"; exit \$rc"
rm -rf "$stage"

echo "== 4. run-on settings: $CONFIG_FILE"
mkdir -p "$(dirname "$CONFIG_FILE")"
tmp="$(mktemp)"
[[ -f "$CONFIG_FILE" ]] && grep -vE '^RUN_ON_FOLD3_(SANDBOX|SSH_HOST|URL_HOST|PORT_MIN|PORT_MAX)=' "$CONFIG_FILE" > "$tmp" || true
printf 'RUN_ON_FOLD3_SANDBOX=%s\nRUN_ON_FOLD3_SSH_HOST=%s\nRUN_ON_FOLD3_URL_HOST=%s\n' \
  "$sandbox" "$alias_host" "$url_host" >> "$tmp"
[[ -z "$port_min" ]] || printf 'RUN_ON_FOLD3_PORT_MIN=%s\nRUN_ON_FOLD3_PORT_MAX=%s\n' "$port_min" "$port_max" >> "$tmp"
install -m 644 "$tmp" "$CONFIG_FILE"
rm -f "$tmp"

echo "== 5. check"
"$SSH_BIN" -F "$SSH_CONFIG" "$alias_host" "$sandbox-status" </dev/null \
  || die "the gated login failed; if runsvdir or Termux:API was just installed, restart Termux and retry"
echo "bootstrap: done. Next: run-on.sh fold3 status"
