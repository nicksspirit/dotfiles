---
name: fix-cpu-mismatch
description: Diagnose CLI SIGILL (Illegal instruction, exit 132) or missing CPU features on older hardware; find a compatible native build or use emulation when supported.
---

# Fix a CPU instruction mismatch

## 1. Diagnose

On Linux, start with these commands; on other systems, use equivalent path, binary, and CPU inspection tools.

```bash
cmd=tool-name
command -v "$cmd"
path=$(which -- "$cmd")            # use the executable path, not a shell alias/function
bin=$(readlink -f -- "$path")
file -- "$bin"
stat -c 'inode=%i links=%h mode=%a %n' -- "$bin"
uname -m
lscpu  # Linux: inspect the CPU architecture and flags/features
```

Reproduce with the smallest safe invocation. Record the output and exit status before changing files. Exit 132 suggests SIGILL, not necessarily a CPU mismatch; look for a feature error or use a debugger to disassemble at the faulting instruction if the cause is unclear (`coredumpctl debug` on Linux with systemd coredumps). If `file` reports a script, inspect its `exec` target or runtime first; leave the script intact.

Compare the binary's architecture (`file`) and documented CPU requirements with the features exposed to the running OS or VM. On Linux, `lscpu` shows the available flags or features; on other systems, use the OS's CPU feature report. Examples of potentially missing features on x86-64 are SSE4.2, PCLMUL, AES-NI, AVX, and AVX2. A binary built for a different architecture is a separate issue from a missing instruction-set feature.

| Finding | Route |
| --- | --- |
| Source, compatible build, or alternate runtime available | A: native first |
| No compatible native build; Linux x86-64 ELF | B: QEMU wrapper |
| No compatible native build; other platform or binary format | Find a platform-specific emulator or replacement |
| Feature mismatch not established | Keep diagnosing; do not wrap yet |

## 2A. Native first

1. Look for a supported build or runtime that fits the host. For example, try a project's Node.js/npm build instead of Bun when Bun requires SSE4.2.
2. If the runtime is the blocker, check for a trusted compatible build of it. For example, check no-SSE4.2 Bun builds (Barcelona / `bun-no-sse4.2`) when that is the missing feature. Verify provenance and CPU requirements before installing.
3. Build for a baseline your CPU supports and apply it to bundled dependencies too. For baseline x86-64, examples are `RUSTFLAGS='-C target-cpu=x86-64'`, `GOAMD64=v1`, and `-march=x86-64` for C/C++. Use the equivalent target for other architectures.

If the alternate runtime still crashes, isolate any bundled native module and check its build flags and instructions against the host's features. For ELF, `readelf -n` can show ISA notes, but missing notes do not prove compatibility. Accept the native route only after verification.

## 2B. QEMU fallback

The bundled wrapper is for x86-64 ELF executables on Linux with `qemu-x86_64` and `binfmt_misc`. For other platforms or architectures, use a matching emulator and follow its setup instructions instead.

```bash
command -v qemu-x86_64
cat /proc/sys/fs/binfmt_misc/ccqemu
```

Expect `enabled`, `extension .ccqemu`, `flags: P`, and interpreter `/usr/local/libexec/ccqemu`. If an existing rule uses a different name, the helper finds it by suffix and flags. `P` preserves the original `argv[0]` for multi-call binaries and their re-exec helpers. If the rule is missing, disabled, or fails after reboot, follow [QEMU setup and recovery](references/qemu-setup.md) before wrapping.

Get permission before changing an installation or running privileged commands. Pause the tool's auto-updater while wrapping, if supported. Resolve `skill_dir` to the directory containing this file, then run:

```bash
bash "$skill_dir/scripts/wrap-ccqemu.sh" "$path"
```

The helper resolves symlinks, preserves the original ELF at `<resolved-path>-native.ccqemu`, and atomically replaces the resolved entry with a mode-755 POSIX wrapper that `exec`s the absolute `.ccqemu` path and forwards `"$@"`. It does not truncate the original inode or change its mode, so other hard links keep working. A second run against its own valid wrapper changes nothing. An existing hand-written wrapper is left alone; inspect its target and verify it instead.

If a self-update restores an ELF at the command path (`file -- "$bin"`), verify whether the new version needs QEMU. Before rewrapping, preserve the old payload under an unused versioned `.ccqemu` name; the helper refuses to overwrite it. If installation stopped at a post-install command, rerun that command after `--version` works (e.g. `"$path" install` for `agy`).

## 3. Verify and report

```bash
"$path" --version
```

Require exit 0 for `--version` and a relevant subcommand or multi-call helper, if applicable. Report native vs. QEMU, exact paths changed, and actual exit statuses. If the new wrapper fails and rollback is needed, confirm it is still the helper's wrapper and the payload is intact; move the payload back over the wrapper with `mv -fT -- "$bin-native.ccqemu" "$bin"`.

## Troubleshooting

- **Hard links / wrapper twice:** never redirect into an existing ELF path. Inspect links with `stat`; use the helper for ELF files and inspect existing wrappers rather than wrapping them again.
- **Broken pipe with `pipefail`:** run version/list checks without `| head` or capture output before trimming it. An early consumer can cause SIGPIPE (141), not SIGILL (132).
