#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${script_dir}/lib.sh"

enable_error_trap

usage() {
  cat <<'EOF'
Usage: scripts/setup-tools.sh [options]

Options:
  -n, --dry-run          Print planned commands without changing files
  -h, --help             Show this help message
EOF
}

for arg in "$@"; do
  case "$arg" in
    -n|--dry-run)
      DRY_RUN=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'setup-tools: unknown argument: %s\n' "$arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done
export DRY_RUN

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

apt_package_installed() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

# Materialize selected units from the registry; installation logic remains below.
APT_PACKAGES=()
GITHUB_INSTALLS=()
SNAP_PACKAGES=()
INSTALLER_TOOLS=()
REINSTALL_APT_PACKAGES=()
REINSTALL_COMMANDS=()
while read -r registry_id; do
  registry_load_unit "$registry_id"
  case " ${BOOTSTRAP_REINSTALL_PACKAGES:-} " in
    *" $registry_id "*)
      if [[ "$REGISTRY_INSTALL_METHOD" == apt ]]; then
        REINSTALL_APT_PACKAGES+=("${REGISTRY_INSTALL_NAMES[@]}")
      else
        REINSTALL_COMMANDS+=("${REGISTRY_COMMAND:-${REGISTRY_INSTALL_NAMES[0]-}}")
      fi
      [[ "$registry_id" == fd || "$registry_id" == fzf ]] && REINSTALL_COMMANDS+=("$registry_id")
      ;;
  esac
  case "$REGISTRY_INSTALL_METHOD" in
    apt)
      APT_PACKAGES+=("${REGISTRY_INSTALL_NAMES[@]}")
      ;;
    github)
      GITHUB_INSTALLS+=("$REGISTRY_COMMAND|$REGISTRY_DOWNLOAD_METHOD|$REGISTRY_URL|$REGISTRY_DOWNLOAD_DETAIL")
      ;;
    snap)
      SNAP_PACKAGES+=("${REGISTRY_INSTALL_NAMES[0]}|${REGISTRY_INSTALL_ARGS[*]-}")
      ;;
    installer)
      INSTALLER_TOOLS+=("$REGISTRY_COMMAND|$REGISTRY_URL|$REGISTRY_INSTALL_DESTINATION|$REGISTRY_INSTALL_SHELL|${REGISTRY_INSTALL_ARGS[*]-}")
      ;;
  esac
  APT_PACKAGES+=("${REGISTRY_APT_DEPENDENCIES[@]-}")
done < <(registry_selected_ids)
unique_apt_packages=()
while IFS= read -r pkg; do
  [[ -n "$pkg" ]] && unique_apt_packages+=("$pkg")
done < <(printf '%s\n' "${APT_PACKAGES[@]-}" | awk 'NF && !seen[$0]++')
APT_PACKAGES=("${unique_apt_packages[@]-}")

should_reinstall_tools() {
  local item
  for item in "${REINSTALL_COMMANDS[@]-}"; do
    [[ -n "$item" && "$item" == "$1" ]] && return 0
  done
  return 1
}

## [github release versions]
# Update the version variable here when upgrading a tool.
# nvim uses the /latest/ GitHub redirect and does not need a pinned version.
RG_VERSION="14.1.1"
PANDOC_VERSION="3.10"
KEYCHAIN_VERSION="3.0.0_beta1"

