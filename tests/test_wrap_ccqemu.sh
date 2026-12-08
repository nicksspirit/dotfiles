#!/usr/bin/env bash
# Integration test: requires the live .ccqemu rule described in
# agents/skills/fix-cpu-mismatch/references/qemu-setup.md.
set -euo pipefail

test_wraps_through_symlink_without_overwriting_hard_link() {
    local wrap=$1 scratch=$2
    local binary="$scratch/it's printf"
    local hard_link="$scratch/hard-link" symlink="$scratch/symlink"
    local output

    # Arrange
    cp -- /usr/bin/printf "$binary"
    ln -- "$binary" "$hard_link"
    ln -s -- "$binary" "$symlink"

    # Act
    bash "$wrap" "$symlink"
    output=$("$symlink" '<%s>' 'two words')

    # Assert
    [[ -L $symlink ]]
    [[ "$binary-native.ccqemu" -ef $hard_link && ! $binary -ef $hard_link ]]
    [[ $output == '<two words>' ]]
}

test_second_wrap_changes_neither_file() {
    local wrap=$1 binary=$2/rewrap
    local before

    # Arrange
    cp -- /usr/bin/printf "$binary"
    bash "$wrap" "$binary"
    before=$(stat -c '%i' -- "$binary" "$binary-native.ccqemu")

    # Act
    bash "$wrap" "$binary"

    # Assert
    [[ $(stat -c '%i' -- "$binary" "$binary-native.ccqemu") == "$before" ]]
}

test_rejects_existing_shell_script() {
    local wrap=$1 script=$2/other-script
    local status=0

    # Arrange
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$script"
    chmod +x -- "$script"
    cp -- "$script" "$script.expected"

    # Act
    bash "$wrap" "$script" || status=$?

    # Assert
    [[ $status == 1 && ! -e $script-native.ccqemu ]]
    cmp -- "$script.expected" "$script"
}

test_rejects_existing_payload() {
    local wrap=$1 binary=$2/occupied
    local status=0

    # Arrange
    cp -- /usr/bin/printf "$binary"
    ln -- "$binary" "$binary-native.ccqemu"

    # Act
    bash "$wrap" "$binary" || status=$?

    # Assert
    [[ $status == 1 && $binary -ef "$binary-native.ccqemu" ]]
}

main() (
    local repo_root wrap
    repo_root=$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
    wrap=$repo_root/agents/skills/fix-cpu-mismatch/scripts/wrap-ccqemu.sh
    scratch=$(mktemp -d)
    trap 'rm -rf -- "$scratch"' EXIT

    test_wraps_through_symlink_without_overwriting_hard_link "$wrap" "$scratch"
    test_second_wrap_changes_neither_file "$wrap" "$scratch"
    test_rejects_existing_shell_script "$wrap" "$scratch"
    test_rejects_existing_payload "$wrap" "$scratch"

    printf 'Wrapper integration test passed\n'
)

main
