#!/data/data/com.termux/files/usr/bin/sh
# ssh-gate.sh — run-on's SSH forced-command gate for the fold3 phone (Termux).
#
# Installed by install-ssh-gate.sh as $PREFIX/local/bin/run-on-fold3-ssh-gate and bound to one
# key per sandbox user in Termux ~/.ssh/authorized_keys:
#   restrict,command="/data/data/com.termux/files/usr/local/bin/run-on-fold3-ssh-gate <sandbox>" ssh-ed25519 ...
# The sandbox name comes from authorized_keys (written by the phone's owner), never from
# the client. One gate serves every sandbox; each key reaches only its own sandbox.
#
# Enforces:
#   1. Battery temperature < 45C (fail-closed; 5s timeout so a sleeping Termux:API never hangs SSH).
#   2. Only these commands, never a raw Termux shell or Home Assistant:
#      - "" or "proot-distro login --isolated --user <sandbox> debian"   (interactive guest shell)
#      - "proot-distro login --isolated --user <sandbox> debian -- <cmd>" (<cmd> runs via bash -c
#        inside the guest, so pipes and && chains stay in the guest; the fixed prefix rules out
#        extra proot flags such as --bind or --user root)
#      - "<sandbox>-status"                       uptime + battery JSON
#      - "<sandbox>-put <projects|servers|work>/<relpath>"   stdin -> file inside the guest
#      - "<sandbox>-sv <register|up|down|restart|status|disable> <app>"   runit for the app

SANDBOX="${1:-}"
case "$SANDBOX" in
  ""|root|-*|*[!a-z0-9_-]*)
    echo "run-on-fold3-ssh-gate: invalid sandbox user '$SANDBOX' in authorized_keys." >&2
    exit 1
    ;;
esac
if [ "${#SANDBOX}" -gt 32 ]; then
  echo "run-on-fold3-ssh-gate: sandbox user name too long." >&2
  exit 1
fi

PREFIX="/data/data/com.termux/files/usr"
export PREFIX
export PATH="$PREFIX/bin"
export SVDIR="$PREFIX/var/service"
WS="/home/$SANDBOX"
LOGIN="proot-distro login --isolated --user $SANDBOX debian"
CMD="${SSH_ORIGINAL_COMMAND:-}"

# --- 1. Mandatory thermal check ---
BAT_JSON="$(timeout 5 termux-battery-status 2>/dev/null || true)"
TEMP="$(printf '%s' "$BAT_JSON" | grep -o '"temperature": *[0-9.]*' | grep -o '[0-9.]*' | head -n 1)"
if [ -z "$TEMP" ]; then
  echo "run-on-fold3-ssh-gate: could not read battery temperature (check Termux:API); refusing fail-closed." >&2
  exit 1
fi
WHOLE="${TEMP%%.*}"
case "$WHOLE" in
  ''|*[!0-9]*)
    echo "run-on-fold3-ssh-gate: non-numeric battery temperature ($TEMP); refusing." >&2
    exit 1
    ;;
esac
if [ "$WHOLE" -ge 45 ]; then
  echo "run-on-fold3-ssh-gate: battery temperature ${TEMP}C >= 45C — refusing. Tell the user." >&2
  exit 1
fi

# --- 2. Status ---
if [ "$CMD" = "$SANDBOX-status" ]; then
  uptime
  printf '%s\n' "$BAT_JSON"
  exit 0
fi

