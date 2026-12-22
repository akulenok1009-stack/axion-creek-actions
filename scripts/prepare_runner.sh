#!/usr/bin/env bash
# Prepares a GitHub Actions runner before the AOSP sync/build:
#   - aggressively frees disk space on GitHub-hosted runners
#   - optionally creates a swap file on low-RAM machines
#   - verifies there is enough free disk space
set -euo pipefail

MIN_FREE_GB="${MIN_FREE_GB:-250}"
SWAP_GB="${SWAP_GB:-0}"
RUNNER_ENVIRONMENT="${RUNNER_ENVIRONMENT:-github-hosted}"

log() { printf '[prepare] %s\n' "$*"; }

remove_paths() {
    local path
    for path in "$@"; do
        if [ -e "$path" ] || [ -L "$path" ]; then
            log "Removing ${path}"
            sudo rm -rf -- "$path" 2>/dev/null || rm -rf -- "$path" 2>/dev/null || true
        fi
    done
}

initial_avail_kb=$(df -Pk / | awk 'NR==2 {print $4}')

if [ "$RUNNER_ENVIRONMENT" = "github-hosted" ]; then
    log "Cleaning unused preinstalled tools on GitHub-hosted runner..."

    # Big toolchains and SDKs that are not used by an AOSP build.
    remove_paths \
        /usr/local/lib/android \
        /usr/share/dotnet \
        /usr/local/.ghcup \
        /usr/local/share/powershell \
        /usr/share/swift \
        /opt/hostedtoolcache \
        /opt/google \
        /usr/lib/google-cloud-sdk \
        /usr/local/share/boost \
        /opt/microsoft \
        /opt/ghc \
        /usr/local/aws-sam-cli \
        /usr/local/aws-cli \
        /opt/az \
        /opt/pipx \
        /opt/pipx_bin \
        /usr/local/n \
        /usr/lib/firefox \
        /usr/share/kotlinc \
        /usr/local/doc \
        /usr/local/man \
        /usr/share/doc \
        /usr/share/man \
        /usr/share/info \
        /usr/share/locale \
        /usr/lib/jvm/temurin-11-jdk-amd64 \
        /usr/lib/jvm/temurin-17-jdk-amd64

    # Versioned tool packages (patterns tolerate newer runner images).
    for path in /usr/share/az_* /usr/share/gradle-* /usr/share/apache-maven-* /usr/lib/llvm-*; do
        if [ -e "$path" ] || [ -L "$path" ]; then
            remove_paths "$path"
        fi
    done

    # User-level tool caches. Never touch the Actions workspace or runner temp.
    if [ -n "${HOME:-}" ] && [ "$HOME" != "/" ] && [ -d "$HOME" ]; then
        remove_paths \
            "$HOME/.rustup" \
            "$HOME/.cargo" \
            "$HOME/.nvm" \
            "$HOME/.npm" \
            "$HOME/.cache" \
            "$HOME/.dotnet" \
            "$HOME/.gradle" \
            "$HOME/.android" \
            "$HOME/.composer" \
            "$HOME/.nuget" \
            "$HOME/.local/share"
    fi

    # Docker/containerd storage is not needed for the ROM build.
    sudo systemctl stop docker.service docker.socket containerd.service >/dev/null 2>&1 || true
    remove_paths /var/lib/docker /var/lib/containerd /var/lib/podman

    sudo apt-get clean || true
    sudo rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb 2>/dev/null || true
fi

final_avail_kb=$(df -Pk / | awk 'NR==2 {print $4}')
if [ "$final_avail_kb" -gt "$initial_avail_kb" ]; then
    log "Freed $(( (final_avail_kb - initial_avail_kb) / 1024 / 1024 )) GiB of disk space."
fi

if [ "$SWAP_GB" -gt 0 ] 2>/dev/null; then
    if swapon --show=NAME --noheadings 2>/dev/null | grep -q .; then
        log "Swap is already active."
    else
        mem_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
        if [ "$mem_kb" -lt $((28 * 1024 * 1024)) ]; then
            if sudo -n true 2>/dev/null; then
                log "Creating ${SWAP_GB} GiB swap file..."
                sudo rm -f /swapfile
                if ! sudo fallocate -l "${SWAP_GB}G" /swapfile 2>/dev/null; then
                    sudo dd if=/dev/zero of=/swapfile bs=1M count=$((SWAP_GB * 1024)) status=none
                fi
                sudo chmod 600 /swapfile
                sudo mkswap /swapfile >/dev/null
                sudo swapon /swapfile
            else
                log "Passwordless sudo is not available; skipping swap setup."
            fi
        else
            log "RAM is sufficient (>= 28 GiB); skipping swap."
        fi
    fi
fi

CHECK_PATH="${WORK_DIR:-${RUNNER_TEMP:-$HOME}}"
mkdir -p "$(dirname "$CHECK_PATH")" 2>/dev/null || true
while [ "$CHECK_PATH" != "/" ] && [ ! -e "$CHECK_PATH" ]; do
    CHECK_PATH="$(dirname "$CHECK_PATH")"
done
avail_kb=$(df -Pk "$CHECK_PATH" | awk 'NR==2 {print $4}')
avail_gb=$((avail_kb / 1024 / 1024))

log "Available disk space: ${avail_gb} GiB"
df -h "$CHECK_PATH" || true

if [ "$MIN_FREE_GB" -gt 0 ] 2>/dev/null && [ "$avail_gb" -lt "$MIN_FREE_GB" ]; then
    cat >&2 <<EOF

ERROR: Not enough free disk space: ${avail_gb} GiB available, ${MIN_FREE_GB} GiB required.

A full AxionOS/AOSP 16 build needs roughly 250-400 GiB of free disk space
(source checkout + build output). Standard GitHub-hosted runners have a
~145 GiB root disk (~130-134 GiB free after cleanup), so they are still
below the comfortable minimum.

Use a runner with at least 250 GiB of free disk (300+ GiB recommended).
Set min_free_gb = 0 only to bypass this preflight check; it does not add disk
space and the build is likely to fail during sync or compilation.
EOF
    exit 1
fi

if [ "$avail_gb" -lt 250 ]; then
    log "WARNING: ${avail_gb} GiB free is below the ~250-400 GiB recommended for AOSP 16; the build may run out of disk."
fi

free -h || true
