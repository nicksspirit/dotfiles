#!/usr/bin/env python3
"""AAA unit tests for run-on's fold3 port_owners.py.

The pure core is tested with plain Snapshot values (shapes taken from the real Fold3)
and no mocks; ProcFS is tested against a fake /proc directory tree.

    python3 -m unittest tests/test_run_on_port_owners.py -v
"""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
MODULE = REPO / "agents" / "skills" / "run-on" / "targets" / "fold3" / "port_owners.py"
_spec = importlib.util.spec_from_file_location("port_owners", MODULE)
assert _spec and _spec.loader
po = importlib.util.module_from_spec(_spec)
sys.modules["port_owners"] = po  # dataclasses resolve annotations through sys.modules
_spec.loader.exec_module(po)


HOME = "/home/kwadobot"
TERMUX_HOME = "/data/data/com.termux/files/home"
TCP_HEADER = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
SELF = 999


def tcp_row(port: int, inode: str, state: str = "0A") -> str:
    return f"   0: 00000000:{port:04X} 00000000:0000 {state} 00000000:00000000 00:00000000 00000000 10123 0 {inode} 1\n"


def proc(pid: int, home: str | None = HOME, app: str | None = None, claims: tuple[int, ...] = (),
         sockets: tuple[str, ...] = (), ppid: int = 1) -> po.Proc:
    return po.Proc(pid=pid, ppid=ppid, home=home, app=app, claims=frozenset(claims),
                   cmd=f"cmd{pid}", sockets=frozenset(sockets))


def snapshot(*procs: po.Proc, listen: dict[str, int] | None = None, net_visible: bool = True,
             open_ports: tuple[int, ...] = ()) -> po.Snapshot:
    return po.Snapshot(procs=(*procs, proc(SELF)), listen=tuple((listen or {}).items()),
                       net_visible=net_visible, open_ports=frozenset(open_ports), self_pid=SELF)


class ParsingTests(unittest.TestCase):
    def test_listen_table_keeps_only_listening_rows(self) -> None:
        # Arrange
        text = TCP_HEADER + tcp_row(5000, "111") + tcp_row(5001, "222", state="01")

        # Act
        rows = po.parse_listen_table(text)

        # Assert
        self.assertEqual(rows, (("111", 5000),))

    def test_stat_parses_state_and_ppid_when_comm_has_spaces(self) -> None:
        # Arrange
        text = "42 (python3 -m http) server) S 7 42 42 0 -1"

        # Act
        state, ppid = po.parse_stat(text)

        # Assert
        self.assertEqual((state, ppid), ("S", 7))

    def test_registry_argument_skips_malformed_items(self) -> None:
        # Arrange
        arg = "todo:5000,bad,:5001,web:x,api:5002"

        # Act
        registry = po.parse_registry(arg)

        # Assert
        self.assertEqual(registry, {"todo": 5000, "api": 5002})

    def test_leftover_phone_flask_app_is_owned_with_its_port_and_app(self) -> None:
        # Arrange: pid 13752 as seen on the Fold3
        environ = "PORT=5003\0PWD=/home/kwadobot\0HOME=/home/kwadobot\0USER=kwadobot\0"
        cmdline = "python\0/home/kwadobot/projects/interest_rate_app/app.py\0"

        # Act
        p = po.make_proc(13752, "13752 (python) S 13712 1 1", environ, cmdline, frozenset())

        # Assert
        self.assertEqual((p.ppid, p.home, p.app, p.claims), (13712, HOME, "interest_rate_app", frozenset({5003})))

    def test_home_assistant_is_not_owned(self) -> None:
        # Arrange: pid 5917 as seen on the Fold3
        environ = "PWD=/root\0HOME=/root\0USER=root\0"
        cmdline = f"{TERMUX_HOME}/.local/share/uv/tools/homeassistant/bin/python\0{TERMUX_HOME}/.local/bin/hass\0"

        # Act
        p = po.make_proc(5917, "5917 (python) S 5861 1 1", environ, cmdline, frozenset())

        # Assert
        self.assertFalse(po.is_owned(p, HOME))

    def test_unreadable_environment_is_not_owned(self) -> None:
        # Arrange
        environ = None

        # Act
        p = po.make_proc(31974, "", environ, "", frozenset())

        # Assert
        self.assertIsNone(p.home)
        self.assertFalse(po.is_owned(p, HOME))

    def test_port_claims_come_from_env_and_flags(self) -> None:
        # Arrange
        env = {"PORT": "5001", "OTHER_PORT": "6000"}
        argv = ("server", "--port", "5002", "--port=5003", "-p", "5004", "-p", "x")

        # Act
        claims = po.port_claims(env, argv)

        # Assert
        self.assertEqual(claims, frozenset({5001, 5002, 5003, 5004}))

    def test_run_on_app_env_wins_over_argv_project(self) -> None:
        # Arrange
        env = {"RUN_ON_APP": "todo"}
        argv = ("python", "/home/kwadobot/projects/other/app.py")

        # Act
        app = po.app_tag(env, argv)

        # Assert
        self.assertEqual(app, "todo")


