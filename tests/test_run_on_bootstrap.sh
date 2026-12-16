#!/usr/bin/env bash
# Tests for agents/skills/run-on/targets/fold3/bootstrap.sh with a fake ssh that answers
# `ssh -G` from fixed settings and logs every other call instead of reaching a phone.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOOTSTRAP="$ROOT/agents/skills/run-on/targets/fold3/bootstrap.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# arrange_machine <dir>: fresh HOME, SSH config with an admin host, fake ssh, config dir.
arrange_machine() {
  local dir="$1"
  mkdir -p "$dir/home/.ssh" "$dir/config"
  printf 'Host phone-admin\n  HostName 100.64.0.9\n  Port 8022\n  User u0_a1\n' > "$dir/home/.ssh/config"
  printf 'KEEP_ME=1\nRUN_ON_FOLD3_SANDBOX=old\n' > "$dir/config/fold3.env"
  cat > "$dir/fake-ssh" <<EOF
#!/usr/bin/env bash
if [[ "\$3" == -G ]]; then
  printf 'hostname 100.64.0.9\nport 8022\nuser u0_a1\n'
  exit 0
fi
cat > /dev/null
printf '%s\n' "\$*" >> "$dir/ssh.log"
EOF
  chmod 755 "$dir/fake-ssh"
}

# run_bootstrap <dir> <args...>: prints the exit code, then output.
run_bootstrap() {
  local dir="$1" rc=0 out
  shift
  out="$(HOME="$dir/home" RUN_ON_SSH_BIN="$dir/fake-ssh" RUN_ON_FOLD3_SSH_CONFIG="$dir/home/.ssh/config" \
    RUN_ON_CONFIG_DIR="$dir/config" bash "$BOOTSTRAP" "$@" 2>&1)" || rc=$?
  printf '%s\n%s\n' "$rc" "$out"
}

test_missing_sandbox_is_usage_error() {
  # Arrange
  local dir="$TMP/missing"
  arrange_machine "$dir"

  # Act
  local result
  result="$(run_bootstrap "$dir" --admin-host phone-admin --ports 5100-5199)"

  # Assert
  [[ "$(head -n 1 <<<"$result")" == 2 ]] || fail "missing --sandbox should exit 2: $result"
  [[ ! -e "$dir/ssh.log" ]] || fail "missing --sandbox must not contact the phone"
}

test_port_range_with_sshd_port_refused() {
  # Arrange
  local dir="$TMP/ports"
  arrange_machine "$dir"

  # Act
  local result
  result="$(run_bootstrap "$dir" --sandbox ana --admin-host phone-admin --ports 8000-8099)"

  # Assert
  [[ "$result" == *"must exclude 8022"* ]] || fail "range over 8022 should be refused: $result"
}

test_rerun_keeps_one_ssh_block_and_rewrites_settings() {
  # Arrange
  local dir="$TMP/rerun"
  arrange_machine "$dir"
  run_bootstrap "$dir" --sandbox ana --admin-host phone-admin --ports 5100-5199 > /dev/null
  : > "$dir/ssh.log"

  # Act
  local result
  result="$(run_bootstrap "$dir" --sandbox ana --admin-host phone-admin --ports 5100-5199 \
    --url-host phone.example.ts.net)"

  # Assert
  [[ "$(head -n 1 <<<"$result")" == 0 ]] || fail "bootstrap should succeed: $result"
  [[ "$(grep -c '^Host run-on-fold3-ana$' "$dir/home/.ssh/config")" == 1 ]] || fail "expected one Host block"
  grep -q "IdentityFile $dir/home/.ssh/run-on-fold3-ana" "$dir/home/.ssh/config" || fail "gated key not used"
  [[ "$(cat "$dir/config/fold3.env")" == "KEEP_ME=1
RUN_ON_FOLD3_SANDBOX=ana
RUN_ON_FOLD3_SSH_HOST=run-on-fold3-ana
RUN_ON_FOLD3_URL_HOST=phone.example.ts.net
RUN_ON_FOLD3_PORT_MIN=5100
RUN_ON_FOLD3_PORT_MAX=5199" ]] || fail "fold3.env wrong: $(cat "$dir/config/fold3.env")"
  [[ "$(grep -c '^-F .* phone-admin ' "$dir/ssh.log")" == 1 ]] || fail "expected one admin login: $(cat "$dir/ssh.log")"
  grep -q 'install-ssh-gate.sh" ana ' "$dir/ssh.log" || fail "installer not run for ana: $(cat "$dir/ssh.log")"
  grep -q 'run-on-fold3-ana ana-status' "$dir/ssh.log" || fail "gated status check missing"
}

test_without_ports_leaves_port_range_to_adapter() {
  # Arrange
  local dir="$TMP/noports"
  arrange_machine "$dir"

  # Act
  run_bootstrap "$dir" --sandbox ana --admin-host phone-admin > /dev/null

  # Assert
  ! grep -q '^RUN_ON_FOLD3_PORT_' "$dir/config/fold3.env" || fail "no --ports should write no port range"
  grep -q '^RUN_ON_FOLD3_URL_HOST=100.64.0.9$' "$dir/config/fold3.env" || fail "url host should default to HostName"
}

test_missing_sandbox_is_usage_error
test_without_ports_leaves_port_range_to_adapter
test_port_range_with_sshd_port_refused
test_rerun_keeps_one_ssh_block_and_rewrites_settings
echo "test_run_on_bootstrap: 4 tests passed"
