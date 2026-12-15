#!/usr/bin/env bash
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/agents/skills/run-on"
RUN_ON="$SKILL_DIR/scripts/run-on.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Keep this machine's real run-on settings and SSH config out of the tests.
export RUN_ON_CONFIG_DIR="$TMP/config"
export RUN_ON_FOLD3_REGISTRY="$TMP/registry/fold3-apps.tsv"
export RUN_ON_FOLD3_SANDBOX=kwadobot

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  [[ "$haystack" == *"$needle"* ]] || fail "$msg (missing '$needle' in: $haystack)"
}

# --- 1. check-local fixtures ---
setup_proc() {
  local dir="$1" load="$2" avail_kb="$3"
  mkdir -p "$dir"
  printf '%s 0.20 0.15 1/100 1234\n' "$load" > "$dir/loadavg"
  cat > "$dir/meminfo" <<MEM
MemTotal:       4096000 kB
MemAvailable:   ${avail_kb} kB
MEM
}

setup_cgroup() {
  local dir="$1" max_bytes="$2" cur_bytes="$3"
  mkdir -p "$dir"
  printf '100000 100000\n' > "$dir/cpu.max"
  printf '%s\n' "$max_bytes" > "$dir/memory.max"
  printf '%s\n' "$cur_bytes" > "$dir/memory.current"
}

setup_proc "$TMP/proc-ok" "0.40" "2048000"
setup_cgroup "$TMP/cg-ok" "2147483648" "536870912"
out="$(RUN_ON_CPU_CORES=2 RUN_ON_PROC_DIR="$TMP/proc-ok" RUN_ON_CGROUP_DIR="$TMP/cg-ok" bash "$RUN_ON" check-local)"
assert_contains "$out" "offload_recommended=no" "healthy host should stay local"
assert_contains "$out" "cgroup_cpu=1.00_cores" "cgroup cpu should be parsed"

setup_proc "$TMP/proc-hot" "2.50" "2048000"
out="$(RUN_ON_CPU_CORES=2 RUN_ON_PROC_DIR="$TMP/proc-hot" RUN_ON_CGROUP_DIR="$TMP/cg-ok" bash "$RUN_ON" check-local)"
assert_contains "$out" "offload_recommended=yes" "high load should recommend offload"
assert_contains "$out" "reason=high_cpu_load" "high load reason"

setup_cgroup "$TMP/cg-tight" "2147483648" "1900000000"
out="$(RUN_ON_CPU_CORES=2 RUN_ON_PROC_DIR="$TMP/proc-ok" RUN_ON_CGROUP_DIR="$TMP/cg-tight" bash "$RUN_ON" check-local)"
assert_contains "$out" "offload_recommended=yes" "tight cgroup mem should recommend offload"
assert_contains "$out" "reason=low_cgroup_memory" "tight cgroup mem reason"

# --- 2. targets & dispatcher validation ---
printf 'Host other\n  HostName 10.0.0.1\n' > "$TMP/no_fold3_config"
out="$(RUN_ON_FOLD3_SSH_CONFIG="$TMP/no_fold3_config" bash "$RUN_ON" targets 2>&1 || true)"
assert_contains "$out" "fold3	unavailable	no 'Host sm-fold3' entry" "machine without fold3 should see it as unavailable"
assert_contains "$out" "run the work locally" "with no ready target, the agent is told to stay local"
if RUN_ON_FOLD3_SSH_CONFIG="$TMP/no_fold3_config" bash "$RUN_ON" fold3 status >/dev/null 2>&1; then
  fail "dispatcher must refuse an unavailable target"
fi
printf 'Host sm-fold3\n  HostName 10.0.0.2\n' > "$TMP/fold3_config"
out="$(RUN_ON_FOLD3_SSH_CONFIG="$TMP/fold3_config" bash "$RUN_ON" targets)"
assert_contains "$out" "fold3	ready" "machine with an sm-fold3 SSH entry should see fold3 ready"
assert_contains "$out" "targets/fold3/TARGET.md" "targets should point at the target notes"
out="$(RUN_ON_FOLD3_SANDBOX= RUN_ON_FOLD3_SSH_CONFIG="$TMP/fold3_config" bash "$RUN_ON" targets 2>&1 || true)"
assert_contains "$out" "RUN_ON_FOLD3_SANDBOX (the phone's sandbox user) is not set" "fold3 needs its sandbox user configured"

if bash "$RUN_ON" "../evil" status >/dev/null 2>&1; then
  fail "dispatcher must reject path traversal target"
fi
if bash "$RUN_ON" nonexistent status >/dev/null 2>&1; then
  fail "dispatcher must reject unknown target"
fi

# --- 3. fold3 adapter with stub ssh + stub rsync ---
STUB_SSH="$TMP/stub-ssh"
STUB_RSYNC="$TMP/stub-rsync"
STUB_CFG="$TMP/ssh_config"
STUB_LOG="$TMP/ssh.log"
STUB_RSYNC_LOG="$TMP/rsync.log"
STUB_STDIN="$TMP/ssh.stdin"

cat > "$STUB_CFG" <<'CFG'
Host sm-fold3
  HostName 100.98.46.112
  Port 8022
CFG

