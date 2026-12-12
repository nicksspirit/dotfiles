---
name: aaa-testing
description: Arrange-Act-Assert (AAA) test structure and hygiene. Use when structuring test bodies (Arrange/Act/Assert), cleaning up tangled or flaky tests, or auditing test isolation and parameterization; complements workflow skills like tdd.
---

# AAA Testing

Structure every test into three distinct, non-overlapping phases — **Arrange**, **Act**, **Assert** — testing one behavior per test with deterministic isolation. Follow the repository's existing test framework (e.g., `pytest`, `unittest`, or shell tests) and leverage its native capabilities cleanly. When paired with `tdd`, let `tdd` govern seam selection and red → green slicing while this skill governs each test's anatomy, isolation, and static verification.

## Three phases

- **Arrange**: set up only the inputs, preconditions, and fakes needed for this test. Extract repeated setup into composable framework fixtures (e.g., function-scoped fixtures, `setUp`, or `arrange_*` builders) while keeping the inputs that explain *this* test's scenario visible in the test itself.
- **Act**: execute **one** behavior under test (a single call, CLI invocation, or request) and capture its return value, output, or expected exception (e.g., `pytest.raises` / `assertRaises`).
- **Assert**: verify the exact expected outcome(s) against concrete values. State expected literals directly instead of recomputing the implementation or comparing a value to itself.
- **Separate phases visibly**: put a blank line between Arrange, Act, and Assert, and use `# Arrange` / `# Act` / `# Assert` (or `// ...`) markers in multi-line tests and shell test suites.

## Scope & isolation

- **One behavior per test**: split multi-scenario workflows into separate tests instead of interleaving `Act → Assert → Act → Assert` cycles in a single test function.
- **Behavior-driven names**: name tests after the public capability and expected outcome (e.g., `test_<behavior_or_scenario>_<expected>`) so failures state what broke without coupling to internal structure.
- **Deterministic isolation**: give each test fresh state, temp directories (e.g., `tmp_path` / `TemporaryDirectory`), and fake clocks/I/O boundaries. Avoid `sleep` waits, shared mutable fixtures/class state, ambient `$HOME`/network reads, and execution-order dependencies.
- **Flat, parameterized cases**: keep control-flow branching (`if`/`else`) out of assertions. When testing multiple input/output pairs against the same behavior, use the framework's native parameterization (e.g., `@pytest.mark.parametrize`, `subTest`, or table-driven cases) rather than cramming multiple Act/Assert cycles into one test.

## Done bar

Before finishing, resolve `skill_dir` to the directory containing this file and run the static verifier on modified or added Python or Bash test files:

```bash
python3 "$skill_dir/scripts/check_aaa_tests.py" <test-paths...>
```

Resolve all reported errors, inspect any notes, run the project's test suite, and confirm:

1. Every test exercises one clear Act and asserts concrete expected outcomes.
2. Arrange, Act, and Assert appear once in order with no interleaved Act/Assert cycles.
3. Shared setup uses fresh, isolated fixtures or builders, and multi-case coverage uses native parameterization where supported.
4. Every test passes independently in any order with no shared mutable state or flaky sleeps.