class StatusTests(unittest.TestCase):
    def test_socket_evidence_labels_running_conflict_orphan_and_foreign(self) -> None:
        # Arrange
        snap = snapshot(
            proc(10, app="todo", sockets=("a",)),
            proc(11, app="old", sockets=("b",)),
            proc(12, app="todo", sockets=("c",)),
            proc(13, home="/root", sockets=("d",)),
            listen={"a": 5000, "b": 5001, "c": 5003, "d": 8123},
            open_ports=(5000, 5001, 5003),
        )
        registry = {"todo": 5000, "api": 5001, "web": 5002}

        # Act
        out = po.status(snap, registry, HOME)

        # Assert
        states = {row["app"]: row["state"] for row in out["apps"]}
        self.assertEqual(states, {"todo": "running", "api": "conflict", "web": "down"})
        others = {row["port"]: row["state"] for row in out["other_listeners"]}
        self.assertEqual(others, {5003: "orphan", 8123: "foreign"})

    def test_hidden_proc_net_matches_owned_claims_on_open_ports(self) -> None:
        # Arrange: the Fold3 today, five copies of one app on 5000-5004 plus Home Assistant
        copies = [proc(100 + i, app="interest_rate_app", claims=(5000 + i,)) for i in range(5)]
        snap = snapshot(*copies, proc(13, home="/root", claims=(8123,)), net_visible=False,
                        open_ports=(5000, 5001, 5002, 5003, 5004, 8123))

        # Act
        out = po.status(snap, {}, HOME)

        # Assert
        rows = {row["port"]: (row["state"], row["app"], row["evidence"]) for row in out["other_listeners"]}
        self.assertEqual(rows, {5000 + i: ("orphan", "interest_rate_app", "claim") for i in range(5)})

    def test_hidden_proc_net_ignores_claims_on_closed_ports(self) -> None:
        # Arrange
        snap = snapshot(proc(20, app="todo", claims=(5000,)), net_visible=False)

        # Act
        out = po.status(snap, {"todo": 5000}, HOME)

        # Assert
        self.assertEqual(out["apps"][0]["state"], "down")
        self.assertEqual(out["other_listeners"], [])

    def test_hidden_proc_net_open_unclaimed_registered_port_reads_listening(self) -> None:
        # Arrange
        snap = snapshot(net_visible=False, open_ports=(5000,))

        # Act
        out = po.status(snap, {"todo": 5000}, HOME)

        # Assert
        self.assertEqual(out["apps"][0]["state"], "listening")

    def test_hidden_proc_net_lists_owned_socket_holder_without_claim_as_unknown_port(self) -> None:
        # Arrange: pid 20142 on the Fold3, Flask on its default port with no PORT set,
        # under its proot session (7); our own session (SELF under 8) also holds a socket
        snap = po.Snapshot(
            procs=(proc(7, sockets=()), proc(20142, app="interest_rate_app", sockets=("s",), ppid=7),
                   proc(13752, app="interest_rate_app", claims=(5003,), sockets=("t",)),
                   proc(13753, sockets=("u",), ppid=13752), proc(8, sockets=("v",)),
                   proc(SELF, sockets=("w",), ppid=8), proc(5917, home="/root", sockets=("x",))),
            listen=(), net_visible=False, open_ports=frozenset({5003}), self_pid=SELF,
        )

        # Act
        out = po.status(snap, {}, HOME)

        # Assert
        unknown = [row for row in out["other_listeners"] if row["port"] is None]
        self.assertEqual([(row["procs"][0]["pid"], row["app"]) for row in unknown], [(20142, "interest_rate_app")])

    def test_visible_proc_net_lists_no_unknown_ports(self) -> None:
        # Arrange
        snap = snapshot(proc(20142, app="todo", sockets=("s",)))

        # Act
        out = po.status(snap, {}, HOME)

        # Assert
        self.assertEqual(out["other_listeners"], [])

    def test_foreign_listener_hides_command(self) -> None:
        # Arrange
        snap = snapshot(proc(13, home="/root", sockets=("d",)), listen={"d": 8123})

        # Act
        out = po.status(snap, {}, HOME)

        # Assert
        self.assertEqual(out["other_listeners"][0]["procs"], [{"pid": 13}])

    def test_candidate_ports_are_registry_plus_owned_claims(self) -> None:
        # Arrange
        procs = (proc(1, claims=(5003,)), proc(2, home="/root", claims=(8123,)))

        # Act
        ports = po.candidate_ports(procs, HOME, {"todo": 5000})

        # Assert
        self.assertEqual(ports, frozenset({5000, 5003}))