cat > "$STUB_SSH" <<'SSH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$STUB_LOG"
remote_cmd="${!#}"
case "$remote_cmd" in
  kwadobot-status)
    printf ' 02:00:00 up 1 day\n{"percentage": 82, "temperature": %s}\n' "${STUB_TEMP:-32.4}"
    ;;
  kwadobot-put\ *)
    cat > "$STUB_STDIN"
    printf 'kwadobot-ssh-gate: wrote /home/kwadobot/%s\n' "${remote_cmd#kwadobot-put }"
    ;;
  *"command -v rsync"*)
    printf '%s\n' "${STUB_REMOTE_RSYNC:-YES}"
    ;;
  *)
    printf 'OK: %s\n' "$remote_cmd"
    ;;
esac
SSH
chmod +x "$STUB_SSH"

cat > "$STUB_RSYNC" <<'RSYNC'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > "$STUB_RSYNC_LOG"
RSYNC
chmod +x "$STUB_RSYNC"

export RUN_ON_SSH_BIN="$STUB_SSH"
export RUN_ON_RSYNC_BIN="$STUB_RSYNC"
export RUN_ON_FOLD3_SSH_CONFIG="$STUB_CFG"
unset RUN_ON_FOLD3_SSH_HOST
export STUB_LOG STUB_RSYNC_LOG STUB_STDIN

: > "$STUB_LOG"
out="$(STUB_TEMP=32.4 bash "$RUN_ON" fold3 status)"
assert_contains "$out" '"temperature": 32.4' "status should print telemetry"
assert_contains "$(cat "$STUB_LOG")" " sm-fold3 " "default host should be sm-fold3"

if STUB_TEMP=46.0 bash "$RUN_ON" fold3 status >/dev/null 2>&1; then
  fail "status must fail closed at >= 45C"
fi

out="$(bash "$RUN_ON" fold3 exec -- 'whoami && pwd')"
assert_contains "$out" "proot-distro login --isolated --user kwadobot debian -- whoami && pwd" "exec must wrap proot-distro --isolated"

printf 'hello-fold3\n' > "$TMP/payload.txt"
out="$(bash "$RUN_ON" fold3 put "$TMP/payload.txt" projects/demo/payload.txt)"
assert_contains "$out" "wrote /home/kwadobot/projects/demo/payload.txt" "put from file"
[[ "$(cat "$STUB_STDIN")" == "hello-fold3" ]] || fail "put file bytes mismatch"

printf 'from-stdin\n' | bash "$RUN_ON" fold3 put - work/stdin.txt >/dev/null
[[ "$(cat "$STUB_STDIN")" == "from-stdin" ]] || fail "put stdin bytes mismatch"

if bash "$RUN_ON" fold3 put "$TMP/payload.txt" "../escape.txt" >/dev/null 2>&1; then
  fail "put must reject traversal"
fi
if bash "$RUN_ON" fold3 put "$TMP/payload.txt" "other/file.txt" >/dev/null 2>&1; then
  fail "put must reject paths outside projects/servers/work"
fi

# --- 4. sync (rsync primary + tar fallback) ---
mkdir -p "$TMP/myapp"
printf 'print("hi")\n' > "$TMP/myapp/app.py"

rm -f "$STUB_RSYNC_LOG"
out="$(STUB_REMOTE_RSYNC=YES bash "$RUN_ON" fold3 sync "$TMP/myapp" myapp)"
assert_contains "$out" "(via rsync)" "sync should use rsync when available on both sides"
assert_contains "$(cat "$STUB_RSYNC_LOG")" "--rsync-path=proot-distro login --isolated --user kwadobot debian -- rsync" "rsync-path must use isolated proot"
assert_contains "$(cat "$STUB_RSYNC_LOG")" "sm-fold3:/home/kwadobot/projects/myapp/" "rsync dest must target sm-fold3 projects/<app>/"
assert_contains "$(cat "$STUB_RSYNC_LOG")" "--filter=:- .gitignore" "rsync must read .gitignore"
assert_contains "$(cat "$STUB_RSYNC_LOG")" "--exclude=node_modules" "rsync must protect node_modules"

: > "$STUB_LOG"
out="$(STUB_REMOTE_RSYNC=NO bash "$RUN_ON" fold3 sync "$TMP/myapp" myapp 2>&1)"
assert_contains "$out" "(via tar)" "sync should fall back to tar when remote rsync missing"
assert_contains "$(cat "$STUB_LOG")" "kwadobot-put projects/myapp/.sync.tar.gz" "tar fallback must use kwadobot-put"

# --- 5. up / down / sv argument guards (lifecycle behaviour: tests/test_run_on_apps.py) ---
if bash "$RUN_ON" fold3 up myapp 8123 -- 'uv run python app.py' >/dev/null 2>&1; then
  fail "up must reject HA port 8123"
fi
if bash "$RUN_ON" fold3 up myapp --port 80 -- 'uv run python app.py' >/dev/null 2>&1; then
  fail "up must reject privileged port 80"
fi
if bash "$RUN_ON" fold3 up homeassistant -- 'true' >/dev/null 2>&1; then
  fail "up must reject forbidden app homeassistant"
fi
if bash "$RUN_ON" fold3 stop-port 8022 >/dev/null 2>&1; then
  fail "stop-port must reject sshd port 8022"
fi
if bash "$RUN_ON" fold3 exec -- 'nohup python app.py' >/dev/null 2>&1; then
  fail "exec must reject background servers"
fi

out="$(bash "$RUN_ON" fold3 sv status demo)"
assert_contains "$out" "kwadobot-sv status demo" "sv status"

if bash "$RUN_ON" fold3 sv restart homeassistant >/dev/null 2>&1; then
  fail "sv must block homeassistant"
fi
if bash "$RUN_ON" fold3 sv down sshd >/dev/null 2>&1; then
  fail "sv must block sshd"
fi

echo "PASS: all run-on tests passed"