## [github release installs]
# Each entry is a pipe-delimited string:  "cmd|method|url"  or  "cmd|method|url|extra"
#
#   cmd    — the binary name (used for the idempotency check and symlink target)
#   method — one of: deb | tarball | bin | zipbin | latest-bin | latest-deb | direct
#   url    — direct download URL for the release artifact
#   extra  — method-specific detail (see below)
#
# Methods:
#   deb     Installs a .deb via sudo dpkg -i.
#           Skipped when: command -v <cmd> succeeds.
#           extra: not used.
#
#   tarball Extracts a .tar.gz to ~/.local/opt/<extra>/ then symlinks
#           ~/.local/bin/<cmd> → ~/.local/opt/<extra>/bin/<cmd>.
#           Skipped when: ~/.local/opt/<extra> already exists.
#           extra: the top-level directory name inside the tarball
#                  (e.g. nvim-linux-x86_64).
#
#   bin     Extracts a single binary from a .tar.gz directly into
#           ~/.local/bin/<cmd> and marks it executable.
#           Skipped when: ~/.local/bin/<cmd> already exists.
#           extra: path to the binary inside the tarball
#                  (e.g. pandoc-3.10/bin/pandoc).
#
#   zipbin  Extracts a single binary from a .zip directly into
#           ~/.local/bin/<cmd> and marks it executable.
#           Skipped when: ~/.local/bin/<cmd> already exists.
#           extra: path to the binary inside the zip archive
#                  (e.g. npiperelay.exe).
#
#   direct  Downloads a single file directly to ~/.local/bin/<cmd> and marks it
#           executable. Use for single-file releases (.pyz, prebuilt scripts, etc).
#           Skipped when: command -v <cmd> succeeds.
#           extra: not used.
#
#   latest-bin Downloads the latest GitHub release asset for a platform-specific
#              binary and extracts it to ~/.local/bin/<cmd>.
#              extra: asset name prefix (the architecture suffix is appended).
#
#   latest-deb Downloads and installs the latest GitHub release .deb matching the
#              host architecture. The package is checked with dpkg-query rather
#              than command -v because a Stow-managed wrapper may shadow its binary.
#

## [install]

log "apt packages"
apt_targets=()
apt_reinstall_targets=()
for pkg in "${APT_PACKAGES[@]-}"; do
  [[ -n "$pkg" ]] || continue
  if [[ " ${REINSTALL_APT_PACKAGES[*]-} " == *" $pkg "* ]]; then
    apt_reinstall_targets+=("$pkg")
  elif ! apt_package_installed "$pkg"; then
    apt_targets+=("$pkg")
  else
    status skip "$pkg already installed"
  fi
done

