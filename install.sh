#!/usr/bin/env bash
set -euo pipefail
APP=opencode
REPO=${OPENCODE_REPO:-badman99dev/Opencode}
ASSET=opencode-linux-x64.tar.gz

MUTED='\033[0;2m'
RED='\033[0;31m'
ORANGE='\033[38;5;214m'
NC='\033[0m' # No Color

usage() {
    cat <<EOF
OpenCode Installer

Usage: install.sh [options]

Options:
    -h, --help              Display this help message
    -v, --version <version> Install a specific version (e.g. 2.3.2)
    -b, --binary <path>     Install from a local binary instead of downloading
        --no-modify-path    Don't modify shell config files (.zshrc, .bashrc, etc.)

Examples:
    curl -fsSL https://raw.githubusercontent.com/badman99/Html-code/main/install.sh | bash
    curl -fsSL https://raw.githubusercontent.com/badman99/Html-code/main/install.sh | bash -s -- --version 2.3.2
    ./install --binary /path/to/opencode
EOF
}

requested_version=${VERSION:-}
no_modify_path=false
binary_path=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        -v|--version)
            if [[ -n "${2:-}" ]]; then
                requested_version="$2"
                shift 2
            else
                echo -e "${RED}Error: --version requires a version argument${NC}"
                exit 1
            fi
            ;;
        -b|--binary)
            if [[ -n "${2:-}" ]]; then
                binary_path="$2"
                shift 2
            else
                echo -e "${RED}Error: --binary requires a path argument${NC}"
                exit 1
            fi
            ;;
        --no-modify-path)
            no_modify_path=true
            shift
            ;;
        *)
            echo -e "${ORANGE}Warning: Unknown option '$1'${NC}" >&2
            shift
            ;;
    esac
done

INSTALL_DIR=$HOME/.opencode/bin
mkdir -p "$INSTALL_DIR"

print_message() {
    local level=$1
    local message=$2
    local color=""

    case $level in
        info) color="${NC}" ;;
        warning) color="${ORANGE}" ;;
        error) color="${RED}" ;;
    esac

    echo -e "${color}${message}${NC}"
}

# If --binary is provided, skip all download/detection logic
if [ -n "$binary_path" ]; then
    if [ ! -f "$binary_path" ]; then
        print_message error "Error: Binary not found at ${binary_path}"
        exit 1
    fi
    specific_version="local"
else
    raw_os=$(uname -s)
    os=$(echo "$raw_os" | tr '[:upper:]' '[:lower:]')
    case "$raw_os" in
      Darwin*) os="darwin" ;;
      Linux*) os="linux" ;;
    esac

    arch=$(uname -m)
    if [[ "$arch" == "aarch64" ]]; then
      arch="arm64"
    fi
    if [[ "$arch" == "x86_64" ]]; then
      arch="x64"
    fi

    # Only linux-x64 release assets are published by this repo
    if [ "$os" != "linux" ] || [ "$arch" != "x64" ]; then
        print_message error "Error: prebuilt releases are available for linux-x64 only (detected ${os}/${arch})"
        print_message info "Build from source or use --binary with a locally built opencode binary."
        exit 1
    fi

    if [ -f /etc/alpine-release ]; then
        print_message error "Error: this release is built against glibc and will not run on musl (Alpine)"
        exit 1
    fi
    if command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | grep -qi musl; then
        print_message error "Error: this release is built against glibc and will not run on musl"
        exit 1
    fi

    if ! grep -qwi avx2 /proc/cpuinfo 2>/dev/null; then
        print_message warning "Warning: this CPU has no AVX2; the x64 build may not run"
    fi

    if ! command -v tar >/dev/null 2>&1; then
        print_message error "Error: 'tar' is required but not installed."
        exit 1
    fi
    if ! command -v curl >/dev/null 2>&1; then
        print_message error "Error: 'curl' is required but not installed."
        exit 1
    fi

    if [ -z "$requested_version" ]; then
        api="https://api.github.com/repos/${REPO}/releases/latest"
        auth_header=()
        if [ -n "${GITHUB_TOKEN:-}" ]; then
            auth_header=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
        elif [ -n "${GH_TOKEN:-}" ]; then
            auth_header=(-H "Authorization: Bearer ${GH_TOKEN}")
        fi

        json=$(curl -fsSL --retry 3 --retry-delay 2 "${auth_header[@]}" "$api" || true)
        specific_version=$(printf '%s' "$json" \
            | grep -m1 '"tag_name"' \
            | sed -E 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v?([^"]+)".*/\1/' || true)

        if [ -z "$specific_version" ]; then
            print_message error "Failed to fetch the latest version from ${REPO}"
            print_message info "Set VERSION or pass --version <version>, and export GITHUB_TOKEN if you are rate limited."
            exit 1
        fi
    else
        specific_version="${requested_version#v}"
    fi

    url="https://github.com/${REPO}/releases/download/v${specific_version}/${ASSET}"
    http_status=$(curl -sIL -o /dev/null -w "%{http_code}" "$url" || true)
    if [ "$http_status" = "404" ]; then
        print_message error "Error: release v${specific_version} has no ${ASSET}"
        print_message info "Available releases: https://github.com/${REPO}/releases"
        exit 1
    fi
    if [ "$http_status" != "200" ]; then
        print_message error "Failed to reach release asset (HTTP ${http_status})"
        exit 1
    fi
fi

check_version() {
    if command -v "$APP" >/dev/null 2>&1; then
        installed_version=$("$APP" --version 2>/dev/null | awk '{print $NF}' || echo "")
        installed_version="${installed_version#v}"
        print_message info "${MUTED}Installed version: ${NC}${installed_version}"
    fi
}

download_and_install() {
    print_message info "\n${MUTED}Installing ${NC}opencode ${MUTED}version: ${NC}$specific_version"
    local tmp_dir="${TMPDIR:-/tmp}/opencode_install_$$"
    mkdir -p "$tmp_dir"

    if [ -t 2 ]; then
        curl -fL --retry 3 --retry-delay 2 -# -o "$tmp_dir/$ASSET" "$url"
    else
        curl -fsSL --retry 3 --retry-delay 2 -o "$tmp_dir/$ASSET" "$url"
    fi

    tar -xzf "$tmp_dir/$ASSET" -C "$tmp_dir"

    local src
    src=$(find "$tmp_dir" -type f -name "$APP" | head -n 1)
    if [ -z "$src" ]; then
        print_message error "Error: opencode binary not found in archive"
        ls -la "$tmp_dir"
        rm -rf "$tmp_dir"
        exit 1
    fi

    install -m 755 "$src" "${INSTALL_DIR}/${APP}"
    rm -rf "$tmp_dir"

    if ! "${INSTALL_DIR}/${APP}" --version >/dev/null 2>&1; then
        print_message warning "Warning: installed binary could not run (--version failed). Check libc/CPU compatibility."
    fi
}

install_from_binary() {
    print_message info "\n${MUTED}Installing ${NC}opencode ${MUTED}from: ${NC}$binary_path"
    install -m 755 "$binary_path" "${INSTALL_DIR}/${APP}"
}

if [ -n "$binary_path" ]; then
    install_from_binary
else
    check_version
    download_and_install
fi

add_to_path() {
    local config_file=$1
    local command=$2

    if grep -Fxq "$command" "$config_file"; then
        print_message info "Command already exists in $config_file, skipping write."
    elif [[ -w $config_file ]]; then
        echo -e "\n# opencode" >> "$config_file"
        echo "$command" >> "$config_file"
        print_message info "${MUTED}Successfully added ${NC}opencode ${MUTED}to \$PATH in ${NC}$config_file"
    else
        print_message warning "Manually add the directory to $config_file (or similar):"
        print_message info "  $command"
    fi
}

XDG_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}

current_shell=$(basename "${SHELL:-sh}")
case $current_shell in
    fish)
        config_files="$HOME/.config/fish/config.fish"
    ;;
    zsh)
        config_files="${ZDOTDIR:-$HOME}/.zshrc ${ZDOTDIR:-$HOME}/.zshenv $XDG_CONFIG_HOME/zsh/.zshrc $XDG_CONFIG_HOME/zsh/.zshenv"
    ;;
    bash)
        config_files="$HOME/.bashrc $HOME/.bash_profile $HOME/.profile $XDG_CONFIG_HOME/bash/.bashrc $XDG_CONFIG_HOME/bash/.bash_profile"
    ;;
    ash)
        config_files="$HOME/.ashrc $HOME/.profile /etc/profile"
    ;;
    sh)
        config_files="$HOME/.ashrc $HOME/.profile /etc/profile"
    ;;
    *)
        config_files="$HOME/.bashrc $HOME/.bash_profile $XDG_CONFIG_HOME/bash/.bashrc $XDG_CONFIG_HOME/bash/.bash_profile"
    ;;
