---
name: functional-python
description: Functional core, imperative shell design for Python. Use when designing or refactoring Python domain data, branching/dispatch logic, I/O boundaries, or mock-heavy tests.
---

# Functional Python

Structure Python as a **functional core, imperative shell**: pure transformations over explicit data in the center; I/O, caches, and system state at thin boundaries.

## Data & ownership

- **Value objects for domain data**: represent explicit domain values with ordinary Python types or `@dataclass(frozen=True)` (prefer `tuple` and `frozenset` fields). Transform via pure functions and `dataclasses.replace(...)`.
- **Stateless functions by default**: write top-level functions with explicit inputs and outputs whenever an operation does not own state.
- **Classes for real ownership**: use a class when it owns mutable state, enforces invariants, manages a lifecycle (e.g., ORM models, views, caches, stateful test fakes), or defines a `Protocol` contract. Pass ready-to-use values into `__init__` (keep constructors and `__post_init__` free of I/O).

## Branching & dispatch

Choose the branching shape that matches the decision structure:

- **Data table (`dict`, `tuple`, or registry of frozen specs)**: use when mapping keys or variants to static values, metadata, or config. Keep shared rules and field flags in one canonical registry rather than repeating parallel sets across modules.
- **Structural `match`/`case`** (Python 3.10+): use when dispatching on **data shape** — tagged variants, dataclass fields, sequence/mapping destructuring, or `(op, value)` pairs where matching and unpacking happen together.
- **`if`/`elif`**: use for **independent boolean predicates**, numeric range/ordering comparisons, regex/membership checks, or short guard clauses and early returns where there is no shape to destructure.

## Boundaries & effects

- **Push effects to the shell**: read files, databases, network APIs, caches, and clocks (`today`/`now`) at entry boundaries, then pass the resulting values into pure functions. Extend existing boundary `Protocol`s/adapters instead of calling filesystem or network APIs directly inside handlers.
- **Inject effects into decision loops**: when an algorithm interleaves pure decisions with lookups or I/O (e.g., tree walking, retry/relaxation loops, batch caching), accept a callable or `Protocol` collaborator so the decision logic stays pure and testable in isolation.
- **Separate planning from execution**: for multi-step orchestration, compute the plan/partition purely first, then run the side effects against that plan.

## Idioms & pragmatism

- Prefer comprehensions and generator expressions over `map()`/`filter()`/`reduce()`.
- Use local mutable `list`/`dict`/`set` accumulators inside a pure function when clearer, and freeze (`tuple(...)`) at the return boundary.
- Preserve local framework conventions, public contracts, and standard Python exceptions at boundaries rather than introducing foreign FP wrappers (custom monads/`Result` types).

## Testing

- **Mock-free unit tests for the core**: test pure transformations, parsers, registries, and injected decision loops with plain inputs/outputs and zero mocks.
- **Boundary tests for the shell**: test effectful boundaries with small stateful `Protocol` fakes or integration tests. Treat mock-heavy setup as a signal to extract a pure core or inject a collaborator.

## Done bar

Before finishing, resolve `skill_dir` to the directory containing this file and run the static verifier on modified or added Python files:

```bash
python3 "$skill_dir/scripts/check_functional_python.py" <paths...>
```

Resolve any reported errors, inspect any `mock-usage` notes, and confirm all four checks:

1. Every pure decision or transformation runs in isolation with no DB, HTTP, cache, or system clock access.
2. Every multi-branch dispatch uses the matching shape (table for static mapping, `match`/`case` for shape destructuring, `if`/`elif` for independent predicates).
3. Shared rules and field metadata live in a single canonical data structure.
4. Every new pure function or module has direct mock-free unit tests (not solely end-to-end integration coverage).
