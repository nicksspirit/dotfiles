# Agents

The `agents` package stows `~/.agents/`.

## Managed files

- `~/.agents/.skill-lock.json` pins skills used by `npx skills`.
- `~/.agents/.skillx-managed.json` is the versioned ownership ledger maintained automatically by `skillx sync`.
- `agents/skills/` holds local skill sources. To expose a skill globally to Pi, link its directory into `~/.agents/skills/`; that directory is not managed by Stow.
- `agents/skills/in-ste/SKILL.md` is a local technical-writing skill.
- `agents/skills/functional-python/SKILL.md` guides functional-core/imperative-shell Python design and includes `scripts/check_functional_python.py`.
- `agents/skills/aaa-testing/SKILL.md` guides Arrange-Act-Assert test structure and includes `scripts/check_aaa_tests.py`.
- `agents/skills/run-on/SKILL.md` inspects local CPU/memory capacity and dispatches remote builds/commands via `scripts/run-on.sh` and `scripts/targets/` adapters (starting with `fold3`).
- Invoke `/skill:fix-cpu-mismatch` in Pi or `$fix-cpu-mismatch` in Codex to diagnose CPU instruction mismatches on older hardware. The skill is explicit-only in both. The skill provides an idempotent Linux QEMU wrapper that preserves the original x86-64 ELF binary. Its integration test, `tests/test_wrap_ccqemu.sh`, requires a live `.ccqemu` rule (see [QEMU setup](../agents/skills/fix-cpu-mismatch/references/qemu-setup.md)).

The lockfile is desired state for `skillx`. `skillx sync` validates every declared source and skill concurrently before installing or updating anything, and post-install setup invokes that command after the lockfile and Node tooling are available. Indeterminate remote state blocks sync without changing installed skills or desired state.

The ownership ledger records custody automatically. `skillx sync` manages every declared skill it successfully installs or updates, including pre-existing installations, and preserves earlier records so deleting a desired entry does not erase the information needed for pruning. `skillx sync --prune` verifies ownership up front and removes a retired installation only when its ledger record and installed inventory agree on one exact path, skill name, and source; ambiguous matches block the run without changing any files. If both the recorded name and path are already absent, `skillx sync --prune` cleans up only the stale ledger record. Installations outside the ledger remain untouched. Live sync and prune mutations retain rollback snapshots until inventory verification and the atomic ledger update succeed.