esac

if [[ "$no_modify_path" != "true" ]]; then
    config_file=""
    for file in $config_files; do
        if [[ -f $file ]]; then
            config_file=$file
            break
        fi
    done

    if [[ -z $config_file ]]; then
        print_message warning "No config file found for $current_shell. You may need to manually add to PATH:"
        print_message info "  export PATH=$INSTALL_DIR:\$PATH"
    elif [[ ":$PATH:" != *":$INSTALL_DIR:"* ]]; then
        case $current_shell in
            fish)
                add_to_path "$config_file" "fish_add_path $INSTALL_DIR"
            ;;
            zsh|bash|ash|sh)
                add_to_path "$config_file" "export PATH=$INSTALL_DIR:\$PATH"
            ;;
            *)
                export PATH=$INSTALL_DIR:$PATH
                print_message warning "Manually add the directory to $config_file (or similar):"
                print_message info "  export PATH=$INSTALL_DIR:\$PATH"
            ;;
        esac
    fi
fi

if [ -n "${GITHUB_ACTIONS-}" ] && [ "${GITHUB_ACTIONS}" == "true" ]; then
    echo "$INSTALL_DIR" >> $GITHUB_PATH
    print_message info "Added $INSTALL_DIR to \$GITHUB_PATH"
fi

echo -e ""
echo -e "${MUTED}                    ${NC}             ▄     "
echo -e "${MUTED}█▀▀█ █▀▀█ █▀▀█ █▀▀▄ ${NC}█▀▀▀ █▀▀█ █▀▀█ █▀▀█"
echo -e "${MUTED}█░░█ █░░█ █▀▀▀ █░░█ ${NC}█░░░ █░░█ █░░█ █▀▀▀"
echo -e "${MUTED}▀▀▀▀ █▀▀▀ ▀▀▀▀ ▀  ▀ ${NC}▀▀▀▀ ▀▀▀▀ ▀▀▀▀ ▀▀▀▀"
echo -e ""
echo -e ""
echo -e "${MUTED}OpenCode includes free models, to start:${NC}"
echo -e ""
echo -e "cd <project>  ${MUTED}# Open directory${NC}"
echo -e "opencode      ${MUTED}# Run command (web UI: opencode serve)${NC}"
echo -e ""
echo -e "${MUTED}For more information visit ${NC}https://opencode.ai/docs"
echo -e ""
echo -e ""
