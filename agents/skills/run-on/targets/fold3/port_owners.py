#!/usr/bin/env python3
"""port_owners.py — find who owns each port inside the fold3 guest, and stop only what is ours.

adapter.sh streams this file over SSH (`python3 - --home <workspace> <verb> ...`), so it
is stdlib-only and never installed on the phone. Every verb prints one JSON object.

  status <app:port,...>   every known listener, classified against the registry
  stop-app <app>          stop every process of <app>, plus children
  stop-port <port>        stop the workspace-owned process tree holding a port
  wait-port <port> <s>    wait up to <s> seconds for a listener on <port>

Ownership: every process on the phone shares one Android uid, and working directories
read as `/` across proot sessions. A process is **owned** when its environment says
HOME=<workspace> (proot-distro sets it for the sandbox user; other services on the
phone run with their own HOME). Owned processes may be stopped; everything else is
**foreign**. A process whose environment is unreadable is foreign.

Port evidence, best first:
  socket  /proc/net/tcp{,6} matched to socket inodes. Exact, but Android 10+ hides it.
  claim   the port a process was started with (PORT env, --port/-p argv), counted
          only while that port accepts connections. `up` always sets PORT.

Layout: a pure core (parse, classify, plan) over a frozen Snapshot, and a thin shell
(ProcFS, signals, sockets) at the bottom of the file.
"""

from __future__ import annotations

import json
import os
import re
import signal
import socket
import sys
import time
from collections.abc import Iterable, Mapping
from dataclasses import dataclass

PROTECTED_PORTS = frozenset({8022, 8123})  # Termux sshd, Home Assistant
LISTEN = "0A"  # TCP state code in /proc/net/tcp
PORT_FLAGS = frozenset({"--port", "-p"})
PROJECT_RE = re.compile(r"/projects/([a-z0-9][a-z0-9_-]*)(?:/|$)")
USAGE = ("usage: status <app:port,...> | stop-app <app> | stop-port <port> | wait-port <port> <seconds>"
         " | open-ports <min> <max>")


# --- core: data ----------------------------------------------------------------


@dataclass(frozen=True)
class Proc:
    pid: int
    ppid: int | None
    home: str | None  # HOME from the environment; None when unreadable
    app: str | None  # RUN_ON_APP env, else the projects/<app> named in argv
    claims: frozenset[int]  # ports the process was started with
    cmd: str
    sockets: frozenset[str]


@dataclass(frozen=True)
class Snapshot:
    procs: tuple[Proc, ...]
    listen: tuple[tuple[str, int], ...]  # (socket inode, port); empty when hidden
    net_visible: bool
    open_ports: frozenset[int]  # probed: registry ports and claimed ports that accept connections
    self_pid: int


@dataclass(frozen=True)
class Stop:
    pids: frozenset[int]
    app: str | None


@dataclass(frozen=True)
class Refuse:
    reason: str
    holder: Mapping | None = None


# --- core: parsing -------------------------------------------------------------


def parse_listen_table(text: str) -> tuple[tuple[str, int], ...]:
    """(inode, port) for every LISTEN row of a /proc/net/tcp{,6} table."""
    rows = (line.split() for line in text.splitlines()[1:])
    return tuple(
        (fields[9], int(fields[1].rsplit(":", 1)[1], 16))
        for fields in rows
        if len(fields) >= 10 and fields[3] == LISTEN
    )


def parse_stat(text: str) -> tuple[str, int | None]:
    """(state, ppid) from /proc/<pid>/stat; the comm field may contain spaces and ')'."""
    fields = text.rsplit(")", 1)[-1].split()
    if len(fields) < 2 or not fields[1].lstrip("-").isdigit():
        return "?", None
    return fields[0], int(fields[1])


def parse_environ(raw: str) -> dict[str, str]:
    pairs = (item.partition("=") for item in raw.split("\0") if "=" in item)
    return {key: value for key, _, value in pairs}


def parse_registry(arg: str) -> dict[str, int]:
    pairs = (item.partition(":") for item in arg.split(",") if item)
    return {app: int(port) for app, _, port in pairs if app and port.isdigit()}


def port_claims(env: Mapping[str, str], argv: tuple[str, ...]) -> frozenset[int]:
    from_env = {env["PORT"]} if "PORT" in env else set()
    from_flags = {value for flag, value in zip(argv, argv[1:]) if flag in PORT_FLAGS}
    from_equals = {arg.split("=", 1)[1] for arg in argv if arg.startswith("--port=")}
    values = from_env | from_flags | from_equals
    return frozenset(int(v) for v in values if v.isdigit() and 0 < int(v) < 65536)


