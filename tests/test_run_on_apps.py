#!/usr/bin/env python3
"""AAA tests for the run-on fold3 app lifecycle (up/restart/down/apps/stop-port).

Runs the real fold3 adapter.sh + port_owners.py against real local processes; only the SSH
hop is faked (tests/run_on_fake_fold3_ssh.sh remaps /home/kwadobot to a temp dir).

    python3 -m unittest tests/test_run_on_apps.py -v
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
ADAPTER = REPO / "agents" / "skills" / "run-on" / "targets" / "fold3" / "adapter.sh"
FAKE_SSH = REPO / "tests" / "run_on_fake_fold3_ssh.sh"
SERVER = f"{sys.executable} -m http.server $PORT --bind 127.0.0.1"


def _free_port_block(size: int = 20) -> int:
    for base in range(47000, 60000, size):
        if not any(_listening(port) for port in range(base, base + size)):
            return base
    raise RuntimeError("no free port block")


def _listening(port: int) -> bool:
    with socket.socket() as sock:
        sock.settimeout(0.3)
        return sock.connect_ex(("127.0.0.1", port)) == 0


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


class Fold3AppLifecycleTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = root / "kwadobot"
        (self.home / "servers").mkdir(parents=True)
        self.elsewhere = root / "elsewhere"
        self.elsewhere.mkdir()
        self.registry = root / "mac" / "fold3-apps.tsv"
        self.ssh_log = root / "ssh.log"
        ssh_config = root / "ssh_config"
        ssh_config.write_text("Host sm-fold3\n  HostName 127.0.0.1\n")
        self.base = _free_port_block()
        self.env = {
            **os.environ,
            "RUN_ON_SSH_BIN": str(FAKE_SSH),
            "RUN_ON_FOLD3_SSH_CONFIG": str(ssh_config),
            "RUN_ON_FOLD3_REGISTRY": str(self.registry),
            "RUN_ON_FOLD3_DOMAIN": "kwado.internal",
            "RUN_ON_FOLD3_SANDBOX": "kwadobot",
            "RUN_ON_CONFIG_DIR": str(root / "config"),
            "RUN_ON_FOLD3_PORT_MIN": str(self.base),
            "RUN_ON_FOLD3_PORT_MAX": str(self.base + 19),
            "RUN_ON_FOLD3_READY_SECS": "10",
            "RUN_ON_FOLD3_SV_RETRY_SECS": "0.2",
            "FAKE_HOME": str(self.home),
            "FAKE_LOG": str(self.ssh_log),
        }
        self._strays: list[subprocess.Popen] = []

    def tearDown(self) -> None:
        for proc in self._strays:
            proc.kill()
            proc.wait()
        for pidfile in [*self.home.glob(".sv/*.pid"), *self.home.glob("servers/*/pid")]:
            try:
                os.kill(int(pidfile.read_text()), 9)
            except (ProcessLookupError, ValueError):
                pass
        self._tmp.cleanup()

    def run_on(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(ADAPTER), *args], env=self.env, capture_output=True, text=True, timeout=90
        )

    def run_on_ok(self, *args: str) -> subprocess.CompletedProcess[str]:
        res = self.run_on(*args)
        if res.returncode != 0:
            raise AssertionError(f"{args} failed:\n{res.stdout}\n{res.stderr}")
        return res

    def registry_rows(self) -> dict[str, str]:
        if not self.registry.exists():
            return {}
        return dict(line.split("\t") for line in self.registry.read_text().splitlines())

    def project(self, app: str) -> Path:
        path = self.home / "projects" / app
        path.mkdir(parents=True, exist_ok=True)
        return path

    def spawn_server(self, directory: Path, port: int, claim_port: bool = True) -> subprocess.Popen:
        """A server started outside run-on, the way the phone's leftover Flask apps were:
        PORT in the environment, HOME telling whose it is, the project path in argv, and a
        working directory that says nothing (cross-session cwd reads as / on the phone)."""
        home = self.home if self.home in directory.parents else self.elsewhere
        proc = subprocess.Popen(
            [sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1", "--directory", str(directory)],
            cwd="/", env={**{k: v for k, v in os.environ.items() if k != "PORT"}, "HOME": str(home),
                          **({"PORT": str(port)} if claim_port else {})},
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self._strays.append(proc)
        deadline = time.monotonic() + 5
        while not _listening(port):
            if time.monotonic() > deadline:
                raise AssertionError(f"stray server on {port} never listened")
            time.sleep(0.1)
        return proc

    def app_pid(self, app: str) -> int:
        return int((self.home / "servers" / app / "pid").read_text())

    def ports_md(self) -> str:
        return (self.home / "servers" / "PORTS.md").read_text()

    # --- up / restart --------------------------------------------------------

    def test_up_assigns_first_free_port_and_reports_name_url(self) -> None:
        # Arrange
        self.project("todo_app")

        # Act
        res = self.run_on_ok("up", "todo_app", "--", SERVER)

        # Assert
        self.assertEqual(self.registry_rows(), {"todo_app": str(self.base)})
        self.assertTrue(_listening(self.base))
        self.assertIn("http://todo-app.kwado.internal", res.stdout)
        self.assertIn(f"| todo_app | {self.base} | http://todo-app.kwado.internal | runit |", self.ports_md())

    def test_up_without_name_service_reports_direct_url(self) -> None:
        # Arrange
        self.project("todo")
        del self.env["RUN_ON_FOLD3_DOMAIN"]

        # Act
        res = self.run_on_ok("up", "todo", "--", SERVER)

        # Assert
        self.assertIn(f"url    http://sm-fold3:{self.base}", res.stdout)
        self.assertNotIn("kwado.internal", res.stdout)

    def test_apps_lists_url_host_not_ssh_alias(self) -> None:
        # Arrange
        self.project("todo")
        del self.env["RUN_ON_FOLD3_DOMAIN"]
        self.env["RUN_ON_FOLD3_URL_HOST"] = "phone.tailnet"
        self.run_on_ok("up", "todo", "--", SERVER)

        # Act
        res = self.run_on_ok("apps")

        # Assert
        self.assertRegex(res.stdout, rf"todo\s+{self.base}\s+running\s+\d+\s+http://phone\.tailnet:{self.base}")

    def test_machine_config_file_supplies_domain(self) -> None:
        # Arrange
        self.project("todo")
        del self.env["RUN_ON_FOLD3_DOMAIN"]
        config = Path(self.env["RUN_ON_CONFIG_DIR"]) / "fold3.env"
        config.parent.mkdir(parents=True)
        config.write_text("RUN_ON_FOLD3_DOMAIN=apps.example.internal\nUNLISTED_KEY=ignored\n")

        # Act
        res = self.run_on_ok("up", "todo", "--", SERVER)

        # Assert
        self.assertIn("url    http://todo.apps.example.internal", res.stdout)

    def test_second_up_replaces_old_process_on_same_port(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)
        first_pid = self.app_pid("todo")

        # Act
        self.run_on_ok("up", "todo", "--", SERVER + " --directory .")

        # Assert
        self.assertEqual(self.registry_rows(), {"todo": str(self.base)})
        self.assertFalse(_alive(first_pid))
        self.assertTrue(_listening(self.base))
        self.assertFalse(_listening(self.base + 1))

    def test_up_refuses_to_move_app_to_another_port(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)

        # Act
        res = self.run_on("up", "todo", "--port", str(self.base + 5), "--", SERVER)

        # Assert
        self.assertNotEqual(res.returncode, 0)
        self.assertIn(f"already owns port {self.base}", res.stderr)

    def test_up_clears_orphan_of_same_app_holding_its_port(self) -> None:
        # Arrange
        orphan = self.spawn_server(self.project("todo"), self.base)

        # Act
        self.run_on_ok("up", "todo", "--port", str(self.base), "--", SERVER)

        # Assert
        self.assertIsNotNone(orphan.poll())
        self.assertTrue(_listening(self.base))
        self.assertEqual(self.registry_rows(), {"todo": str(self.base)})

    def test_up_refuses_port_held_by_foreign_process(self) -> None:
        # Arrange
        foreign = self.spawn_server(self.elsewhere, self.base)
        self.project("todo")

        # Act
        res = self.run_on("up", "todo", "--port", str(self.base), "--", SERVER)

        # Assert
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("still held by another process", res.stderr)
        self.assertIsNone(foreign.poll())
        self.assertEqual(self.registry_rows(), {})

    def test_restart_replaces_process_and_keeps_port(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)
        old_pid = self.app_pid("todo")

        # Act
        self.run_on_ok("restart", "todo")

        # Assert
        self.assertNotEqual(self.app_pid("todo"), old_pid)
        self.assertFalse(_alive(old_pid))
        self.assertTrue(_listening(self.base))

    def test_failed_start_shows_app_log_and_restart_hint(self) -> None:
        # Arrange
        self.project("broken")
        self.env["RUN_ON_FOLD3_READY_SECS"] = "2"

        # Act
        res = self.run_on("up", "broken", "--", "bash -c 'echo boom-from-app; exit 3'")

        # Assert
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("boom-from-app", res.stderr)
        self.assertIn("restart broken", res.stderr)
        self.assertIn("down: broken", self.run_on_ok("sv", "status", "broken").stdout)
        self.assertIn("| broken | ", self.ports_md())
        self.assertTrue(self.ports_md().rstrip().endswith("| down |"))

    def test_up_runs_shell_expressions_as_start_command(self) -> None:
        # Arrange
        project = self.project("todo")
        (project / "env.sh").write_text("export GREETING=hi\n")

        # Act
        self.run_on_ok("up", "todo", "--", f'source env.sh && [ "$GREETING" = hi ] && {SERVER}')

        # Assert
        self.assertTrue(_listening(self.base))

    # --- apps / stop-port / down --------------------------------------------

    def test_apps_lists_running_orphan_and_foreign_listeners(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)
        self.spawn_server(self.project("oldflask"), self.base + 7)
        self.spawn_server(self.elsewhere, self.base + 8)

        # Act
        out = self.run_on_ok("apps").stdout

        # Assert
        self.assertRegex(out, rf"todo\s+{self.base}\s+running\s+\d+\s+http://todo\.kwado\.internal")
        self.assertRegex(out, rf"oldflask\s+{self.base + 7}\s+orphan\s+\d+\s+\S*python")
        self.assertRegex(out, rf"-\s+{self.base + 8}\s+foreign\s+-\s+leave alone")

    def test_stop_port_kills_kwadobot_orphan(self) -> None:
        # Arrange
        orphan = self.spawn_server(self.project("oldflask"), self.base + 3)

        # Act
        res = self.run_on_ok("stop-port", str(self.base + 3))

        # Assert
        self.assertTrue(json.loads(res.stdout)["ok"])
        self.assertIsNotNone(orphan.wait(timeout=5))
        self.assertFalse(_listening(self.base + 3))

    def test_stop_port_leaves_foreign_process_alone(self) -> None:
        # Arrange
        foreign = self.spawn_server(self.elsewhere, self.base + 4)

        # Act
        res = self.run_on("stop-port", str(self.base + 4))

        # Assert
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("not ours to stop", res.stdout)
        self.assertIsNone(foreign.poll())

    def test_stop_port_rejects_ssh_and_home_assistant_ports(self) -> None:
        # Arrange
        protected = ("8022", "8123")

        # Act
        codes = [self.run_on("stop-port", port).returncode for port in protected]

        # Assert
        self.assertEqual(codes, [2, 2])

    def test_stop_port_on_registered_app_stops_supervision_and_keeps_port(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)

        # Act
        self.run_on_ok("stop-port", str(self.base))

        # Assert
        self.assertFalse(_listening(self.base))
        self.assertIn("kwadobot-sv down todo", self.ssh_log.read_text())
        self.assertEqual(self.registry_rows(), {"todo": str(self.base)})

    def test_down_rm_releases_port_registry_and_workspace(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)

        # Act
        self.run_on_ok("down", "todo", "--rm")

        # Assert
        self.assertFalse(_listening(self.base))
        self.assertEqual(self.registry_rows(), {})
        self.assertFalse((self.home / "projects" / "todo").exists())
        self.assertNotIn("| todo |", self.ports_md())

    def test_down_marks_ports_md_row_down(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)

        # Act
        self.run_on_ok("down", "todo")

        # Assert
        self.assertRegex(self.ports_md(), r"\| todo \| \d+ \|.*\| down \|")
        self.assertFalse(_listening(self.base))

    def test_exec_rejects_background_servers(self) -> None:
        # Arrange
        commands = ("nohup python app.py", "python app.py &", "setsid flask run")

        # Act
        codes = [self.run_on("exec", "--", cmd).returncode for cmd in commands]

        # Assert
        self.assertEqual(codes, [2, 2, 2])


class HiddenProcNetLifecycleTests(Fold3AppLifecycleTests):
    """The same lifecycle with /proc/net/tcp unreadable, as on Android 10+."""

    def setUp(self) -> None:
        super().setUp()
        self.env["RUN_ON_PROC_NET_ROOT"] = str(Path(self._tmp.name) / "no-proc-net")

    def test_apps_lists_running_orphan_and_foreign_listeners(self) -> None:
        # Arrange
        self.project("todo")
        self.run_on_ok("up", "todo", "--", SERVER)
        self.spawn_server(self.project("oldflask"), self.base + 7)
        self.spawn_server(self.elsewhere, self.base + 8)

        # Act
        out = self.run_on_ok("apps").stdout

        # Assert
        self.assertIn("Android hides /proc/net/tcp", out)
        self.assertRegex(out, rf"todo\s+{self.base}\s+running\s+\d+\s+http://todo\.kwado\.internal")
        self.assertRegex(out, rf"oldflask\s+{self.base + 7}\s+orphan\s+\d+")
        self.assertNotIn(str(self.base + 8), out)

    def test_default_port_server_is_listed_with_unknown_port_and_down_stops_it(self) -> None:
        # Arrange: like the phone's pid 20142, started without PORT on Flask's default port
        orphan = self.spawn_server(self.project("oldflask"), self.base + 9, claim_port=False)

        # Act
        listed = self.run_on_ok("apps").stdout
        self.run_on_ok("down", "oldflask")

        # Assert
        self.assertRegex(listed, rf"oldflask\s+\?\s+orphan\s+{orphan.pid}\s")
        self.assertIsNotNone(orphan.wait(timeout=5))
        self.assertFalse(_listening(self.base + 9))

    def test_stop_port_leaves_foreign_process_alone(self) -> None:
        # Arrange
        foreign = self.spawn_server(self.elsewhere, self.base + 4)

        # Act
        res = self.run_on("stop-port", str(self.base + 4))

        # Assert
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("owner unknown", res.stdout)
        self.assertIsNone(foreign.poll())


if __name__ == "__main__":
    unittest.main()