class StopPlanTests(unittest.TestCase):
    def test_stop_app_takes_every_copy_children_and_owned_pidfile_process(self) -> None:
        # Arrange
        snap = snapshot(
            proc(20, app="todo"), proc(21, app=None, ppid=20), proc(22, app="todo"),
            proc(30), proc(40, app="other"), proc(50, home="/root", app="todo"),
        )

        # Act
        plan = po.plan_stop_app(snap, "todo", HOME, pidfile_pid=30)

        # Assert
        self.assertEqual(plan.pids, frozenset({20, 21, 22, 30}))

    def test_stop_app_ignores_pidfile_pointing_at_foreign_process(self) -> None:
        # Arrange
        snap = snapshot(proc(50, home=TERMUX_HOME))

        # Act
        plan = po.plan_stop_app(snap, "todo", HOME, pidfile_pid=50)

        # Assert
        self.assertEqual(plan.pids, frozenset())

    def test_stop_plans_never_include_the_session_running_the_script(self) -> None:
        # Arrange: our own proot session (owned, claims the port in its command) is SELF's parent
        snap = po.Snapshot(
            procs=(proc(7, app="todo", claims=(5000,)), proc(SELF, ppid=7), proc(60, app="todo", claims=(5000,))),
            listen=(), net_visible=False, open_ports=frozenset({5000}), self_pid=SELF,
        )

        # Act
        plans = [po.plan_stop_app(snap, "todo", HOME, None), po.plan_stop_port(snap, 5000, HOME)]

        # Assert
        self.assertEqual([plan.pids for plan in plans], [frozenset({60}), frozenset({60})])

    def test_stop_port_targets_owned_holder_and_its_children(self) -> None:
        # Arrange
        snap = snapshot(proc(60, app="todo", sockets=("a",)), proc(61, ppid=60), listen={"a": 5003})

        # Act
        plan = po.plan_stop_port(snap, 5003, HOME)

        # Assert
        self.assertEqual(plan, po.Stop(frozenset({60, 61}), "todo"))

    def test_stop_port_by_claim_when_proc_net_is_hidden(self) -> None:
        # Arrange
        snap = snapshot(proc(13752, app="interest_rate_app", claims=(5003,)), net_visible=False, open_ports=(5003,))

        # Act
        plan = po.plan_stop_port(snap, 5003, HOME)

        # Assert
        self.assertEqual(plan, po.Stop(frozenset({13752}), "interest_rate_app"))

    def test_stop_port_refuses_foreign_holder(self) -> None:
        # Arrange
        snap = snapshot(proc(70, home="/root", sockets=("a",)), listen={"a": 5004})

        # Act
        plan = po.plan_stop_port(snap, 5004, HOME)

        # Assert
        self.assertIsInstance(plan, po.Refuse)
        self.assertIn("not ours", plan.reason)

    def test_stop_port_refuses_open_unclaimed_port_when_proc_net_is_hidden(self) -> None:
        # Arrange
        snap = snapshot(proc(70, home="/root"), net_visible=False, open_ports=(5004,))

        # Act
        plan = po.plan_stop_port(snap, 5004, HOME)

        # Assert
        self.assertIsInstance(plan, po.Refuse)
        self.assertIn("owner unknown", plan.reason)

    def test_stop_port_refuses_protected_ports(self) -> None:
        # Arrange
        snap = snapshot(proc(1, claims=(8022, 8123)), net_visible=False, open_ports=(8022, 8123))

        # Act
        plans = [po.plan_stop_port(snap, 8022, HOME), po.plan_stop_port(snap, 8123, HOME)]

        # Assert
        self.assertTrue(all(isinstance(plan, po.Refuse) for plan in plans))

    def test_stop_port_on_free_port_stops_nothing(self) -> None:
        # Arrange
        snap = snapshot()

        # Act
        plan = po.plan_stop_port(snap, 5005, HOME)

        # Assert
        self.assertEqual(plan, po.Stop(frozenset(), None))


