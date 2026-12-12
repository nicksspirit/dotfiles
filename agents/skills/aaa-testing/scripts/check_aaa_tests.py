#!/usr/bin/env python3
"""Static verifier for the aaa-testing skill Done bar (Python and Bash tests).

Zero-dependency stdlib checker. Accepts test files or directories and prints
`path:line: [level:rule] message`. Exits 1 when any error-level finding exists.
"""

from __future__ import annotations

import ast
import io
import re
import sys
import tokenize
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

AAA_MARKER_RE = re.compile(r"^\s*(?:#|//)\s*(arrange|act|assert)\b", re.IGNORECASE)
PHASE_ORDER = {"arrange": 0, "act": 1, "assert": 2}
SHELL_TEST_FN_RE = re.compile(r"^\s*(test_[A-Za-z0-9_]+)\s*\(\s*\)\s*[{(]")
SHELL_SLEEP_RE = re.compile(r"(?:^|[;&|]\s*)sleep\s+")
EQ_ASSERT_METHODS = frozenset({"assertEqual", "assertIs", "assertDictEqual", "assertListEqual", "assertSetEqual", "assertTupleEqual"})


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    level: str  # "error" | "note"
    rule: str
    message: str


def _is_test_function(node: ast.AST) -> bool:
    return isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name.startswith("test_")


def _is_assertion_node(node: ast.AST) -> bool:
    match node:
        case ast.Assert():
            return True
        case ast.Call(func=ast.Attribute(attr=attr)) if (
            attr.startswith("assert") or attr in {"raises", "warns", "deprecated_call", "fail"}
        ):
            return True
        case ast.Call(func=ast.Name(id=name)) if name.startswith("assert") or name == "fail":
            return True
        case _:
            return False


def _is_tautological(node: ast.AST) -> bool:
    match node:
        case ast.Assert(test=ast.Compare(left=left, ops=[ast.Eq() | ast.Is()], comparators=[right])):
            return ast.dump(left) == ast.dump(right)
        case ast.Call(func=ast.Attribute(attr=attr), args=[left, right, *_]) if attr in EQ_ASSERT_METHODS:
            return ast.dump(left) == ast.dump(right)
        case _:
            return False


def _is_sleep_call(node: ast.AST) -> bool:
    match node:
        case ast.Call(func=ast.Attribute(attr="sleep")) | ast.Call(func=ast.Name(id="sleep")):
            return True
        case _:
            return False


def _python_comment_lines(source: str) -> dict[int, str]:
    comments: dict[int, str] = {}
    for tok in tokenize.generate_tokens(io.StringIO(source).readline):
        if tok.type == tokenize.COMMENT:
            comments[tok.start[0]] = tok.string
    return comments


def _check_aaa_marker_pairs(
    path: str, fn_name: str, numbered_lines: Iterable[tuple[int, str]]
) -> list[Finding]:
    findings: list[Finding] = []
    seen_phases: list[tuple[int, str]] = []

    for lineno, raw in numbered_lines:
        m = AAA_MARKER_RE.match(raw)
        if not m:
            continue
        phase = m.group(1).lower()
        if seen_phases:
            _, prev_phase = seen_phases[-1]
            if PHASE_ORDER[phase] < PHASE_ORDER[prev_phase]:
                findings.append(
                    Finding(
                        path,
                        lineno,
                        "error",
                        "aaa-marker-order",
                        f"{fn_name}: #{phase.title()} appears after #{prev_phase.title()}; split interleaved AAA cycles into separate tests",
                    )
                )
            elif phase == prev_phase and phase in {"act", "assert"}:
                findings.append(
                    Finding(
                        path,
                        lineno,
                        "error",
                        "aaa-marker-order",
                        f"{fn_name}: duplicate #{phase.title()} section; keep one Act and one Assert per test",
                    )
                )
        seen_phases.append((lineno, phase))
    return findings


def _is_test_class(cls: ast.ClassDef) -> bool:
    if cls.name.startswith("Test"):
        return True
    for base in cls.bases:
        match base:
            case ast.Name(id=name) if "TestCase" in name:
                return True
            case ast.Attribute(attr=name) if "TestCase" in name:
                return True
    return False


