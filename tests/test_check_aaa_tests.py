#!/usr/bin/env python3
"""AAA unit tests for agents/skills/aaa-testing/scripts/check_aaa_tests.py."""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path

SCRIPT_PATH = (
    Path(__file__).resolve().parent.parent
    / "agents"
    / "skills"
    / "aaa-testing"
    / "scripts"
    / "check_aaa_tests.py"
)
_SPEC = importlib.util.spec_from_file_location("check_aaa_tests", SCRIPT_PATH)
assert _SPEC and _SPEC.loader
checker = importlib.util.module_from_spec(_SPEC)
sys.modules[_SPEC.name] = checker
_SPEC.loader.exec_module(checker)


class CheckAaaTests(unittest.TestCase):
    def test_accepts_clean_python_aaa_test(self) -> None:
        # Arrange
        source = """
import unittest

class SampleTests(unittest.TestCase):
    def test_addition_returns_sum(self) -> None:
        # Arrange
        left, right = 2, 3

        # Act
        total = left + right

        # Assert
        self.assertEqual(total, 5)
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual(findings, ())

    def test_flags_test_without_assertion(self) -> None:
        # Arrange
        source = """
def test_missing_assert() -> None:
    value = 1 + 1
    _ = value
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("error", "no-assertion")])

    def test_flags_tautological_assertion(self) -> None:
        # Arrange
        source = """
import unittest

class TautologyTests(unittest.TestCase):
    def test_self_compare(self) -> None:
        result = {"ok": True}
        self.assertEqual(result, result)
        assert result == result
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("error", "tautological-assert"), ("error", "tautological-assert")],
        )

    def test_flags_interleaved_aaa_markers_in_python(self) -> None:
        # Arrange
        source = """
def test_interleaved() -> None:
    # Arrange
    x = 1
    # Act
    y = x + 1
    # Assert
    assert y == 2
    # Act
    z = y + 1
    # Assert
    assert z == 3
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("error", "aaa-marker-order")])

    def test_flags_shared_mutable_class_state_on_testcase(self) -> None:
        # Arrange
        source = """
import unittest

class LeakyTests(unittest.TestCase):
    items = []

    def test_ok(self) -> None:
        self.assertEqual(len(self.items), 0)
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("error", "shared-mutable-class-state")],
        )

    def test_reports_sleep_in_python_test_as_note(self) -> None:
        # Arrange
        source = """
import time

def test_slow() -> None:
    time.sleep(0.1)
    assert True
"""

        # Act
        findings = checker.check_python_source(source, "test_sample.py")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("note", "sleep-in-test")])

    def test_accepts_pytest_parametrize_fixture_and_raises(self) -> None:
        # Arrange
        source = """
import pytest

@pytest.fixture
def base_value() -> int:
    return 10

@pytest.mark.parametrize("delta,expected", [(1, 11), (2, 12)])
def test_increment_adds_delta(base_value: int, delta: int, expected: int) -> None:
    result = base_value + delta

    assert result == expected

def test_zero_division_raises() -> None:
    with pytest.raises(ZeroDivisionError):
        _ = 1 / 0
"""

        # Act
        findings = checker.check_python_source(source, "test_pytest_sample.py")

        # Assert
        self.assertEqual(findings, ())

    def test_flags_shared_mutable_class_state_on_pytest_class(self) -> None:
        # Arrange
        source = """
class TestLeaky:
    cache = {}

    def test_empty(self) -> None:
        assert self.cache == {}
"""

        # Act
        findings = checker.check_python_source(source, "test_pytest_sample.py")

        # Assert
        self.assertEqual(
            [(f.level, f.rule) for f in findings],
            [("error", "shared-mutable-class-state")],
        )

    def test_flags_interleaved_aaa_markers_in_shell(self) -> None:
        # Arrange
        source = """#!/usr/bin/env bash
test_example() {
  # Arrange
  local x=1

  # Act
  x=2

  # Assert
  [[ "$x" == 2 ]]

  # Act
  x=3
}
"""

        # Act
        findings = checker.check_shell_source(source, "test_sample.sh")

        # Assert
        self.assertEqual([(f.level, f.rule) for f in findings], [("error", "aaa-marker-order")])


if __name__ == "__main__":
    unittest.main()
