#!/usr/bin/env bash
# Installs AOSP/LineageOS build dependencies and the `repo` tool.
set -euo pipefail

log() { printf '[deps] %s\n' "$*"; }

if command -v apt-get >/dev/null 2>&1; then
    SUDO=""
    if [ "$(id -u)" -ne 0 ]; then
        if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
            SUDO="sudo"
        else
            log "No root/passwordless sudo available; skipping apt packages."
            SUDO="skip"
        fi
    fi

    if [ "$SUDO" != "skip" ]; then
        log "Installing build dependencies via apt..."
        export DEBIAN_FRONTEND=noninteractive
        $SUDO apt-get update -qq

        packages=(
            bc bison build-essential ccache curl erofs-utils flex g++-multilib
            gcc-multilib git git-lfs gnupg gperf imagemagick jq kmod
            lib32readline-dev lib32z1-dev libdw-dev libelf-dev libgnutls28-dev
            libncurses-dev libsdl1.2-dev libssl-dev libxml2-utils lz4 lzop
            pngcrush protobuf-compiler python3-protobuf python-is-python3 rsync
            schedtool squashfs-tools unzip xxd zip zlib1g-dev
        )

        # Ubuntu 26.04 replaced libxml2 with libxml2-16.
        if apt-cache show libxml2-16 >/dev/null 2>&1; then
            packages+=(libxml2-16)
        else
            packages+=(libxml2)
        fi

        $SUDO apt-get install -y -qq "${packages[@]}"
    fi
else
    log "apt-get not found; assuming dependencies are already installed."
fi

# Install/update the repo launcher.
REPO_BIN="${REPO_BIN:-/usr/local/bin/repo}"
if [ ! -x "$REPO_BIN" ] || [ "${UPDATE_REPO:-1}" = "1" ]; then
    tmp_repo=$(mktemp)
    log "Downloading repo launcher..."
    curl -fsSL --retry 3 -o "$tmp_repo" https://storage.googleapis.com/git-repo-downloads/repo
    chmod 0755 "$tmp_repo"

    if [ "$(id -u)" -eq 0 ] || [ -w "$(dirname "$REPO_BIN")" ]; then
        install -m 0755 "$tmp_repo" "$REPO_BIN"
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        sudo install -m 0755 "$tmp_repo" "$REPO_BIN"
    else
        mkdir -p "$HOME/.local/bin"
        install -m 0755 "$tmp_repo" "$HOME/.local/bin/repo"
        export PATH="$HOME/.local/bin:$PATH"
        if [ -n "${GITHUB_PATH:-}" ]; then
            echo "$HOME/.local/bin" >> "$GITHUB_PATH"
        fi
    fi
    rm -f "$tmp_repo"
fi

log "repo version: $(repo --version 2>/dev/null | head -n 1 || echo unknown)"
