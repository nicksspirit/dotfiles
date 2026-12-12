#!/usr/bin/env bash
set -euo pipefail

# Executable checks replacing prose rules from docs/agents/*.md and AGENTS.md.
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT

source "$repo_root/scripts/package-registry.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  return 1
}

arrange_ssh_fixture() {
  local name=$1
  local ssh_output=$2
  shift 2

  ssh_case_dir="$test_dir/$name"
  ssh_fake_bin="$ssh_case_dir/bin"
  ssh_fake_home="$ssh_case_dir/home"
  mkdir -p "$ssh_fake_bin" "$ssh_fake_home/.ssh"

  local key
  for key in "$@"; do
    touch "$ssh_fake_home/.ssh/$key"
  done

  printf '#!/bin/sh\nprintf "%s"\n' "$ssh_output" > "$ssh_fake_bin/ssh"
  chmod +x "$ssh_fake_bin/ssh"
}

test_registry_is_pure_bash() {
  # Arrange
  local shim_bin="$test_dir/no-parsers-bin"
  local cmd status=0
  mkdir -p "$shim_bin"
  for cmd in jq yq python python3; do
    printf '#!/bin/sh\necho "forbidden parser %s invoked" >&2\nexit 99\n' "$cmd" > "$shim_bin/$cmd"
    chmod +x "$shim_bin/$cmd"
  done

  # Act
  PATH="$shim_bin:$PATH" bash -euo pipefail -c '
    source "$1/scripts/package-registry.sh"
    for id in "${REGISTRY_UNIT_IDS[@]}"; do
      registry_load_unit "$id"
      registry_resolve "$id" >/dev/null
    done
  ' _ "$repo_root" || status=$?

  # Assert
  [[ "$status" == 0 ]] || fail "scripts/package-registry.sh invoked jq, yq, or python"
}

