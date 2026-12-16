#!/data/data/com.termux/files/usr/bin/bash
# install-ssh-gate.sh — one-time fold3 setup for one sandbox user. Runs IN TERMUX on the phone,
# from the owner's (admin) SSH session; bootstrap.sh copies it there and runs it.
#
#   bash install-ssh-gate.sh <sandbox> <public-key-file>
#
# Idempotent. Creates the Debian guest user <sandbox> with ~/projects, ~/servers, ~/work,
# installs the guest tools the adapter needs (python3, rsync), installs ssh-gate.sh as
# $PREFIX/local/bin/run-on-fold3-ssh-gate, and binds the key to that gate and sandbox in
# ~/.ssh/authorized_keys (replacing any earlier line for the same key).
set -euo pipefail

SANDBOX="${1:-}"
PUBKEY_FILE="${2:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE_SRC="${RUN_ON_GATE_SRC:-$HERE/ssh-gate.sh}"
GATE="$PREFIX/local/bin/run-on-fold3-ssh-gate"
AUTH="$HOME/.ssh/authorized_keys"

die() { echo "install-ssh-gate: $*" >&2; exit 1; }

[[ "$SANDBOX" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$SANDBOX" != root ]] \
  || die "usage: install-ssh-gate.sh <sandbox> <public-key-file>  (sandbox: lowercase, not root)"
[[ -r "$PUBKEY_FILE" ]] || die "public key file not readable: $PUBKEY_FILE"
[[ -r "$GATE_SRC" ]] || die "ssh-gate.sh not found next to this script ($GATE_SRC)"
PUBKEY="$(tr -d '\r' < "$PUBKEY_FILE")"
[[ "$PUBKEY" =~ ^(ssh-ed25519|ecdsa-sha2-nistp[0-9]+|ssh-rsa)\ [A-Za-z0-9+/=]+(\ [^\"]*)?$ && "$PUBKEY" != *$'\n'* ]] \
  || die "not a single OpenSSH public key line: $PUBKEY_FILE"
KEY_BODY="$(awk '{ print $2 }' <<<"$PUBKEY")"

echo "== Termux packages"
missing=()
command -v proot-distro >/dev/null || missing+=(proot-distro)
command -v sv-enable >/dev/null || missing+=(termux-services)
command -v termux-battery-status >/dev/null || missing+=(termux-api)
(( ${#missing[@]} == 0 )) || pkg install -y "${missing[@]}"

echo "== Debian guest"
# Check by logging in: rootfs paths differ across proot-distro versions, and "install"
# fails with "container is busy" while another sandbox's guest is running.
proot-distro login --isolated debian -- true >/dev/null 2>&1 || proot-distro install debian

echo "== guest user '$SANDBOX'"
proot-distro login --isolated debian -- /bin/bash -e -c '
  user="$1"
  id -u "$user" >/dev/null 2>&1 || useradd -m -s /bin/bash "$user"
  if ! command -v python3 >/dev/null || ! command -v rsync >/dev/null || ! command -v curl >/dev/null; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3 rsync curl ca-certificates procps
  fi
  su - "$user" -c "mkdir -p ~/projects ~/servers ~/work && touch ~/servers/PORTS.md"
' bash "$SANDBOX"

echo "== gate -> $GATE"
mkdir -p "$(dirname "$GATE")"
install -m 755 "$GATE_SRC" "$GATE"

echo "== authorized_keys"
mkdir -p "$HOME/.ssh"
touch "$AUTH"
chmod 700 "$HOME/.ssh"
tmp="$(mktemp "$AUTH.XXXXXX")"
grep -vF "$KEY_BODY" "$AUTH" > "$tmp" || true
printf 'restrict,command="%s %s" %s\n' "$GATE" "$SANDBOX" "$PUBKEY" >> "$tmp"
chmod 600 "$tmp"
mv -f "$tmp" "$AUTH"

if ! pgrep -x runsvdir >/dev/null 2>&1; then
  echo "NOTE: runsvdir is not running. Close every Termux session and reopen Termux so termux-services starts it."
fi
echo "install-ssh-gate: sandbox '$SANDBOX' ready; its key reaches only $GATE $SANDBOX."
