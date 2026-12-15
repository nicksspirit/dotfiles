#!/usr/bin/env bash
# run-on.sh — Local capacity inspector and pluggable remote target dispatcher.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(dirname "$SCRIPT_DIR")"
TARGETS_DIR="$SKILL_DIR/targets"

usage() {
  cat >&2 <<'USAGE'
Usage:
  run-on.sh check-local
  run-on.sh targets
  run-on.sh <target> <action> [args...]   (actions: status exec put sync up restart down apps stop-port logs,
                                            plus any target-specific ones in its TARGET.md)
USAGE
}

check_local() {
  local proc_dir="${RUN_ON_PROC_DIR:-/proc}"
  local cgroup_dir="${RUN_ON_CGROUP_DIR:-}"
  local cores load1 load5 load15 mem_total_kb mem_avail_kb mem_total_mb mem_avail_mb
  local cgroup_cpu="unlimited" cgroup_mem_limit_mb="unlimited" cgroup_mem_used_mb="unknown" cgroup_mem_avail_mb="unlimited"
  local offload="no" reason="within_local_capacity"

  if [[ -n "${RUN_ON_CPU_CORES:-}" ]]; then
    cores="$RUN_ON_CPU_CORES"
  elif command -v nproc >/dev/null 2>&1; then
    cores="$(nproc)"
  else
    cores="$(awk '/^processor[[:space:]]*:/ {c++} END {print (c > 0 ? c : 1)}' "$proc_dir/cpuinfo")"
  fi

  read -r load1 load5 load15 _ < "$proc_dir/loadavg"

  mem_total_kb="$(awk '/^MemTotal:/ {print $2; exit}' "$proc_dir/meminfo")"
  mem_avail_kb="$(awk '/^MemAvailable:/ {print $2; exit}' "$proc_dir/meminfo")"
  mem_total_mb=$(( mem_total_kb / 1024 ))
  mem_avail_mb=$(( mem_avail_kb / 1024 ))

  if [[ -z "$cgroup_dir" && -r "$proc_dir/self/cgroup" ]]; then
    local cg_rel
    cg_rel="$(awk -F: '$1 == "0" {print $3; exit}' "$proc_dir/self/cgroup")"
    if [[ -n "$cg_rel" && -d "/sys/fs/cgroup${cg_rel}" ]]; then
      cgroup_dir="/sys/fs/cgroup${cg_rel}"
    elif [[ -d "/sys/fs/cgroup" ]]; then
      cgroup_dir="/sys/fs/cgroup"
    fi
  fi

  if [[ -n "$cgroup_dir" && -d "$cgroup_dir" ]]; then
    if [[ -r "$cgroup_dir/cpu.max" ]]; then
      local q p
      read -r q p < "$cgroup_dir/cpu.max"
      if [[ "$q" != "max" && "$p" =~ ^[0-9]+$ && "$p" -gt 0 ]]; then
        cgroup_cpu="$(awk -v q="$q" -v p="$p" 'BEGIN {printf "%.2f_cores", q/p}')"
      fi
    fi
    if [[ -r "$cgroup_dir/memory.max" ]]; then
      local mmax mcur
      read -r mmax < "$cgroup_dir/memory.max"
      if [[ "$mmax" =~ ^[0-9]+$ ]]; then
        cgroup_mem_limit_mb=$(( mmax / 1048576 ))
        if [[ -r "$cgroup_dir/memory.current" ]]; then
          read -r mcur < "$cgroup_dir/memory.current"
          if [[ "$mcur" =~ ^[0-9]+$ ]]; then
            cgroup_mem_used_mb=$(( mcur / 1048576 ))
            cgroup_mem_avail_mb=$(( (mmax - mcur) / 1048576 ))
            if (( cgroup_mem_avail_mb < 0 )); then
              cgroup_mem_avail_mb=0
            fi
          fi
        fi
      fi
    fi
  fi

  if awk -v l="$load1" -v c="$cores" 'BEGIN {exit !(l + 0 >= c + 0)}'; then
    offload="yes"
    reason="high_cpu_load"
  elif (( mem_avail_mb < 512 )); then
    offload="yes"
    reason="low_host_memory"
  elif [[ "$cgroup_mem_avail_mb" =~ ^[0-9]+$ ]] && (( cgroup_mem_avail_mb < 512 )); then
    offload="yes"
    reason="low_cgroup_memory"
  fi

  cat <<OUT
cpu_cores=${cores}
load_avg=${load1},${load5},${load15}
mem_total_mb=${mem_total_mb}
mem_avail_mb=${mem_avail_mb}
cgroup_cpu=${cgroup_cpu}
cgroup_mem_limit_mb=${cgroup_mem_limit_mb}
cgroup_mem_used_mb=${cgroup_mem_used_mb}
cgroup_mem_avail_mb=${cgroup_mem_avail_mb}
offload_recommended=${offload}
reason=${reason}
OUT
}

# Each target is a folder: targets/<name>/adapter.sh (executable) + TARGET.md (agent notes).
list_targets() {
  local ready=0 dir name adapter desc why
  for dir in "$TARGETS_DIR"/*/; do
    name="$(basename "$dir")"
    adapter="$dir/adapter.sh"
    [[ "$name" =~ ^[a-z0-9][a-z0-9_-]*$ && -x "$adapter" ]] || continue
    desc="$("$adapter" describe 2>/dev/null || printf 'no description')"
    if why="$("$adapter" available 2>&1)"; then
      printf '%s\tready\t%s\n\tnotes: %s\n' "$name" "$desc" "${dir}TARGET.md"
      ready=1
    else
      printf '%s\tunavailable\t%s\n' "$name" "${why:-not reachable from this machine}"
    fi
  done
  if (( ready == 0 )); then
    echo "No target is usable from this machine; run the work locally." >&2
    exit 1
  fi
}

main() {
  if (( $# < 1 )); then
    usage
    exit 2
  fi

  case "$1" in
    check-local)
      shift
      if (( $# != 0 )); then
        echo "run-on: check-local takes no arguments" >&2
        exit 2
      fi
      check_local
      ;;
    targets)
      shift
      if (( $# != 0 )); then
        echo "run-on: targets takes no arguments" >&2
        exit 2
      fi
      list_targets
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      local target="$1"
      shift
      if [[ ! "$target" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
        echo "run-on: invalid target name '$target'" >&2
        exit 2
      fi
      local adapter="$TARGETS_DIR/${target}/adapter.sh" why
      if [[ ! -x "$adapter" ]]; then
        echo "run-on: unknown target '$target'. Targets:" >&2
        list_targets >&2 || true
        exit 2
      fi
      if ! why="$("$adapter" available 2>&1)"; then
        echo "run-on: target '$target' is unavailable on this machine: ${why}" >&2
        exit 2
      fi
      if (( $# < 1 )); then
        usage
        exit 2
      fi
      local action="$1"
      shift
      # The adapter owns its verb list and rejects what it does not support.
      if [[ ! "$action" =~ ^[a-z][a-z-]*$ || "$action" == describe || "$action" == available ]]; then
        echo "run-on: invalid action '$action'" >&2
        exit 2
      fi
      exec "$adapter" "$action" "$@"
      ;;
  esac
}

main "$@"