# --- 3. File transfer, written inside the guest as the sandbox user ---
case "$CMD" in
  "$SANDBOX-put "*)
    REL="${CMD#"$SANDBOX-put "}"
    case "$REL" in
      projects/*|servers/*|work/*) ;;
      *) echo "run-on-fold3-ssh-gate: put path must start with projects/, servers/, or work/." >&2; exit 1 ;;
    esac
    case "$REL" in
      *..*|/*|*/|*//*|*[!A-Za-z0-9._/-]*)
        echo "run-on-fold3-ssh-gate: invalid characters or traversal in put path." >&2; exit 1 ;;
    esac
    $LOGIN -- /bin/sh -e -c '
      WS="$1"; DEST="$WS/$2"
      DIR="$(dirname "$DEST")"
      mkdir -p "$DIR"
      REAL_DIR="$(realpath -e "$DIR")"
      case "$REAL_DIR/" in
        "$WS"/projects/*|"$WS"/servers/*|"$WS"/work/*) ;;
        *) echo "run-on-fold3-ssh-gate: symlink escape refused ($REAL_DIR)." >&2; exit 1 ;;
      esac
      if [ -L "$DEST" ]; then
        echo "run-on-fold3-ssh-gate: refusing to overwrite a symlink ($DEST)." >&2
        exit 1
      fi
      cat > "$DEST"
    ' sh "$WS" "$REL" || exit 1
    echo "run-on-fold3-ssh-gate: wrote $WS/$REL"
    exit 0
    ;;
esac

# --- 4. runit services, one per sandbox and app (never sshd or homeassistant) ---
case "$CMD" in
  "$SANDBOX-sv "*)
    REST="${CMD#"$SANDBOX-sv "}"
    ACTION="${REST%% *}"
    APP="${REST#* }"
    if [ "$ACTION" = "$REST" ] || [ -z "$APP" ]; then
      echo "run-on-fold3-ssh-gate: usage: $SANDBOX-sv <register|up|down|restart|status|disable> <app>" >&2
      exit 1
    fi
    case "$APP" in
      sshd|homeassistant)
        echo "run-on-fold3-ssh-gate: managing '$APP' is forbidden." >&2
        exit 1
        ;;
      -*|*[!a-z0-9_-]*|"")
        echo "run-on-fold3-ssh-gate: invalid app name '$APP' (use lowercase a-z, 0-9, _, -)." >&2
        exit 1
        ;;
    esac
    # Service names carry the sandbox, so two sandboxes can each have an app called "web".
    SERVICE="run-on-$SANDBOX-$APP"
    case "$ACTION" in
      register)
        $LOGIN -- /bin/sh -e -c '
          RUN="$1/servers/$2/run"
          [ -f "$RUN" ] && [ ! -L "$RUN" ] && [ -x "$RUN" ]
        ' sh "$WS" "$APP" || {
          echo "run-on-fold3-ssh-gate: $WS/servers/$APP/run must exist, be executable, and not be a symlink." >&2
          exit 1
        }
        mkdir -p "$SVDIR/$SERVICE/log"
        cat > "$SVDIR/$SERVICE/run" <<SVEOF
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
exec $LOGIN -- "$WS/servers/$APP/run"
SVEOF
        chmod 755 "$SVDIR/$SERVICE/run"
        cat > "$SVDIR/$SERVICE/log/run" <<LOGEOF
#!/data/data/com.termux/files/usr/bin/sh
mkdir -p "$PREFIX/var/log/sv/$SERVICE"
exec svlogd -tt "$PREFIX/var/log/sv/$SERVICE"
LOGEOF
        chmod 755 "$SVDIR/$SERVICE/log/run"
        sv-enable "$SERVICE"
        echo "run-on-fold3-ssh-gate: registered and enabled service '$SERVICE'."
        exit 0
        ;;
      up|down|restart|status)
        exec sv "$ACTION" "$SVDIR/$SERVICE"
        ;;
      disable)
        sv down "$SVDIR/$SERVICE" 2>/dev/null || true
        exec sv-disable "$SERVICE"
        ;;
      *)
        echo "run-on-fold3-ssh-gate: unknown sv action '$ACTION'." >&2
        exit 1
        ;;
    esac
    ;;
esac

# --- 5. Commands inside the guest, as the sandbox user only ---
case "$CMD" in
  ""|"$LOGIN")
    exec $LOGIN
    ;;
  "$LOGIN -- "*)
    exec $LOGIN -- /bin/bash -c "${CMD#"$LOGIN -- "}"
    ;;
  *)
    echo "run-on-fold3-ssh-gate: command not permitted: $CMD" >&2
    echo "Allowed: '$LOGIN -- <cmd>', '$SANDBOX-put <path>', '$SANDBOX-status', '$SANDBOX-sv <op> <app>'." >&2
    exit 1
    ;;
esac
