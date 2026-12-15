#!/usr/bin/env bash
set -euo pipefail

# Shared fixture: isolate the home and make apt packages appear uninstalled.
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT

mkdir -p "$test_dir/bin" "$test_dir/home"
printf '#!/bin/sh\nexit 1\n' > "$test_dir/bin/dpkg-query"
printf '#!/bin/sh\nprintf "x86_64\\n"\n' > "$test_dir/bin/uname"
chmod +x "$test_dir/bin/dpkg-query" "$test_dir/bin/uname"
export HOME="$test_dir/home" PATH="$test_dir/bin:/usr/bin:/bin" NO_COLOR=1

test_setup_scripts_are_executable() {
  # Arrange
  local script
  local non_executable=()

  # Act
  for script in "$repo_root"/scripts/setup-*.sh; do
    [[ -x "$script" ]] || non_executable+=("$script")
  done

  # Assert
  if ((${#non_executable[@]})); then
    printf 'setup script is not executable: %s\n' "${non_executable[@]}" >&2
    return 1
  fi
}

test_default_baseline() {
  # Arrange
  local output unexpected
  local baseline='sudo apt-get install -y ca-certificates curl stow zip unzip fastfetch'

  # Act
  output="$(WSL_DISTRO_NAME=test "$repo_root/bootstrap.sh" --dry-run)"

  # Assert
  [[ "$output" == *"$baseline"* ]] || { printf 'missing baseline\n' >&2; return 1; }
  for unexpected in 'npiperelay' '1password' 'network-manager' 'net-tools' 'stow -nv' '==> WSL' '==> micro plugins' 'openssh-server' '==> SSH server' 'ufw' 'Configure UFW' 'caddy' '==> Linux laptop' '==> Docker Engine'; do
    [[ "$output" != *"$unexpected"* ]] || { printf 'unexpected: %s\n' "$unexpected" >&2; return 1; }
  done
}

test_docker_opt_in() {
  local output
  output="$("$repo_root/bootstrap.sh" --dry-run -p docker)"
  [[ "$output" == *'Docker Debian trixie amd64 repository'* &&
     "$output" == *'docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin'* &&
     "$output" == *'sudo systemctl enable --now docker containerd'* &&
     "$output" != *'sudo docker run --rm hello-world'* &&
     "$output" == *'sudo docker compose version'* && "$output" == *'sudo usermod -aG docker'* ]] || {
    printf 'Docker installation plan is incomplete\n' >&2; return 1;
  }
}

test_wsl_opt_in() {
  # Arrange
  local output

  # Act
  output="$(WSL_DISTRO_NAME=test "$repo_root/bootstrap.sh" --dry-run -p wsl)"

  # Assert
  [[ "$output" == *'==> WSL'* && "$output" == *'/etc/wsl.conf'* && "$output" != *npiperelay* ]] || {
    printf 'WSL setup did not match the selected package\n' >&2; return 1;
  }
}

test_ssh_server_opt_in() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p ssh-server)"

  # Assert
  [[ "$output" == *openssh-server* && "$output" == *'==> SSH server socket forwarding'* &&
     "$output" == *'StreamLocalBindUnlink yes'* && "$output" == *'StreamLocalBindMask 0177'* &&
     "$output" == *'sudo /usr/sbin/sshd -t'* && "$output" != *'stow -nv'* ]] || {
    printf 'SSH server install or configuration hook missing\n' >&2; return 1;
  }
}

test_ufw_opt_in() {
  local output
  output="$("$repo_root/bootstrap.sh" --dry-run -p ufw)"
  [[ "$output" == *'sudo apt-get install -y ufw '* &&
     "$output" == *'Bootstrap complete'*'Configure UFW for this host manually'* &&
     "$output" != *'sudo ufw '* ]] || {
    printf 'UFW should install and print guidance without running firewall commands\n' >&2; return 1;
  }
}

test_caddy_opt_in() {
  local output
  output="$("$repo_root/bootstrap.sh" --dry-run -p caddy)"
  [[ "$output" == *'sudo apt-get install -y caddy '* && "$output" != *'stow -nv'* ]] || {
    printf 'Caddy should install from apt without deploying configuration\n' >&2; return 1;
  }
}

test_linux_laptop_opt_in() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p linux-laptop)"

  # Assert
  [[ "$output" == *'==> Linux laptop server power policy'* &&
     "$output" == *'HandleLidSwitch=ignore'* && "$output" == *'IdleAction=ignore'* &&
     "$output" == *'sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target'* &&
     "$output" != *'stow -nv'* ]] || {
    printf 'Linux laptop configuration hook missing\n' >&2; return 1;
  }
}