def app_tag(env: Mapping[str, str], argv: tuple[str, ...]) -> str | None:
    if env.get("RUN_ON_APP"):
        return env["RUN_ON_APP"]
    found = {m.group(1) for arg in argv for m in PROJECT_RE.finditer(arg)}
    return next(iter(found)) if len(found) == 1 else None


def make_proc(pid: int, stat: str, environ: str | None, cmdline: str, sockets: frozenset[str]) -> Proc:
    env = parse_environ(environ or "")
    argv = tuple(arg for arg in cmdline.split("\0") if arg)
    return Proc(
        pid=pid,
        ppid=parse_stat(stat)[1],
        home=env.get("HOME") if environ is not None else None,
        app=app_tag(env, argv),
        claims=port_claims(env, argv),
        cmd=" ".join(argv)[:160],
        sockets=sockets,
    )


# --- core: ownership & classification ------------------------------------------


def is_owned(proc: Proc, home: str) -> bool:
    return proc.home == home


def ancestors(snap: Snapshot, pid: int) -> frozenset[int]:
    """pid and every ancestor: the session running this script, never a stop target."""
    parent = {p.pid: p.ppid for p in snap.procs}
    chain: set[int] = set()
    current: int | None = pid
    while current is not None and current not in chain:
        chain.add(current)
        current = parent.get(current)
    return frozenset(chain)


def candidate_ports(procs: Iterable[Proc], home: str, registry: Mapping[str, int]) -> frozenset[int]:
    """Ports worth probing: every registered port and every port an owned process claims."""
    claimed = {port for proc in procs if is_owned(proc, home) for port in proc.claims}
    return frozenset(claimed | set(registry.values()))


def listeners(snap: Snapshot, home: str) -> dict[int, tuple[Proc, ...]]:
    """port -> holders: socket evidence when visible, else owned claims on open ports."""
    by_port: dict[int, list[Proc]] = {}
    if snap.net_visible:
        port_of = dict(snap.listen)
        for proc in snap.procs:
            for port in {port_of[inode] for inode in proc.sockets if inode in port_of}:
                by_port.setdefault(port, []).append(proc)
    else:
        excluded = ancestors(snap, snap.self_pid)
        for proc in snap.procs:
            if proc.pid in excluded or not is_owned(proc, home):
                continue
            for port in proc.claims & snap.open_ports:
                by_port.setdefault(port, []).append(proc)
    return {port: tuple(procs) for port, procs in by_port.items()}


def describe_holder(port: int, procs: tuple[Proc, ...], home: str, evidence: str) -> dict:
    owned = bool(procs) and all(is_owned(p, home) for p in procs)
    apps = {p.app for p in procs} - {None}
    return {
        "port": port,
        "owned": owned,
        "app": next(iter(apps)) if len(apps) == 1 else None,
        "evidence": evidence,
        # Foreign processes are reported by pid only: their command is not ours to show.
        "procs": [{"pid": p.pid, "cmd": p.cmd} if owned else {"pid": p.pid} for p in procs],
    }


def app_state(app: str, holder: Mapping | None, port_open: bool) -> str:
    if holder is None:
        return "listening" if port_open else "down"
    if holder["owned"] and holder["app"] == app:
        return "running"
    return "conflict"


def unexplained(snap: Snapshot, home: str, by_port: Mapping[int, tuple[Proc, ...]]) -> tuple[Proc, ...]:
    """Owned processes holding sockets that no port evidence explains (hidden /proc/net only).

    A server that took its framework's built-in default port claims nothing, so it
    is listed with port unknown rather than silently missed."""
    if snap.net_visible:
        return ()
    holders = {p.pid for procs in by_port.values() for p in procs}
    explained = descendants(snap, holders) | ancestors(snap, snap.self_pid)
    for pid in holders:
        explained |= ancestors(snap, pid)
    return tuple(
        p for p in snap.procs
        if p.sockets and is_owned(p, home) and p.pid not in explained
    )