if ((${#apt_targets[@]} || ${#apt_reinstall_targets[@]})); then
  run sudo apt-get update
  if ((${#apt_targets[@]})); then
    run sudo apt-get install -y "${apt_targets[@]}"
  fi
  if ((${#apt_reinstall_targets[@]})); then
    run sudo apt-get install -y --reinstall "${apt_reinstall_targets[@]}"
  fi
fi

if registry_hook_selected setup-tools:docker; then
  log "Docker Engine"
  if ! is_dry_run; then
    . /etc/os-release
    [[ ${ID:-} == debian && ${VERSION_CODENAME:-} == trixie && $(dpkg --print-architecture) == amd64 ]] ||
      die "Docker setup requires Debian trixie on amd64"
  fi
  registry_load_unit docker
  docker_packages=("${REGISTRY_INSTALL_NAMES[@]}")
  run sudo install -m 0755 -d /etc/apt/keyrings
  if is_dry_run; then
    status plan 'download Docker signing key and install /etc/apt/keyrings/docker.asc'
    status plan 'write Docker Debian trixie amd64 repository to /etc/apt/sources.list.d/docker.sources'
  else
    make_temp_dir setup-docker docker_tmp
    curl -fsSL https://download.docker.com/linux/debian/gpg -o "$docker_tmp/docker.asc"
    run sudo install -m 0644 "$docker_tmp/docker.asc" /etc/apt/keyrings/docker.asc
    cat > "$docker_tmp/docker.sources" <<'EOF'
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    run sudo install -m 0644 "$docker_tmp/docker.sources" /etc/apt/sources.list.d/docker.sources
  fi
  run sudo apt-get update
  if [[ " ${BOOTSTRAP_REINSTALL_PACKAGES:-} " == *' docker '* ]]; then
    run sudo apt-get install -y --reinstall "${docker_packages[@]}"
  else
    run sudo apt-get install -y "${docker_packages[@]}"
  fi
  run sudo systemctl enable --now docker containerd
  run sudo systemctl status docker --no-pager
  run sudo docker compose version
  docker_user="$(id -un)"
  run sudo usermod -aG docker "$docker_user"
  status skip 'Reconnect to apply docker group membership, then run docker run --rm hello-world. The docker group grants root-level access.'
fi

log "github release installs"
if ((${#GITHUB_INSTALLS[@]})); then
  run mkdir -p "$HOME/.local/bin" "$HOME/.local/opt"
fi

for entry in "${GITHUB_INSTALLS[@]-}"; do
  [[ -n "$entry" ]] || continue
  IFS='|' read -r cmd method url extra <<< "$entry"
  file="$(basename "$url")"

  case "$method" in
    deb)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        if is_dry_run; then
          status get "$url"
          status plan "sudo dpkg -i $file"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          curl -fsSL -o "$tmp_dir/$file" "$url"
          sudo dpkg -i "$tmp_dir/$file"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;

    tarball)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        if is_dry_run; then
          status get "$url"
          status unpack "~/.local/opt/$extra"
          status link "~/.local/bin/$cmd -> ~/.local/opt/$extra/bin/$cmd"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          curl -fsSL -o "$tmp_dir/$file" "$url"
          if should_reinstall_tools "$cmd" && [ -e "$HOME/.local/opt/$extra" ]; then
            run rm -rf "$HOME/.local/opt/$extra"
          fi
          tar -C "$HOME/.local/opt" -xzf "$tmp_dir/$file"
          status link "$HOME/.local/bin/$cmd -> $HOME/.local/opt/$extra/bin/$cmd"
          ln -sf "$HOME/.local/opt/$extra/bin/$cmd" "$HOME/.local/bin/$cmd"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;

    bin)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        depth="$(echo "$extra" | tr -cd '/' | wc -c)"
        if is_dry_run; then
          status get "$url"
          status unpack "~/.local/bin/$cmd"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          curl -fsSL -o "$tmp_dir/$file" "$url"
          tar -C "$HOME/.local/bin" --strip-components="$depth" -xzf "$tmp_dir/$file" "$extra"
          chmod +x "$HOME/.local/bin/$cmd"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;

    zipbin)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        if is_dry_run; then
          status get "$url"
          status unpack "~/.local/bin/$cmd"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          curl -fsSL -o "$tmp_dir/$file" "$url"
          member="$(unzip -Z1 "$tmp_dir/$file" | awk -v wanted="$extra" '$0 == wanted || $0 ~ ("/" wanted "$") { print; exit }')"
          if [ -z "$member" ]; then
            die "could not find $extra in $url"
          fi
          unzip -p "$tmp_dir/$file" "$member" > "$HOME/.local/bin/$cmd"
          chmod +x "$HOME/.local/bin/$cmd"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;

    latest-bin)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        if is_dry_run; then
          status get "$url"
          status unpack "~/.local/bin/$cmd"
        else
          case "$(uname -m)" in
            x86_64) lazygit_arch=x86_64 ;;
            aarch64) lazygit_arch=arm64 ;;
            *) die "unsupported architecture for lazygit: $(uname -m)" ;;
          esac
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          lazygit_version="$(curl -fsSL "$url" | grep -Po '"tag_name": *"v\K[^"]*')"
          require_nonempty_arg "lazygit version" "$lazygit_version"
          lazygit_url="https://github.com/jesseduffield/lazygit/releases/download/v${lazygit_version}/${extra}_${lazygit_version}_Linux_${lazygit_arch}.tar.gz"
          curl -fsSL -o "$tmp_dir/${cmd}.tar.gz" "$lazygit_url"
          tar -C "$HOME/.local/bin" -xzf "$tmp_dir/${cmd}.tar.gz" "$cmd"
          chmod +x "$HOME/.local/bin/$cmd"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;

    latest-deb)
      if should_reinstall_tools "$cmd" || ! apt_package_installed difftastic; then
        sublog "$cmd"
        case "$(uname -m)" in
          x86_64) difftastic_arch=amd64 ;;
          aarch64) difftastic_arch=arm64 ;;
          *) die "unsupported architecture for difftastic: $(uname -m)" ;;
        esac
        if is_dry_run; then
          status get "$url"
          status plan "download latest difftastic .deb for $difftastic_arch and install with sudo dpkg -i"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          mapfile -t difftastic_assets < <(
            curl -fsSL "$url" \
              | grep -Eo "\"browser_download_url\": *\"[^\"]*difftastic_[^\"]*_${difftastic_arch}\\.deb\"" \
              | sed -E 's/^"browser_download_url": *"([^"]*)".*/\1/'
          )
          if (("${#difftastic_assets[@]}" != 1)); then
            die "expected one difftastic .deb asset for $difftastic_arch in latest release, found ${#difftastic_assets[@]}"
          fi
          curl -fsSL -o "$tmp_dir/difftastic.deb" "${difftastic_assets[0]}"
          status run "sudo dpkg -i $tmp_dir/difftastic.deb"
          sudo dpkg -i "$tmp_dir/difftastic.deb"
        fi
      else
        status skip "difftastic package already installed"
      fi
      ;;

    direct)
      if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
        sublog "$cmd"
        if is_dry_run; then
          status get "$url"
          status install "~/.local/bin/$cmd"
        else
          make_temp_dir "setup-tools-${cmd}" tmp_dir
          status get "$url"
          curl -fsSL -o "$tmp_dir/$file" "$url"
          mv "$tmp_dir/$file" "$HOME/.local/bin/$cmd"
          chmod +x "$HOME/.local/bin/$cmd"
        fi
      else
        status skip "$cmd already installed"
      fi
      ;;
  esac
