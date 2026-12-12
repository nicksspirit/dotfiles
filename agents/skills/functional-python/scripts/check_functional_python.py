#!/usr/bin/env python3
"""Static AST verifier for the functional-python skill Done bar.

Zero-dependency stdlib checker. Accepts Python files or directories and prints
`path:line: [level:rule] message`. Exits 1 when any error-level finding exists.
"""

from __future__ import annotations

import ast
import sys
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

IO_CALL_NAMES = frozenset({"open"})
IO_ATTR_CALLS = frozenset(
    {
        "read_text",
        "write_text",
        "read_bytes",
        "write_bytes",
        "exists",
        "mkdir",
        "unlink",
        "now",
        "today",
        "time",
        "get",
        "post",
        "put",
        "delete",
        "run",
        "Popen",
        "check_output",
        "check_call",
    }
)
IO_MODULE_PREFIXES = frozenset(
    {"os", "subprocess", "httpx", "requests", "urllib", "socket", "sqlite3"}
)
MUTABLE_CONTAINERS = frozenset({"list", "dict", "set", "List", "Dict", "Set"})
MOCK_NAMES = frozenset({"patch", "Mock", "MagicMock", "AsyncMock", "create_autospec"})
LONG_DISPATCH_MIN_BRANCHES = 4


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    level: str  # "error" | "note"
    rule: str
    message: str


def _is_frozen_dataclass(node: ast.ClassDef) -> bool:
    for dec in node.decorator_list:
        match dec:
            case ast.Call(func=ast.Name(id="dataclass"), keywords=kws) | ast.Call(
                func=ast.Attribute(attr="dataclass"), keywords=kws
            ):
                if any(
                    kw.arg == "frozen"
                    and isinstance(kw.value, ast.Constant)
                    and kw.value.value is True
                    for kw in kws
                ):
                    return True
    return False


def _has_dataclass_decorator(node: ast.ClassDef) -> bool:
    for dec in node.decorator_list:
        match dec:
            case ast.Name(id="dataclass") | ast.Attribute(attr="dataclass"):
                return True
            case ast.Call(func=ast.Name(id="dataclass")) | ast.Call(
                func=ast.Attribute(attr="dataclass")
            ):
                return True
    return False


def _annotation_root_name(node: ast.expr | None) -> str | None:
    match node:
        case ast.Name(id=name):
            return name
        case ast.Subscript(value=ast.Name(id=name)):
            return name
        case ast.BinOp(left=left, right=right):
            for side in (left, right):
                name = _annotation_root_name(side)
                if name in MUTABLE_CONTAINERS:
                    return name
            return None
        case _:
            return None


def _is_io_call(call: ast.Call) -> str | None:
    match call.func:
        case ast.Name(id=name) if name in IO_CALL_NAMES:
            return name
        case ast.Attribute(value=ast.Name(id=mod), attr=attr) if (
            mod in IO_MODULE_PREFIXES
        ):
            return f"{mod}.{attr}"
        case ast.Attribute(attr=attr) if attr in IO_ATTR_CALLS:
            return f".{attr}()"
        case _:
            return None


def _check_init_io(path: str, cls: ast.ClassDef) -> list[Finding]:
    findings: list[Finding] = []
    for item in cls.body:
        if isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)) and item.name in {
            "__init__",
            "__post_init__",
        }:
            for node in ast.walk(item):
                if isinstance(node, ast.Call):
                    hit = _is_io_call(node)
                    if hit is not None:
                        findings.append(
                            Finding(
                                path,
                                node.lineno,
                                "error",
                                "io-in-init",
                                f"{cls.name}.{item.name} calls {hit}; pass ready-to-use values instead",
                            )
                        )
    return findings


def _check_frozen_mutable_fields(path: str, cls: ast.ClassDef) -> list[Finding]:
    if not _is_frozen_dataclass(cls):
        return []
    findings: list[Finding] = []
    for item in cls.body:
        if isinstance(item, ast.AnnAssign) and isinstance(item.target, ast.Name):
            root = _annotation_root_name(item.annotation)
            if root in MUTABLE_CONTAINERS:
                findings.append(
                    Finding(
                        path,
                        item.lineno,
                        "error",
                        "mutable-dataclass-field",
                        f"frozen dataclass {cls.name}.{item.target.id} uses mutable {root}; prefer tuple/frozenset/Mapping",
                    )
                )
    return findings


def _base_name(expr: ast.expr) -> str:
    match expr:
        case ast.Name(id=name):
            return name
        case ast.Attribute(attr=attr):
            return attr
        case ast.Subscript(value=inner):
            return _base_name(inner)
        case _:
            return ""


def _protocol_method_sets(tree: ast.AST) -> tuple[frozenset[str], ...]:
    sets: list[frozenset[str]] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and any(
            _base_name(base) == "Protocol" for base in node.bases
        ):
            methods = frozenset(
                n.name
                for n in node.body
                if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))
                and not n.name.startswith("__")
            )
            if methods:
                sets.append(methods)
    return tuple(sets)