def status(snap: Snapshot, registry: Mapping[str, int], home: str) -> dict:
    by_port = listeners(snap, home)
    evidence = "socket" if snap.net_visible else "claim"
    holder_of = {port: describe_holder(port, procs, home, evidence) for port, procs in by_port.items()}
    apps = [
        {"app": app, "port": port, "holder": holder_of.get(port),
         "state": app_state(app, holder_of.get(port), port in snap.open_ports)}
        for app, port in sorted(registry.items())
    ]
    registered = set(registry.values())
    others = [
        {**holder, "state": "orphan" if holder["owned"] else "foreign"}
        for port, holder in sorted(holder_of.items())
        if port not in registered
    ]
    others += [
        {"port": None, "owned": True, "app": p.app, "evidence": "unknown-port", "state": "orphan",
         "procs": [{"pid": p.pid, "cmd": p.cmd}]}
        for p in unexplained(snap, home, by_port)
    ]
    return {"ok": True, "net_visible": snap.net_visible, "apps": apps, "other_listeners": others}


# --- core: stop plans -------------------------------------------------------------


def descendants(snap: Snapshot, roots: Iterable[int]) -> frozenset[int]:
    """roots plus every descendant, minus the session running this script."""
    children: dict[int | None, list[int]] = {}
    for proc in snap.procs:
        children.setdefault(proc.ppid, []).append(proc.pid)
    seen: set[int] = set()
    stack = list(roots)
    while stack:
        pid = stack.pop()
        if pid not in seen:
            seen.add(pid)
            stack.extend(children.get(pid, ()))
    return frozenset(seen) - ancestors(snap, snap.self_pid)


def plan_stop_app(snap: Snapshot, app: str, home: str, pidfile_pid: int | None) -> Stop:
    roots = {p.pid for p in snap.procs if is_owned(p, home) and p.app == app}
    roots |= {p.pid for p in snap.procs if p.pid == pidfile_pid and is_owned(p, home)}
    return Stop(descendants(snap, roots), app)


def plan_stop_port(snap: Snapshot, port: int, home: str) -> Stop | Refuse:
    if port in PROTECTED_PORTS:
        return Refuse(f"port {port} is protected (sshd / Home Assistant)")
    procs = listeners(snap, home).get(port)
    if not procs:
        if port in snap.open_ports and not snap.net_visible:
            return Refuse(f"port {port} is open but no process with HOME={home} claims it; owner unknown")
        return Stop(frozenset(), None)
    holder = describe_holder(port, procs, home, "socket" if snap.net_visible else "claim")
    if not holder["owned"]:
        return Refuse(f"listener runs outside HOME={home}; it is not ours to stop", holder)
    return Stop(descendants(snap, (p.pid for p in procs)), holder["app"])


# --- shell: /proc, signals, sockets ---------------------------------------------------


class ProcFS:
    """Reads a /proc tree into Snapshots. Unreadable entries are skipped, never guessed."""

    def __init__(self, root: str, net_root: str, self_pid: int) -> None:
        self.root = root
        self.net_root = net_root
        self.self_pid = self_pid

    def _text(self, path: str) -> str | None:
        try:
            with open(path, "rb") as fh:
                return fh.read().decode(errors="replace")
        except OSError:
            return None

    def _sockets(self, pid: int) -> frozenset[str]:
        base = f"{self.root}/{pid}/fd"
        try:
            fds = os.listdir(base)
        except OSError:
            return frozenset()
        links = []
        for fd in fds:
            try:
                links.append(os.readlink(f"{base}/{fd}"))
            except OSError:
                continue
        return frozenset(link[8:-1] for link in links if link.startswith("socket:["))

    def _proc(self, pid: int) -> Proc:
        base = f"{self.root}/{pid}"
        return make_proc(
            pid,
            self._text(f"{base}/stat") or "",
            self._text(f"{base}/environ"),
            self._text(f"{base}/cmdline") or "",
            self._sockets(pid),
        )

    def pids(self) -> tuple[int, ...]:
        try:
            return tuple(int(d) for d in os.listdir(self.root) if d.isdigit())
        except OSError:
            return ()

    def snapshot(self, home: str, registry: Mapping[str, int], extra_ports: Iterable[int] = ()) -> Snapshot:
        tables = [self._text(f"{self.net_root}/{name}") for name in ("tcp", "tcp6")]
        readable = [t for t in tables if t is not None]
        procs = tuple(self._proc(pid) for pid in self.pids())
        probe = candidate_ports(procs, home, registry) | set(extra_ports)
        return Snapshot(
            procs=procs,
            listen=tuple(row for table in readable for row in parse_listen_table(table)),
            net_visible=bool(readable),
            open_ports=frozenset(port for port in probe if port_open(port)),
            self_pid=self.self_pid,
        )

    def alive(self, pid: int) -> bool:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
        return parse_stat(self._text(f"{self.root}/{pid}/stat") or "")[0] not in ("Z", "?")