class ProcFSTests(unittest.TestCase):
    def write_proc(self, root: Path, pid: int, environ: str, cmdline: str, sockets: tuple[str, ...] = ()) -> None:
        pid_dir = root / str(pid)
        (pid_dir / "fd").mkdir(parents=True)
        (pid_dir / "stat").write_text(f"{pid} (python3) S 1 {pid} {pid}")
        (pid_dir / "environ").write_text(environ)
        (pid_dir / "cmdline").write_text(cmdline)
        for fd, inode in enumerate(sockets, 3):
            (pid_dir / "fd" / str(fd)).symlink_to(f"socket:[{inode}]")

    def test_snapshot_reads_environment_argv_sockets_and_listen_table(self) -> None:
        # Arrange
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "net").mkdir()
            (root / "net" / "tcp").write_text(TCP_HEADER + tcp_row(5000, "999"))
            self.write_proc(root, 41, "HOME=/home/kwadobot\0RUN_ON_APP=todo\0PORT=5000\0", "python3\0app.py\0", ("999",))
            fs = po.ProcFS(str(root), str(root / "net"), self_pid=0)

            # Act
            snap = fs.snapshot(HOME, {})

        # Assert
        self.assertTrue(snap.net_visible)
        self.assertEqual(snap.procs, (po.Proc(41, 1, HOME, "todo", frozenset({5000}), "python3 app.py", frozenset({"999"})),))

    def test_snapshot_marks_net_invisible_when_tables_are_unreadable(self) -> None:
        # Arrange
        with tempfile.TemporaryDirectory() as tmp:
            fs = po.ProcFS(tmp, f"{tmp}/net", self_pid=0)

            # Act
            snap = fs.snapshot(HOME, {})

        # Assert
        self.assertFalse(snap.net_visible)


class OpenPortsTests(unittest.TestCase):
    def test_open_ports_lists_only_ports_that_accept_connections(self) -> None:
        # Arrange
        import socket
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(listener.close)
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        port = listener.getsockname()[1]
        closed = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        closed.bind(("127.0.0.1", 0))
        free = closed.getsockname()[1]
        closed.close()

        # Act
        out = po.run(["open-ports", str(min(port, free)), str(max(port, free))], fs=None, home=HOME)

        # Assert
        self.assertTrue(out["ok"])
        self.assertIn(port, out["open"])
        self.assertNotIn(free, out["open"])


if __name__ == "__main__":
    unittest.main()
