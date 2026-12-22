#!/usr/bin/env bash
# Prepares a GitHub Actions runner before the AOSP sync/build:
#   - frees disk space on GitHub-hosted runners
#   - verifies there is enough free disk space
#   - creates a swap file on low-RAM runners
set -euo pipefail

MIN_FREE_GB="${MIN_FREE_GB:-200}"
SWAP_GB="${SWAP_GB:-16}"
RUNNER_ENVIRONMENT="${RUNNER_ENVIRONMENT:-github-hosted}"

log() { printf '[prepare] %s\n' "$*"; }

if [ "$RUNNER_ENVIRONMENT" = "github-hosted" ]; then
    log "Cleaning unused preinstalled tools on GitHub-hosted runner..."
    sudo rm -rf \
        /usr/local/lib/android \
        /usr/share/dotnet \
        /usr/local/.ghcup \
        /usr/local/share/powershell \
        /usr/share/swift \
        /opt/hostedtoolcache \
        /opt/google/chrome \
        /usr/share/chrome \
        /usr/lib/google-cloud-sdk \
        /usr/local/share/boost \
        /opt/microsoft \
        /opt/ghc \
        /usr/local/aws-sam-cli \
        /usr/local/aws-cli \
        /opt/az 2>/dev/null || true

    sudo apt-get clean || true
    sudo rm -rf /var/lib/apt/lists/* 2>/dev/null || true

    if command -v docker >/dev/null 2>&1; then
        sudo docker system prune -af --volumes >/dev/null 2>&1 || true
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

An AxionOS/AOSP 16 build needs roughly 200-300 GiB of free disk space
(source sync + build output). Standard GitHub-hosted runners (ubuntu-latest,
~125 GiB free even after cleanup) are not large enough for a full ROM build.

Use one of these options:
  * a larger GitHub-hosted runner with 300+ GB SSD (for example 8-core/32 GB
    or 16-core/64 GB) - set the 'runner' input to the runner label;
  * a self-hosted runner with 300+ GB free disk, 32+ GB RAM and 8+ cores -
    set the 'runner' input to 'self-hosted'.

If you understand the risk and still want to attempt the build,
re-run the workflow with min_free_gb = 0.
EOF
    exit 1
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

free -h || true
