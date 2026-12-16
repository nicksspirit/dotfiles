#!/usr/bin/env bash
# Tests for agents/skills/run-on/targets/fold3/ssh-gate.sh, the fold3 SSH forced-command gate.
# The gate runs against stub Termux tools (proot-distro, sv, termux-battery-status, ...)
# that log their arguments instead of touching a phone.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE_SRC="$ROOT/agents/skills/run-on/targets/fold3/ssh-gate.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# arrange_phone <dir> <battery-json>: a fake Termux prefix plus a gate copy that uses it.
arrange_phone() {
  local dir="$1" battery="$2" tool
  mkdir -p "$dir/prefix/bin" "$dir/prefix/var/service"
  printf '%s\n' "$battery" > "$dir/battery.json"
  printf '#!/bin/sh\ncat "%s"\n' "$dir/battery.json" > "$dir/prefix/bin/termux-battery-status"
  printf '#!/bin/sh\nshift\nexec "$@"\n' > "$dir/prefix/bin/timeout"
  printf '#!/bin/sh\necho up 1 day\n' > "$dir/prefix/bin/uptime"
  for tool in proot-distro sv sv-enable sv-disable; do
    printf '#!/bin/sh\nprintf "%s %%s\\n" "$*" >> "%s"\n' "$tool" "$dir/calls.log" > "$dir/prefix/bin/$tool"
  done
  chmod 755 "$dir/prefix/bin/"*
  for tool in grep head mkdir cat chmod dirname; do
    ln -s "$(command -v "$tool")" "$dir/prefix/bin/$tool"
  done
  : > "$dir/calls.log"
  sed "s#^PREFIX=.*#PREFIX=\"$dir/prefix\"#" "$GATE_SRC" > "$dir/ssh-gate.sh"
}

# run_gate <dir> <sandbox-arg> <ssh-command>: prints "<exit>" then combined output and calls.
run_gate() {
  local dir="$1" sandbox="$2" cmd="$3" rc=0 out
  out="$(SSH_ORIGINAL_COMMAND="$cmd" sh "$dir/ssh-gate.sh" "$sandbox" 2>&1 </dev/null)" || rc=$?
  printf '%s\n%s\n%s\n' "$rc" "$out" "$(cat "$dir/calls.log")"
}

# name | sandbox arg | battery json | ssh command | expected exit | expected text (output or calls)
CASES=(
  'status_cool_prints_battery|nick|{"temperature": 30.5}|nick-status|0|"temperature": 30.5'
  'status_hot_refused|nick|{"temperature": 45.0}|nick-status|1|>= 45C'
  'no_temperature_refused|nick|{}|nick-status|1|could not read battery temperature'
  'guest_chain_runs_inside_guest|nick|{"temperature": 30}|proot-distro login --isolated --user nick debian -- touch a && ls|0|proot-distro login --isolated --user nick debian -- /bin/bash -c touch a && ls'
  'other_sandbox_guest_refused|nick|{"temperature": 30}|proot-distro login --isolated --user kwadobot debian -- id|1|command not permitted'
  'root_user_flag_refused|nick|{"temperature": 30}|proot-distro login --isolated --user root debian -- id|1|command not permitted'
  'raw_termux_command_refused|nick|{"temperature": 30}|cat ~/.ssh/authorized_keys|1|command not permitted'
  'other_sandbox_helper_refused|nick|{"temperature": 30}|kwadobot-status|1|command not permitted'
  'put_traversal_refused|nick|{"temperature": 30}|nick-put work/../../etc/x|1|invalid characters or traversal'
  'put_outside_workspace_refused|nick|{"temperature": 30}|nick-put etc/passwd|1|must start with projects/, servers/, or work/'
  'put_writes_inside_guest|nick|{"temperature": 30}|nick-put projects/app/a.txt|0|proot-distro login --isolated --user nick debian -- /bin/sh -e -c'
  'sv_homeassistant_refused|nick|{"temperature": 30}|nick-sv down homeassistant|1|forbidden'
  'sv_up_targets_sandbox_service|nick|{"temperature": 30}|nick-sv up web|0|sv up PREFIX/var/service/run-on-nick-web'
  'root_sandbox_arg_refused|root|{"temperature": 30}|root-status|1|invalid sandbox user'
  'empty_sandbox_arg_refused||{"temperature": 30}|-status|1|invalid sandbox user'
)

passed=0
for row in "${CASES[@]}"; do
  IFS='|' read -r name sandbox battery cmd want_rc want_text <<<"$row"

  # Arrange
  dir="$TMP/$name"
  arrange_phone "$dir" "$battery"

  # Act
  result="$(run_gate "$dir" "$sandbox" "$cmd")"

  # Assert
  result="${result//$dir\/prefix/PREFIX}"
  [[ "$(head -n 1 <<<"$result")" == "$want_rc" ]] || fail "$name: exit $(head -n 1 <<<"$result"), want $want_rc. Output: $result"
  [[ "$result" == *"$want_text"* ]] || fail "$name: missing '$want_text' in: $result"
  passed=$((passed + 1))
done

echo "test_run_on_ssh_gate: $passed cases passed"