test_1password_dependencies() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p 1password)"

  # Assert
  [[ "$output" == *socat* && "$output" == *unzip* && "$output" == *npiperelay.exe* && "$output" == *'stow -nv 1password'* && "$output" != *'==> WSL'* ]] || {
    printf '1Password dependencies did not match the selected package\n' >&2; return 1;
  }
}

test_transitive_dependencies() {
  # Arrange
  local output expected
  local expected_items=('ca-certificates curl stow' 'git patch' 'xclip build-essential ripgrep'
    'fastfetch' 'stow -nv tmux' 'stow -nv fzf' 'stow -nv local-bin'
    'stow -nv nvim' 'stow -nv treemux' 'stow -nv --no-folding tmux-cpu-mem-monitor' 'uv venv')

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p treemux -p tmux-cpu-mem-monitor)"

  # Assert
  for expected in "${expected_items[@]}"; do
    [[ "$output" == *"$expected"* ]] || { printf 'missing: %s\n' "$expected" >&2; return 1; }
  done
}

test_zip_dependencies() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p npiperelay)"

  # Assert
  [[ "$output" == *unzip* && "$output" != *build-essential* ]] || {
    printf 'ZIP dependencies did not match the selected package\n' >&2; return 1;
  }
}

test_core_baseline() {
  # Arrange
  local output
  local baseline='sudo apt-get install -y ca-certificates curl stow zip unzip fastfetch'

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p core)"

  # Assert
  [[ "$output" == *"$baseline"* && "$output" != *universal-ctags* ]] || {
    printf 'core did not match the baseline\n' >&2; return 1;
  }
}

test_btop_package() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p btop)"

  # Assert
  [[ "$output" == *'apt-get install -y btop'* && "$output" == *'stow -nv btop'* ]] || {
    printf 'btop package did not install and stow its configuration\n' >&2; return 1;
  }
}

test_rsync_package() {
  local output
  output="$("$repo_root/bootstrap.sh" --dry-run -p rsync)"
  [[ "$output" == *'sudo apt-get install -y rsync '* && "$output" != *'stow -nv'* ]] || {
    printf 'rsync package did not install from apt without deploying configuration\n' >&2; return 1;
  }
}

test_wifi_package() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p wifi)"

  # Assert
  [[ "$output" == *'sudo apt-get install -y network-manager net-tools wpasupplicant wireless-regdb ca-certificates curl stow zip unzip fastfetch'* && "$output" != *'stow -nv'* ]] || {
    printf 'Wi-Fi package did not include its networking tools and backend dependencies\n' >&2; return 1;
  }
}

test_reinstall_selected_package() {
  # Arrange
  local output
  mkdir -p "$test_dir/installed"
  printf '#!/bin/sh\nprintf "install ok installed\\n"\n' > "$test_dir/installed/dpkg-query"
  chmod +x "$test_dir/installed/dpkg-query"

  # Act
  output="$(PATH="$test_dir/installed:$PATH" "$repo_root/bootstrap.sh" --dry-run --reinstall -p jq)"

  # Assert
  [[ "$output" == *'sudo apt-get install -y --reinstall jq'* && "$output" != *'--reinstall jq ca-certificates'* && "$output" == *'ca-certificates already installed'* ]] || {
    printf 'reinstall did not target only jq\n' >&2; return 1;
  }
}

test_reinstall_requires_package() {
  # Arrange
  local output result option dry_run

  for option in --reinstall -r; do
    for dry_run in '' --dry-run; do
      result=0

      # Act
      output="$("$repo_root/bootstrap.sh" $dry_run "$option" 2>&1)" || result=$?

      # Assert
      [[ "$result" != 0 && "$output" == *'--reinstall requires at least one --package'* && "$output" != *'==> apt packages'* ]] || {
        printf 'missing package accepted for %s %s\n' "$option" "$dry_run" >&2; return 1;
      }
    done
  done
}

test_reinstall_short_option() {
  # Arrange
  local output

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -r -p jq -p yq)"

  # Assert
  [[ "$output" == *'sudo apt-get install -y --reinstall jq yq'* && "$output" == *'sudo apt-get install -y ca-certificates curl stow zip unzip fastfetch'* ]] || {
    printf 'short option did not target both packages\n' >&2; return 1;
  }
}

test_reinstall_skips_installed_dependency_tools() {
  # Arrange
  local output tool
  mkdir -p "$test_dir/installed-tools"
  for tool in nvim uv fzf; do
    printf '#!/bin/sh\nexit 0\n' > "$test_dir/installed-tools/$tool"
    chmod +x "$test_dir/installed-tools/$tool"
  done

  # Act
  output="$(PATH="$test_dir/installed-tools:$PATH" "$repo_root/bootstrap.sh" --dry-run -r -p treemux)"

  # Assert
  [[ "$output" == *'nvim already installed'* && "$output" == *'uv already installed'* && "$output" == *'fzf already installed'* ]] || {
    printf 'reinstall unexpectedly forced a dependency tool\n' >&2; return 1;
  }
}