def _check_stateless_class(
    path: str, cls: ast.ClassDef, protocol_sets: tuple[frozenset[str], ...]
) -> list[Finding]:
    if _has_dataclass_decorator(cls):
        return []
    if any(_base_name(base) != "object" for base in cls.bases):
        return []

    methods = [
        n for n in cls.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))
    ]
    if not methods:
        return []
    if any(m.name in {"__init__", "__new__", "__enter__", "__aenter__"} for m in methods):
        return []
    if any(isinstance(n, (ast.Assign, ast.AnnAssign)) for n in cls.body):
        return []

    method_names = {m.name for m in methods if not m.name.startswith("__")}
    if method_names and any(pset <= method_names for pset in protocol_sets):
        return []

    uses_self_attr = any(
        isinstance(node, ast.Attribute)
        and isinstance(node.value, ast.Name)
        and node.value.id == "self"
        for method in methods
        for node in ast.walk(method)
    )
    if uses_self_attr:
        return []

    return [
        Finding(
            path,
            cls.lineno,
            "error",
            "stateless-class",
            f"class {cls.name} owns no state or lifecycle; prefer top-level functions",
        )
    ]


def _dispatch_target(test: ast.expr) -> str | None:
    match test:
        case ast.Compare(left=left, ops=[ast.Eq() | ast.In()], comparators=[_]):
            return ast.dump(left)
        case ast.Call(func=ast.Name(id="isinstance"), args=[arg, _]):
            return ast.dump(arg)
        case _:
            return None


def _check_long_elif_dispatch(path: str, tree: ast.AST) -> list[Finding]:
    findings: list[Finding] = []
    seen_ifs: set[int] = set()

    for node in ast.walk(tree):
        if not isinstance(node, ast.If) or id(node) in seen_ifs:
            continue
        first_target = _dispatch_target(node.test)
        if first_target is None:
            continue

        branches = 1
        current = node
        while len(current.orelse) == 1 and isinstance(current.orelse[0], ast.If):
            nxt = current.orelse[0]
            seen_ifs.add(id(nxt))
            if _dispatch_target(nxt.test) != first_target:
                break
            branches += 1
            current = nxt

        if branches >= LONG_DISPATCH_MIN_BRANCHES:
            findings.append(
                Finding(
                    path,
                    node.lineno,
                    "error",
                    "long-elif-dispatch",
                    f"{branches}-branch if/elif dispatch on the same target; prefer a lookup table or match/case",
                )
            )
    return findings


def _check_mock_usage(path: str, tree: ast.AST) -> list[Finding]:
    findings: list[Finding] = []
    for node in ast.walk(tree):
        match node:
            case ast.ImportFrom(module=mod, names=aliases) if (
                mod is not None and mod.endswith("mock")
            ):
                names = ", ".join(a.name for a in aliases)
                findings.append(
                    Finding(
                        path,
                        node.lineno,
                        "note",
                        "mock-usage",
                        f"imports mock helper ({names}); verify pure core or Protocol fake cannot replace it",
                    )
                )
            case ast.Call(func=ast.Name(id=name)) if name in MOCK_NAMES:
                findings.append(
                    Finding(
                        path,
                        node.lineno,
                        "note",
                        "mock-usage",
                        f"uses {name}(); verify pure core or Protocol fake cannot replace it",
                    )
                )
    return findings


def check_source(source: str, path: str = "<memory>") -> tuple[Finding, ...]:
    """Run all AST checks against Python source text without performing I/O."""
    tree = ast.parse(source, filename=path)
    protocol_sets = _protocol_method_sets(tree)
    findings: list[Finding] = []

    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef):
            findings.extend(_check_init_io(path, node))
            findings.extend(_check_frozen_mutable_fields(path, node))
            findings.extend(_check_stateless_class(path, node, protocol_sets))

    findings.extend(_check_long_elif_dispatch(path, tree))
    findings.extend(_check_mock_usage(path, tree))
    return tuple(sorted(findings, key=lambda f: (f.path, f.line, f.rule)))


def _iter_python_files(targets: Iterable[str]) -> list[Path]:
    files: list[Path] = []
    for raw in targets:
        target = Path(raw)
        if target.is_dir():
            files.extend(sorted(target.rglob("*.py")))
        elif target.is_file() and target.suffix == ".py":
            files.append(target)
    return files


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if not args or args[0] in {"-h", "--help"}:
        print("Usage: check_functional_python.py <file-or-dir> [...]", file=sys.stderr)
        return 0 if args else 2

    all_findings: list[Finding] = []
    for file_path in _iter_python_files(args):
        source = file_path.read_text(encoding="utf-8")
        all_findings.extend(check_source(source, str(file_path)))

    for finding in all_findings:
        print(
            f"{finding.path}:{finding.line}: [{finding.level}:{finding.rule}] {finding.message}"
        )

    errors = sum(f.level == "error" for f in all_findings)
    notes = len(all_findings) - errors
    if not all_findings:
        print("functional-python check passed (0 errors, 0 notes)")
    else:
        print(f"functional-python check: {errors} error(s), {notes} note(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