def check_python_source(source: str, path: str = "<memory>") -> tuple[Finding, ...]:
    """Run AAA AST checks against Python test source without performing I/O."""
    tree = ast.parse(source, filename=path)
    comments = _python_comment_lines(source)
    findings: list[Finding] = []

    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and _is_test_class(node):
            for item in node.body:
                if isinstance(item, ast.Assign) and isinstance(
                    item.value, (ast.List, ast.Dict, ast.Set)
                ):
                    for target in item.targets:
                        if isinstance(target, ast.Name) and not target.id.isupper():
                            findings.append(
                                Finding(
                                    path,
                                    item.lineno,
                                    "error",
                                    "shared-mutable-class-state",
                                    f"{node.name}.{target.id} is mutable class state shared across tests; initialize via a fresh fixture, setUp, or per-test Arrange",
                                )
                            )

        if not _is_test_function(node):
            continue

        assert isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        has_assertion = False
        for child in ast.walk(node):
            if _is_assertion_node(child):
                has_assertion = True
            if _is_tautological(child):
                findings.append(
                    Finding(
                        path,
                        getattr(child, "lineno", node.lineno),
                        "error",
                        "tautological-assert",
                        f"{node.name} compares an expression to itself; assert against a concrete expected value",
                    )
                )
            if _is_sleep_call(child):
                findings.append(
                    Finding(
                        path,
                        getattr(child, "lineno", node.lineno),
                        "note",
                        "sleep-in-test",
                        f"{node.name} calls sleep(); prefer deterministic fakes or synchronization",
                    )
                )

        if not has_assertion:
            findings.append(
                Finding(
                    path,
                    node.lineno,
                    "error",
                    "no-assertion",
                    f"{node.name} contains no assertion; add an Assert phase verifying the expected outcome",
                )
            )

        end_line = node.end_lineno or node.lineno
        fn_comments = (
            (lineno, text)
            for lineno, text in sorted(comments.items())
            if node.lineno <= lineno <= end_line
        )
        findings.extend(_check_aaa_marker_pairs(path, node.name, fn_comments))

    return tuple(sorted(findings, key=lambda f: (f.path, f.line, f.rule)))


def check_shell_source(source: str, path: str = "<memory>") -> tuple[Finding, ...]:
    """Run AAA structure checks against Bash test_*() functions without performing I/O."""
    lines = source.splitlines()
    findings: list[Finding] = []
    idx = 0

    while idx < len(lines):
        m = SHELL_TEST_FN_RE.match(lines[idx])
        if not m:
            idx += 1
            continue
        fn_name = m.group(1)
        start = idx
        idx += 1
        while idx < len(lines) and not re.match(r"^[})]\s*$", lines[idx]):
            idx += 1
        body = lines[start : idx + 1]
        findings.extend(
            _check_aaa_marker_pairs(
                path, fn_name, ((start + 1 + offset, line) for offset, line in enumerate(body))
            )
        )

        for offset, line in enumerate(body):
            stripped = line.lstrip()
            if not stripped.startswith("#") and SHELL_SLEEP_RE.search(stripped):
                findings.append(
                    Finding(
                        path,
                        start + offset + 1,
                        "note",
                        "sleep-in-test",
                        f"{fn_name} calls sleep; prefer deterministic synchronization",
                    )
                )
        idx += 1

    return tuple(sorted(findings, key=lambda f: (f.path, f.line, f.rule)))


def _iter_test_files(targets: Iterable[str]) -> list[Path]:
    files: list[Path] = []
    for raw in targets:
        target = Path(raw)
        if target.is_dir():
            files.extend(
                sorted(
                    p
                    for p in target.rglob("*")
                    if p.is_file()
                    and p.suffix in {".py", ".sh"}
                    and (p.name.startswith("test_") or p.name.endswith("_test.py"))
                )
            )
        elif target.is_file() and target.suffix in {".py", ".sh"}:
            files.append(target)
    return files


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if not args or args[0] in {"-h", "--help"}:
        print("Usage: check_aaa_tests.py <test-file-or-dir> [...]", file=sys.stderr)
        return 0 if args else 2

    all_findings: list[Finding] = []
    for file_path in _iter_test_files(args):
        source = file_path.read_text(encoding="utf-8")
        if file_path.suffix == ".py":
            all_findings.extend(check_python_source(source, str(file_path)))
        else:
            all_findings.extend(check_shell_source(source, str(file_path)))

    for finding in all_findings:
        print(
            f"{finding.path}:{finding.line}: [{finding.level}:{finding.rule}] {finding.message}"
        )

    errors = sum(f.level == "error" for f in all_findings)
    notes = len(all_findings) - errors
    if not all_findings:
        print("aaa-testing check passed (0 errors, 0 notes)")
    else:
        print(f"aaa-testing check: {errors} error(s), {notes} note(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