def port_open(port: int) -> bool:
    for family, addr in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")):
        try:
            with socket.socket(family, socket.SOCK_STREAM) as sock:
                sock.settimeout(0.5)
                # A port in the ephemeral range with no listener can "connect" to itself
                # (TCP simultaneous open); that is not a server.
                if sock.connect_ex((addr, port)) == 0 and sock.getsockname()[:2] != sock.getpeername()[:2]:
                    return True
        except OSError:
            continue
    return False


def _signal(pids: Iterable[int], sig: int) -> None:
    for pid in sorted(pids, reverse=True):
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            pass


def terminate(fs: ProcFS, pids: frozenset[int], grace: float = 5.0) -> tuple[list[int], list[int]]:
    """SIGTERM, wait up to `grace`, SIGKILL survivors. Returns (stopped, survivors)."""
    _signal(pids, signal.SIGTERM)
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline and any(fs.alive(p) for p in pids):
        time.sleep(0.2)
    _signal((p for p in pids if fs.alive(p)), signal.SIGKILL)
    time.sleep(0.3)
    survivors = sorted(p for p in pids if fs.alive(p))
    return sorted(pids - set(survivors)), survivors


def read_pidfile(path: str) -> int | None:
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read().strip()
    except OSError:
        return None
    return int(text) if text.isdigit() else None


def wait_port(port: int, seconds: float) -> dict:
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if port_open(port):
            return {"ok": True, "port": port}
        time.sleep(0.5)
    return {"ok": False, "port": port, "error": f"nothing listening on {port} after {seconds:g}s"}


def stop_port(fs: ProcFS, port: int, home: str) -> dict:
    match plan_stop_port(fs.snapshot(home, {}, (port,)), port, home):
        case Refuse(reason, holder):
            return {"ok": False, "port": port, "error": reason, "holder": holder}
        case Stop(pids, app):
            stopped, survivors = terminate(fs, pids) if pids else ([], [])
            still = port_open(port)
            return {"ok": not survivors and not still, "port": port, "app": app,
                    "stopped": stopped, "survivors": survivors, "port_still_open": still}


def stop_app(fs: ProcFS, app: str, home: str) -> dict:
    snap = fs.snapshot(home, {})
    plan = plan_stop_app(snap, app, home, read_pidfile(f"{home}/servers/{app}/pid"))
    stopped, survivors = terminate(fs, plan.pids) if plan.pids else ([], [])
    return {"ok": not survivors, "app": app, "stopped": stopped, "survivors": survivors}


def run(argv: list[str], fs: ProcFS, home: str) -> dict:
    match argv:
        case ["status", *rest] if len(rest) <= 1:
            registry = parse_registry("".join(rest))
            return status(fs.snapshot(home, registry), registry, home)
        case ["stop-app", app]:
            return stop_app(fs, app, home)
        case ["stop-port", port] if port.isdigit():
            return stop_port(fs, int(port), home)
        case ["wait-port", port, seconds] if port.isdigit():
            return wait_port(int(port), float(seconds))
        case ["open-ports", low, high] if low.isdigit() and high.isdigit() and int(low) <= int(high):
            # Any listener counts, other sandboxes' included: they share the phone's network.
            return {"ok": True, "open": [p for p in range(int(low), int(high) + 1) if port_open(p)]}
    return {"ok": False, "error": USAGE, "usage": True}


def main(argv: list[str]) -> int:
    match argv:
        case ["--home", home, *rest] if home.startswith("/") and home != "/":
            argv, home = rest, home
        case _:
            print(json.dumps({"ok": False, "error": "usage: --home /home/<sandbox> " + USAGE[7:]}))
            return 2
    root = os.environ.get("RUN_ON_PROC_ROOT", "/proc")
    fs = ProcFS(root, os.environ.get("RUN_ON_PROC_NET_ROOT", f"{root}/net"), os.getpid())
    out = run(argv, fs, home)
    print(json.dumps(out))
    if out.get("usage"):
        return 2
    return 0 if out["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
