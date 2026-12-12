#!/usr/bin/env python3
"""AAA unit tests for agents/skills/functional-python/scripts/check_functional_python.py."""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path

SCRIPT_PATH = (
    Path(__file__).resolve().parent.parent
    / "agents"
    / "skills"
    / "functional-python"
    / "scripts"
    / "check_functional_python.py"
)
_SPEC = importlib.util.spec_from_file_location("check_functional_python", SCRIPT_PATH)
assert _SPEC and _SPEC.loader
checker = importlib.util.module_from_spec(_SPEC)
sys.modules[_SPEC.name] = checker
_SPEC.loader.exec_module(checker)


class CheckFunctionalPythonTests(unittest.TestCase):
    def test_flags_io_in_init_and_post_init(self) -> None:
        # Arrange
        source = """
from pathlib import Path
from datetime import datetime

class Loader:
    def __init__(self, path: str) -> None:
        self.text = Path(path).read_text()
        self.ts = datetime.now()
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("error", "io-in-init"), ("error", "io-in-init")],
        )

    def test_flags_mutable_field_on_frozen_dataclass(self) -> None:
        # Arrange
        source = """
from dataclasses import dataclass

@dataclass(frozen=True)
class QueryIntent:
    tags: list[str]
    meta: dict[str, str] | None
    ok: tuple[str, ...]
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("error", "mutable-dataclass-field"), ("error", "mutable-dataclass-field")],
        )

    def test_flags_stateless_class_without_bases_or_protocol(self) -> None:
        # Arrange
        source = """
class PriceService:
    def compute(self, x: int) -> int:
        return x * 2
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("error", "stateless-class")])

    def test_allows_protocol_adapter_and_subclass(self) -> None:
        # Arrange
        source = """
import io
from typing import Protocol

class Store(Protocol):
    def read(self, key: str) -> str: ...

class LocalStore:
    def read(self, key: str) -> str:
        return key

class TtyBuffer(io.StringIO):
    def isatty(self) -> bool:
        return True
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual(findings, ())

    def test_flags_long_elif_dispatch_on_same_target(self) -> None:
        # Arrange
        source = """
def classify(kind: str) -> str:
    if kind == "a":
        return "err"
    elif kind == "b":
        return "err"
    elif kind == "c":
        return "warn"
    elif kind == "d":
        return "warn"
    return "ok"
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("error", "long-elif-dispatch")])

    def test_allows_independent_predicates_and_match_case(self) -> None:
        # Arrange
        source = """
def check(a: int, b: int, c: int, d: int, kind: str) -> str:
    if a > 0:
        return "a"
    elif b > 0:
        return "b"
    elif c > 0:
        return "c"
    elif d > 0:
        return "d"
    match kind:
        case "x":
            return "x"
        case _:
            return "other"
"""

        # Act
        findings = checker.check_source(source, "sample.py")

        # Assert
        self.assertEqual(findings, ())

    def test_reports_mock_usage_as_note(self) -> None:
        # Arrange
        source = """
from unittest.mock import MagicMock, patch

def make():
    return MagicMock()
"""

        # Act
        findings = checker.check_source(source, "test_sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("note", "mock-usage"), ("note", "mock-usage")],
        )


if __name__ == "__main__":
    unittest.main()