test_reinstall_github_alias() {
  # Arrange
  local output
  mkdir -p "$test_dir/installed-tools"
  printf '#!/bin/sh\nexit 0\n' > "$test_dir/installed-tools/nvim"
  chmod +x "$test_dir/installed-tools/nvim"

  # Act
  output="$(PATH="$test_dir/installed-tools:$PATH" "$repo_root/bootstrap.sh" --dry-run -r -p neovim)"

  # Assert
  [[ "$output" == *'github.com/neovim/neovim/releases/latest/download/'* ]] || {
    printf 'reinstall did not force the aliased GitHub package\n' >&2; return 1;
  }
}

test_pi_bootstrap_skips_installed_cli_and_extensions() {
  # Arrange
  local output
  mkdir -p "$test_dir/pi-bin" "$HOME/.pi/agent/npm"
  printf '#!/bin/sh\nexit 0\n' > "$test_dir/pi-bin/pi"
  printf '#!/bin/sh\ncase "$1" in ls) exit 0;; *) exit 1;; esac\n' > "$test_dir/pi-bin/npm"
  chmod +x "$test_dir/pi-bin/pi" "$test_dir/pi-bin/npm"

  # Act
  output="$(PATH="$test_dir/pi-bin:$PATH" "$repo_root/bootstrap.sh" --dry-run -p pi)"

  # Assert
  [[ "$output" == *'pi CLI already installed'* &&
     "$output" == *'managed extension packages already installed'* &&
     "$output" != *'https://pi.dev/install.sh'* &&
     "$output" != *'npm install --prefix'* ]] || {
    printf 'Pi bootstrap did not skip satisfied installs\n' >&2; return 1;
  }
}

test_pi_reinstall_forces_cli_and_extensions() {
  # Arrange
  local output
  mkdir -p "$test_dir/pi-bin" "$HOME/.pi/agent/npm"
  printf '#!/bin/sh\nexit 0\n' > "$test_dir/pi-bin/pi"
  printf '#!/bin/sh\nexit 0\n' > "$test_dir/pi-bin/npm"
  chmod +x "$test_dir/pi-bin/pi" "$test_dir/pi-bin/npm"

  # Act
  output="$(PATH="$test_dir/pi-bin:$PATH" "$repo_root/bootstrap.sh" --dry-run --reinstall -p pi)"

  # Assert
  [[ "$output" == *'curl -fsSL https://pi.dev/install.sh | sh'* &&
     "$output" == *'npm install --prefix'* ]] || {
    printf 'Pi reinstall did not force the CLI and extension setup\n' >&2; return 1;
  }
}

test_removed_prerequisite_id() {
  # Arrange
  local output result=0

  # Act
  output="$("$repo_root/bootstrap.sh" --dry-run -p bootstrap-prerequisites 2>&1)" || result=$?

  # Assert
  [[ "$result" != 0 && "$output" == *'unknown bootstrap package: bootstrap-prerequisites'* ]] || {
    printf 'removed prerequisite ID was not rejected\n' >&2; return 1;
  }
}

test_bash_autosuggestions() {
  local output
  output="$("$repo_root/bootstrap.sh" --dry-run -p bash-autosuggestions)"
  [[ "$output" == *bash-builtins* && "$output" == *libreadline-dev* &&
     "$output" == *'github.com/wallentx/bash-autosuggestions.git'* &&
     "$output" == *'BASHRC_UPDATE=no'* && "$output" == *'stow -nv bash'* ]] || {
    printf 'Bash autosuggestions installation plan is incomplete\n' >&2; return 1;
  }
}

test_bash_autosuggestions
test_setup_scripts_are_executable
test_default_baseline
test_docker_opt_in
test_wsl_opt_in
test_ssh_server_opt_in
test_ufw_opt_in
test_caddy_opt_in
test_linux_laptop_opt_in
test_1password_dependencies
test_transitive_dependencies
test_zip_dependencies
test_core_baseline
test_btop_package
test_rsync_package
test_wifi_package
test_reinstall_selected_package
test_reinstall_requires_package
test_reinstall_short_option
test_reinstall_skips_installed_dependency_tools
test_reinstall_github_alias
test_pi_bootstrap_skips_installed_cli_and_extensions
test_pi_reinstall_forces_cli_and_extensions
test_removed_prerequisite_id
