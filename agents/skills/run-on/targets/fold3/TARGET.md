# fold3

A Galaxy Z Fold3 phone running Termux. SSH (port 8022) goes through a forced-command gate into an isolated Debian guest as one **sandbox user**, set per machine in `fold3.env` (`RUN_ON_FOLD3_SANDBOX`). The gate accepts only the commands the adapter sends, so all work goes through `run-on.sh fold3 ...`.

## Limits

- **Heat:** `status` fails closed when the battery is at or above 45C. Stop and tell the user; resume only after `status` passes.
- **Workspace:** the sandbox user's home, `/home/<sandbox>/`, only.
  - `projects/<app>/`: source, dependencies, build outputs (`sync` writes here).
  - `servers/<app>/run` and `servers/<app>/logs/app.log`: written by `up`.
  - `servers/PORTS.md`: a human-readable mirror of the app registry.
  - `work/`: scratch.
  - `put` accepts only paths under `projects/`, `servers/`, or `work/`.
- **Ports:** apps get ports from 5000-5099. Ports 8022 (sshd) and 8123 (Home Assistant) are refused everywhere.
- **Phone services:** sshd and Home Assistant run on this phone outside the sandbox. App names `sshd` and `homeassistant` are refused; leave those services alone.
- **Blocked:** headless browsers and scraping loops (the phone overheats).

## Ownership

Every process on the phone runs as the same Android user, so a process counts as the sandbox's (**owned**) only when its environment has `HOME=/home/<sandbox>`. `stop-port` stops owned processes only.

Android hides `/proc/net/tcp`, so `apps` matches each listener to the port its process was started with (`PORT`, `--port`). `up` always sets `PORT`. A sandbox server that took its framework's default port shows as port `?`. `apps` does not list foreign listeners on this target, and `stop-port` refuses a port that is open but claimed by no owned process; tell the user.

## Servers

Interactive debuggers bind `127.0.0.1` only. Apps reached by URL run with debug off.

## Extra action

`sv <register|up|down|restart|status|disable> <app>`: low-level runit control. `up`, `restart`, and `down` cover normal work; use `sv status <app>` when an app's supervisor state is in question.
