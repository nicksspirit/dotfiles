#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

is_x86_64_elf() {
    local path=$1 kind

    [[ -f $path && -x $path && ! -L $path ]] || return 1
    kind=$(LC_ALL=C file -b -- "$path") || return 1
    [[ $kind == 'ELF 64-bit LSB '*executable*,\ x86-64,* ]]
}

render_wrapper() {
    local payload=$1

    # Escape apostrophes for a POSIX shell single-quoted path.
    printf '%s\n' '#!/bin/sh'
    printf "exec '%s' \"\$@\"\n" "${payload//\'/\'\\\'\'}"
}

validate_wrap_target() {
    local binary=$1 payload=$2

    is_x86_64_elf "$binary" || fail "Expected an executable x86-64 ELF, not an existing script: $binary"
    [[ -O $binary && ! -u $binary && ! -g $binary ]] || fail "Use only on an owned, non-set-ID binary: $binary"
    [[ ! -e $payload && ! -L $payload ]] || fail "Payload already exists; preserve it under a versioned name before rewrapping: $payload"
}

has_enabled_ccqemu_rule() {
    local rule

    for rule in /proc/sys/fs/binfmt_misc/*; do
        [[ ${rule##*/} != register && -r $rule ]] || continue

        if grep -Fxq 'extension .ccqemu' "$rule" &&
            grep -Fxq enabled "$rule" &&
            grep -Fxq 'flags: P' "$rule"; then
            return 0
        fi
    done

    return 1
}

install_wrapper() (
    local binary=$1 payload=$2

    staged_wrapper=$(mktemp -- "${binary%/*}/.ccqemu-wrapper.XXXXXXXX")
    trap 'rm -f -- "$staged_wrapper"' EXIT
    render_wrapper "$payload" > "$staged_wrapper"
    chmod 755 -- "$staged_wrapper"

    # Preserve the ELF inode first, then replace the old directory entry, not its contents.
    ln -T -- "$binary" "$payload"
    mv -fT -- "$staged_wrapper" "$binary"
)

main() {
    [[ $# == 1 ]] || fail "Usage: $0 <binary-path>"

    local binary payload
    binary=$(realpath -e -- "$1") || fail "Cannot resolve: $1"
    payload=$binary-native.ccqemu

    if [[ -f $binary && -x $binary ]] && cmp -s -- "$binary" <(render_wrapper "$payload"); then
        is_x86_64_elf "$payload" || fail "Wrapper exists but its ELF payload is missing or invalid: $payload"
        printf 'Already wrapped: %s -> %s\n' "$binary" "$payload"
        return 0
    fi

    validate_wrap_target "$binary" "$payload"
    command -v qemu-x86_64 >/dev/null || fail 'qemu-x86_64 not found'
    has_enabled_ccqemu_rule || fail 'Expected an enabled .ccqemu binfmt rule with flag P; see references/qemu-setup.md in the skill directory'

    install_wrapper "$binary" "$payload"
    printf 'Preserved ELF: %s\nCreated wrapper: %s\n' "$payload" "$binary"
}

main "$@"