done

## [snap packages]
# Add package entries here. snap handles install and updates.
# Format: "pkg" or "pkg|flags"
# Skipped when: snap list <pkg> already succeeds.

log "snap packages"
for entry in "${SNAP_PACKAGES[@]-}"; do
  [[ -n "$entry" ]] || continue
  IFS='|' read -r pkg flags <<< "$entry"
  if should_reinstall_tools "$pkg" || ! snap list "$pkg" >/dev/null 2>&1; then
    sublog "$pkg"
    snap_args=("$pkg")
    if [ -n "${flags:-}" ]; then
      read -r -a snap_flags <<< "$flags"
      snap_args+=("${snap_flags[@]}")
    fi
    if should_reinstall_tools "$pkg" && snap list "$pkg" >/dev/null 2>&1; then
      install_cmd="$(command_string sudo snap refresh "$pkg")"
      snap_command=(sudo snap refresh "$pkg")
    else
      install_cmd="$(command_string sudo snap install "${snap_args[@]}")"
      snap_command=(sudo snap install "${snap_args[@]}")
    fi
    if is_dry_run; then
      status plan "$install_cmd"
    else
      status run "$install_cmd"
      "${snap_command[@]}"
    fi
  else
    status skip "$pkg already installed"
  fi
done

## [installer scripts]
# Tools installed via their own installer scripts.
#
#   "cmd|url"                    — installer runs with sh and adds cmd to PATH
#   "cmd|url|dest"               — installer runs with bash, drops the binary in CWD,
#                                  and moves it to dest (e.g. getmic.ro)
#   "cmd|url||shell"             — installer runs with the named shell and adds cmd
#                                  to PATH
#   "cmd|url||shell|shell_args"  — installer runs with the named shell and args
#
# Skipped when: command -v <cmd> succeeds.

