# Writing a run-on target

A target is a folder `targets/<name>/` (lowercase `a-z0-9_-`) holding:

- `adapter.sh`, executable, `bash`. `run-on.sh <name> <action> ...` runs `adapter.sh <action> ...`.
- `TARGET.md`, the agent's notes: what the target is, its limits, workspace, ownership rule, and any extra actions. Write only what differs from `SKILL.md`.
- Any helpers the adapter needs (e.g. fold3's `port_owners.py`, streamed to the target over SSH). Write Python helpers with the functional-python skill.
- One-time setup, when the target needs any (fold3: `bootstrap.sh` run on this machine, `install-ssh-gate.sh` and the forced-command `ssh-gate.sh` installed on the remote). Take every per-person value (user, host, ports) as a required argument; never default to a user. `available` names the setup command while it has not run, and `TARGET.md` documents it under `## Setup`.

## Actions

| action | contract |
|---|---|
| `describe` | one line naming the machine |
| `available` | exit 0 when this machine can use the target, else print the reason and exit 1. Local checks only (config entries, files); no network |
| `status` | health and capacity; non-zero when the target is unsafe to use |
| `exec -- '<cmd>'` | run a command that finishes; refuse backgrounding (`nohup`, `setsid`, `disown`, trailing `&`) |
| `put <file\|-> <relpath>` | write one file inside the workspace |
| `sync <dir> <app>` | delta-sync a source tree to the app's project directory |
| `up <app> [--port N] -- '<cmd>'` | stop the app's old processes, keep or assign its port, start the command supervised with `PORT` and `HOST` set, wait until it listens, print the URL |
| `restart <app>` | same command, same port |
| `down <app> [--rm]` | stop and keep the port; `--rm` deletes the app and releases its port |
| `apps` | every registered app and every listener, labelled `running`, `down`, `conflict`, `orphan`, or `foreign` |
| `stop-port <port>` | stop the owned process tree on a port; refuse foreign holders and when ownership cannot be proven |
| `logs <app> [lines]` | the app's output |

Exit non-zero with a clear message for an action the target cannot support. Target-specific actions are allowed; list them in `TARGET.md`.

## Rules every adapter keeps

- **Registry:** one `app<TAB>port` file on this machine is the single source of truth for port ownership. Lock it while changing it and write it atomically.
- **Ownership:** define what makes a process the workspace's on this target, and stop nothing else.
- **Names:** when a name service is configured (fold3: `RUN_ON_FOLD3_DOMAIN`), print `http://<app>.<domain>` with `_` turned into `-`; otherwise print the direct address and port.
- **Per-machine settings:** read them from `~/.config/run-on/<name>.env` (`KEY=VALUE`), let environment variables override, and keep machine- or person-specific values out of the adapter.

## Finish

Add tests under the repo's `tests/`, then reinstall the skill wherever it runs.
