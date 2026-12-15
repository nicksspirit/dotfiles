#!/usr/bin/env bash
# Stand-in for `ssh -F cfg sm-fold3 '<cmd>'` that emulates kwadobot-ssh-gate locally.
# /home/kwadobot is remapped to $FAKE_HOME; runit is emulated with a pid file per app
# (no respawn). Every command is appended to $FAKE_LOG.
set -euo pipefail
exec 9>&-  # never hold the adapter's registry lock beyond this call

cmd="${4:?fake ssh expects: -F <cfg> <host> <cmd>}"
H="${FAKE_HOME:?}"
printf '%s\n' "$cmd" >> "${FAKE_LOG:?}"
cmd="${cmd//\/home\/kwadobot/$H}"
mkdir -p "$H/.sv"

sv_pid() { cat "$H/.sv/$1.pid" 2>/dev/null || true; }
sv_alive() { local p; p="$(sv_pid "$1")"; [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; }

case "$cmd" in
  kwadobot-status)
    echo '{"temperature": 30.5}'
    ;;
  "kwadobot-put "*)
    rel="${cmd#kwadobot-put }"
    mkdir -p "$(dirname "$H/$rel")"
    sed "s#/home/kwadobot#$H#g" > "$H/$rel"
    ;;
  "kwadobot-sv "*)
    read -r _ action app <<<"$cmd"
    case "$action" in
      register) [[ -x "$H/servers/$app/run" ]] && touch "$H/.sv/$app.registered" ;;
      up)
        [[ -f "$H/.sv/$app.registered" ]] || { echo "fail: $app not registered" >&2; exit 1; }
        if ! sv_alive "$app"; then
          (cd "$H" && HOME="$H" setsid "$H/servers/$app/run" </dev/null >/dev/null 2>&1 9>&- & echo $! > "$H/.sv/$app.pid")
        fi
        ;;
      down|disable)
        [[ -f "$H/.sv/$app.registered" ]] || { echo "fail: $app not registered" >&2; exit 1; }
        if sv_alive "$app"; then kill "$(sv_pid "$app")" 2>/dev/null || true; fi
        rm -f "$H/.sv/$app.pid"
        [[ "$action" == disable ]] && rm -f "$H/.sv/$app.registered"
        ;;
      status) sv_alive "$app" && echo "run: $app" || echo "down: $app" ;;
    esac
    ;;
  "proot-distro login --isolated --user kwadobot debian -- "*)
    rest="${cmd#proot-distro login --isolated --user kwadobot debian -- }"
    cd "$H"
    HOME="$H" RUN_ON_FOLD3_HOME="$H" exec bash -c "$rest"
    ;;
  *)
    echo "fake gate: command not permitted: $cmd" >&2
    exit 1
    ;;
esac