log "installer scripts"
for entry in "${INSTALLER_TOOLS[@]-}"; do
  [[ -n "$entry" ]] || continue
  IFS='|' read -r cmd url dest shell shell_args <<< "$entry"
  shell="${shell:-sh}"
  if ! bootstrap_package_selected "$cmd"; then
    continue
  fi
  if should_reinstall_tools "$cmd" || ! command_exists "$cmd"; then
    sublog "$cmd"
    if [ -n "${dest:-}" ]; then
      if is_dry_run; then
        status plan "(cd \"\$(mktemp -d)\" && curl -fsSL $url | bash && sudo mv $cmd $dest)"
      else
        make_temp_dir "setup-tools-${cmd}" tmp_dir
        status run "(cd $(printf '%q' "$tmp_dir") && curl -fsSL $url | bash && sudo mv $cmd $dest)"
        (cd "$tmp_dir" && curl -fsSL "$url" | bash && sudo mv "$cmd" "$dest")
      fi
    else
      if [ -n "${shell_args:-}" ]; then
        run_sh "curl -fsSL $url | $shell $shell_args"
      else
        run_sh "curl -sSfL $url | $shell"
      fi
    fi
  else
    status skip "$cmd already installed"
  fi
done

## [bash-autosuggestions]
if registry_hook_selected setup-tools:bash-autosuggestions; then
  if should_reinstall_tools bash-autosuggestions || [ ! -f "$HOME/.local/lib/bash-autosuggestions/bash-autosuggestions.so" ]; then
    make_temp_dir setup-bash-autosuggestions tmp_dir
    run git clone https://github.com/wallentx/bash-autosuggestions.git "$tmp_dir/source"
    run git -C "$tmp_dir/source" checkout d663277e5cb37259f49f69fa7455cc21946f4d39
    run make -C "$tmp_dir/source" install "PREFIX=$HOME/.local" BASHRC_UPDATE=no
  else
    status skip "bash-autosuggestions already installed"
  fi
fi

## [fzf]
# Installed via git clone + bundled install script (not a pipe-to-sh installer).
if registry_hook_selected setup-tools:fzf; then
  if should_reinstall_tools fzf; then
    if [ -d "$HOME/.fzf/.git" ]; then
      run git -C "$HOME/.fzf" pull --ff-only
    else
      clone_if_missing "$HOME/.fzf" --depth 1 https://github.com/junegunn/fzf.git
    fi
    run_sh "$HOME/.fzf/install --all --no-update-rc"
  elif command_exists fzf; then
    status skip "fzf already installed"
  else
    clone_if_missing "$HOME/.fzf" --depth 1 https://github.com/junegunn/fzf.git
    if [ ! -f "$HOME/.fzf.bash" ]; then
      run_sh "$HOME/.fzf/install --all --no-update-rc"
    fi
  fi
fi

## [fd]
# Post-install setup: symlink fd to fdfind and generate bash completions.
if registry_hook_selected setup-tools:fd; then
  if command_exists fdfind; then
    sublog "fd"
    run mkdir -p "$HOME/.local/bin"
    # Create symlink
    if [ ! -L "$HOME/.local/bin/fd" ] || [ "$(readlink "$HOME/.local/bin/fd")" != "/usr/bin/fdfind" ]; then
      if is_dry_run; then
        status plan "ln -sf /usr/bin/fdfind ~/.local/bin/fd"
      else
        run ln -sf /usr/bin/fdfind "$HOME/.local/bin/fd"
      fi
    else
      status skip "fd symlink already set up"
    fi

    # Generate bash completions
    completions_dir="$HOME/.local/share/bash-completion/completions"
    if [ ! -f "$completions_dir/fd" ] || should_reinstall_tools fd; then
      if is_dry_run; then
        status plan "mkdir -p $completions_dir && fdfind --gen-completions bash > $completions_dir/fd"
      else
        run mkdir -p "$completions_dir"
        status run "fdfind --gen-completions bash > $completions_dir/fd"
        fdfind --gen-completions bash > "$completions_dir/fd"
      fi
    else
      status skip "fd completions already installed"
    fi
  else
    status skip "fd (fdfind) not installed"
  fi
fi
