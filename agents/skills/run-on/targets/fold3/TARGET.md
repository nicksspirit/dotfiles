# fold3

A Galaxy Z Fold3 phone running Termux. SSH (port 8022) goes through a forced-command gate into an isolated Debian guest as one **sandbox user**, set per machine in `fold3.env` (`RUN_ON_FOLD3_SANDBOX`). The gate accepts only the commands the adapter sends, so all work goes through `run-on.sh fold3 ...`.

## Setup

One sandbox user per machine (or per person), set up once by the phone's owner. When `targets` reports fold3 `unavailable` because no sandbox is set, show the user this command and let them run it. It uses their ungated admin SSH login once, so do not run it without their go-ahead:

```bash
bash "$skill_dir/targets/fold3/bootstrap.sh" --sandbox <user> --admin-host <ssh-host> [--url-host <host>] [--ports <min>-<max>]
```

It creates the gated key `~/.ssh/run-on-fold3-<user>` and the SSH host `run-on-fold3-<user>`, installs `ssh-gate.sh` on the phone through `install-ssh-gate.sh` (guest user, workspace, `authorized_keys` line `restrict,command="…/run-on-fold3-ssh-gate <user>"`), and writes `fold3.env`. The gate accepts `<user>-status`, `<user>-put`, `<user>-sv`, and commands inside that user's guest, nothing else. Each key reaches only its own sandbox.

## Limits

- **Heat:** `status` fails closed when the battery is at or above 45C. Stop and tell the user; resume only after `status` passes.
- **Workspace:** the sandbox user's home, `/home/<sandbox>/`, only.
  - `projects/<app>/`: source, dependencies, build outputs (`sync` writes here).
  - `servers/<app>/run` and `servers/<app>/logs/app.log`: written by `up`.
  - `servers/PORTS.md`: a human-readable mirror of the app registry.
  - `work/`: scratch.
  - `put` accepts only paths under `projects/`, `servers/`, or `work/`.
- **Ports:** apps get ports from `RUN_ON_FOLD3_PORT_MIN`-`MAX` (default 5000-5099). Sandboxes cannot see each other's processes, so `up` skips every port in the range that already answers. A port whose other-sandbox app is down still looks free; if `up` then reports the port held, tell the user. Ports 8022 (sshd) and 8123 (Home Assistant) are refused everywhere.
- **Phone services:** sshd and Home Assistant run on this phone outside the sandbox. App names `sshd` and `homeassistant` are refused; leave those services alone.
- **Blocked:** headless browsers and scraping loops (the phone overheats).

## Ownership

Every process on the phone runs as the same Android user, so a process counts as the sandbox's (**owned**) only when its environment has `HOME=/home/<sandbox>`. `stop-port` stops owned processes only.

Android hides `/proc/net/tcp`, so `apps` matches each listener to the port its process was started with (`PORT`, `--port`). `up` always sets `PORT`. A sandbox server that took its framework's default port shows as port `?`. `apps` does not list foreign listeners on this target, and `stop-port` refuses a port that is open but claimed by no owned process; tell the user.

## Servers

Interactive debuggers bind `127.0.0.1` only. Apps reached by URL run with debug off.

Servers that check the `Origin` or `Host` header (marimo, Jupyter, Vite) reject browsers that use the app URL: the page loads but its WebSocket fails. Allow the URL's origin in the start command, e.g. marimo `--allow-origins "http://<url-host>:$PORT"` (repeat the flag per origin).

## Extra action

`sv <register|up|down|restart|status|disable> <app>`: low-level runit control. `up`, `restart`, and `down` cover normal work; use `sv status <app>` when an app's supervisor state is in question.