test_registry_schema_and_uniqueness() {
  # Arrange
  local id alias dep
  local errors=()
  declare -A seen_ids=()
  declare -A seen_aliases=()

  # Act
  for id in "${REGISTRY_UNIT_IDS[@]}"; do
    [[ -z "${seen_ids[$id]+x}" ]] || errors+=("duplicate REGISTRY_UNIT_IDS entry: $id")
    seen_ids[$id]=1

    if ! registry_load_unit "$id"; then
      errors+=("failed to load unit: $id")
      continue
    fi
    [[ "$REGISTRY_ID" == "$id" ]] || errors+=("missing or mismatched registry_load_unit stanza: $id")

    case "$REGISTRY_INSTALL_METHOD" in
      ''|apt|github|snap|installer) ;;
      *) errors+=("$id has unknown REGISTRY_INSTALL_METHOD: $REGISTRY_INSTALL_METHOD") ;;
    esac

    for alias in "${REGISTRY_ALIASES[@]-}"; do
      [[ -n "$alias" ]] || continue
      [[ -z "${seen_aliases[$alias]+x}" ]] || errors+=("duplicate alias: $alias")
      seen_aliases[$alias]="$id"
    done

    for dep in "${REGISTRY_PACKAGE_DEPENDENCIES[@]-}"; do
      [[ -n "$dep" ]] || continue
      registry_resolve "$dep" >/dev/null 2>&1 || errors+=("$id depends on unknown unit: $dep")
    done

    if [[ -n "$REGISTRY_STOW_PACKAGE" && ! -d "$repo_root/$REGISTRY_STOW_PACKAGE" ]]; then
      errors+=("$id stow package dir missing: $REGISTRY_STOW_PACKAGE")
    fi
  done

  for alias in "${!seen_aliases[@]}"; do
    [[ -z "${seen_ids[$alias]+x}" ]] || errors+=("alias $alias collides with canonical ID")
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_registry_hooks_are_wired() {
  # Arrange
  local id hook
  local errors=()
  declare -A declared_hooks=()

  # Act
  for id in "${REGISTRY_UNIT_IDS[@]}"; do
    registry_load_unit "$id"
    [[ -n "$REGISTRY_SETUP_HOOK" ]] || continue
    declared_hooks[$REGISTRY_SETUP_HOOK]=1
    if ! grep -Eq "registry_hook_selected[[:space:]]+${REGISTRY_SETUP_HOOK}([^A-Za-z0-9:_-]|\$)" \
      "$repo_root/bootstrap.sh" "$repo_root"/scripts/setup-*.sh; then
      errors+=("dead REGISTRY_SETUP_HOOK on $id: $REGISTRY_SETUP_HOOK")
    fi
  done

  while IFS= read -r hook; do
    [[ -n "$hook" ]] || continue
    [[ -n "${declared_hooks[$hook]+x}" ]] || errors+=("undeclared hook referenced: $hook")
  done < <(
    grep -Eho 'registry_hook_selected[[:space:]]+[A-Za-z0-9:_-]+' \
      "$repo_root/bootstrap.sh" "$repo_root"/scripts/setup-*.sh | awk '{print $2}' | sort -u
  )

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_setup_scripts_conventions() {
  # Arrange
  local script
  local errors=()

  # Act
  for script in "$repo_root"/scripts/setup-*.sh; do
    [[ -x "$script" ]] || errors+=("not executable: $script")
    bash -n "$script" 2>/dev/null || errors+=("syntax error: $script")
    grep -q 'lib\.sh' "$script" || errors+=("missing lib.sh source: $script")
    grep -q 'enable_error_trap' "$script" || errors+=("missing enable_error_trap: $script")
    if grep -Eq '^[[:space:]]*echo([[:space:]]|$)' "$script"; then
      errors+=("ad hoc echo in $script")
    fi
    if grep -Eq '^[[:space:]]*trap[[:space:]].*\bEXIT\b' "$script"; then
      errors+=("overrides shared EXIT trap: $script")
    fi
    if grep -Ev 'status (plan|run)' "$script" | grep -Eq '\bmktemp\b'; then
      errors+=("raw mktemp instead of make_temp_dir: $script")
    fi
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_setup_scripts_accept_help_and_dry_run_and_reject_unknown_flags() {
  # Arrange
  local script rc
  local fake_home="$test_dir/cli-home"
  local errors=()
  mkdir -p "$fake_home"

  # Act
  for script in "$repo_root"/scripts/setup-*.sh; do
    HOME="$fake_home" NO_COLOR=1 "$script" --help >/dev/null 2>&1 || \
      errors+=("failed --help: $script")
    HOME="$fake_home" NO_COLOR=1 BOOTSTRAP_PACKAGES="__core__" "$script" --dry-run >/dev/null 2>&1 || \
      errors+=("failed --dry-run: $script")

    rc=0
    HOME="$fake_home" NO_COLOR=1 "$script" --definitely-unknown-flag >/dev/null 2>&1 || rc=$?
    [[ "$rc" != 0 ]] || errors+=("accepted unknown flag: $script")
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_curl_uses_silent_fail_flags() {
  # Arrange
  local file line
  local errors=()

  # Act
  for file in "$repo_root/bootstrap.sh" "$repo_root"/scripts/*.sh; do
    while IFS= read -r line; do
      [[ "$line" == *"curl "* ]] || continue
      [[ "$line" =~ ^[[:space:]]*# ]] && continue
      [[ "$line" == *REGISTRY_INSTALL_NAMES* ]] && continue
      if ! [[ "$line" =~ curl[[:space:]]+-[a-zA-Z]*f[a-zA-Z]* ]] || \
         ! [[ "$line" =~ curl[[:space:]]+-[a-zA-Z]*S[a-zA-Z]* ]] || \
         ! [[ "$line" =~ curl[[:space:]]+-[a-zA-Z]*s[a-zA-Z]* ]]; then
        errors+=("$file: $line")
      fi
    done < "$file"
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "curl missing -fsS/-sSf flags: $(printf '%s; ' "${errors[@]}")"
}

test_postinstall_ssh_zero_keys_does_not_guess() {
  # Arrange
  local output
  arrange_ssh_fixture ssh-0 'identityfile ~/.ssh/does_not_exist\n' id_unguessed

  # Act
  output="$(HOME="$ssh_fake_home" PATH="$ssh_fake_bin:/usr/bin:/bin" NO_COLOR=1 \
    "$repo_root/scripts/setup-postinstall.sh" --dry-run)"

  # Assert
  [[ "$output" == *'no configured GitHub key found'* && "$output" != *'id_unguessed'* ]] || \
    fail "postinstall guessed an unconfigured SSH key"
}

test_postinstall_ssh_single_key_names_exact_path() {
  # Arrange
  local output
  arrange_ssh_fixture ssh-1 'identityfile ~/.ssh/id_gh\n' id_gh

  # Act
  output="$(HOME="$ssh_fake_home" PATH="$ssh_fake_bin:/usr/bin:/bin" NO_COLOR=1 \
    "$repo_root/scripts/setup-postinstall.sh" --dry-run)"

  # Assert
  [[ "$output" == *"ssh-add $ssh_fake_home/.ssh/id_gh"* ]] || \
    fail "postinstall did not name single configured SSH key"
}

test_postinstall_ssh_multiple_keys_does_not_guess() {
  # Arrange
  local output
  arrange_ssh_fixture ssh-2 'identityfile ~/.ssh/id_a\nidentityfile ~/.ssh/id_b\n' id_a id_b

  # Act
  output="$(HOME="$ssh_fake_home" PATH="$ssh_fake_bin:/usr/bin:/bin" NO_COLOR=1 \
    "$repo_root/scripts/setup-postinstall.sh" --dry-run)"

  # Assert
  [[ "$output" == *'multiple configured keys found'* && "$output" != *'id_a'* && "$output" != *'id_b'* ]] || \
    fail "postinstall guessed when multiple SSH keys were configured"
}

test_setup_scripts_are_dry_run_aware() {
  # Arrange
  local script
  local errors=()

  # Act
  for script in "$repo_root"/scripts/setup-*.sh; do
    if ! grep -Eq '\b(is_dry_run|run|run_sh|clone_if_missing)\b' "$script"; then
      errors+=("missing dry-run handling (is_dry_run/run/run_sh/clone_if_missing): $script")
    fi
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_docs_are_not_executable() {
  # Arrange
  local doc
  local errors=()

  # Act
  while IFS= read -r -d '' doc; do
    [[ ! -x "$doc" ]] || errors+=("doc has executable bit set: $doc")
  done < <(find "$repo_root/docs" -type f -name '*.md' -print0)

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_stow_packages_have_canonical_docs_and_no_package_readmes() {
  # Arrange
  local dir pkg
  local errors=()

  # Act
  for dir in "$repo_root"/*/; do
    pkg="$(basename "$dir")"
    case "$pkg" in
      docs|scripts|tests) continue ;;
    esac
    [[ -s "$repo_root/docs/${pkg}.md" ]] || errors+=("missing or empty docs/${pkg}.md")
    [[ ! -e "$dir/README.md" ]] || errors+=("forbidden ${pkg}/README.md")
  done

  # Assert
  ((${#errors[@]} == 0)) || fail "$(printf '%s; ' "${errors[@]}")"
}

test_readme_stays_concise_without_package_inventory() {
  # Arrange
  local readme_lines

  # Act
  readme_lines="$(wc -l < "$repo_root/README.md")"

  # Assert
  (( readme_lines <= 60 )) || \
    fail "README.md grew past 60 lines ($readme_lines); keep orientation concise without a package inventory"
}

test_markdown_links_resolve() {
  # Arrange
  local broken

  # Act
  broken="$(python3 - "$repo_root" <<'PY'
import os, re, sys

root = sys.argv[1]
targets = [os.path.join(root, p) for p in ("AGENTS.md", "README.md") if os.path.exists(os.path.join(root, p))]
for dirpath, _, filenames in os.walk(os.path.join(root, "docs")):
    for fn in filenames:
        if fn.endswith(".md"):
            targets.append(os.path.join(dirpath, fn))

for f in sorted(targets):
    text = open(f).read()
    for m in re.finditer(r"\[[^\]]+\]\(([^)]+)\)", text):
        href = m.group(1).strip()
        if href.startswith(("http://", "https://", "#", "mailto:")):
            continue
        rel = href.split("#", 1)[0]
        if not rel:
            continue
        resolved = os.path.normpath(os.path.join(os.path.dirname(f), rel))
        if not os.path.exists(resolved):
            print(f"{os.path.relpath(f, root)} -> {href}")
PY
  )"

  # Assert
  [[ -z "$broken" ]] || fail "broken markdown links: $broken"
}

tests=(
  test_registry_is_pure_bash
  test_registry_schema_and_uniqueness
  test_registry_hooks_are_wired
  test_setup_scripts_conventions
  test_setup_scripts_are_dry_run_aware
  test_setup_scripts_accept_help_and_dry_run_and_reject_unknown_flags
  test_curl_uses_silent_fail_flags
  test_postinstall_ssh_zero_keys_does_not_guess
  test_postinstall_ssh_single_key_names_exact_path
  test_postinstall_ssh_multiple_keys_does_not_guess
  test_docs_are_not_executable
  test_stow_packages_have_canonical_docs_and_no_package_readmes
  test_readme_stays_concise_without_package_inventory
  test_markdown_links_resolve
)

for t in "${tests[@]}"; do
  "$t"
done
printf 'Repo invariant tests passed (%d checks)\n' "${#tests[@]}"
