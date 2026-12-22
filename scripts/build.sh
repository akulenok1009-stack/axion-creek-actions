#!/usr/bin/env bash
# AxionOS for Xiaomi Creek (Redmi 15 4G / POCO M7 4G)
# Syncs sources, applies device patches, builds the ROM and uploads artifacts.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

ROM_NAME="${ROM_NAME:-AxionOS}"
ROM_BRANCH="${ROM_BRANCH:-lineage-23.2}"
DEVICE="${DEVICE:-creek}"
MANIFEST_URL="${MANIFEST_URL:-https://github.com/AxionAOSP/android.git}"
BUILD_TYPE="${BUILD_TYPE:-userdebug}"
VARIANT="${VARIANT:-}"
LOCAL_MANIFEST="${LOCAL_MANIFEST:-${REPO_ROOT}/local_manifest.xml}"
WORK_DIR="${WORK_DIR:-${HOME}/axion-src-${VARIANT:-build}}"
CLEAN_WORKDIR="${CLEAN_WORKDIR:-1}"
BUILD_USERNAME="${BUILD_USERNAME:-AxionOS}"
BUILD_HOSTNAME="${BUILD_HOSTNAME:-creek}"

# Signing keys
SIGNING_KEYS_B64="${SIGNING_KEYS_B64:-}"
SIGNING_KEYS_REPO="${SIGNING_KEYS_REPO:-https://github.com/saroj-nokia/keys-for-lineage20.git}"
SIGNING_KEYS_BRANCH="${SIGNING_KEYS_BRANCH:-main}"

# Notifications and uploads
TG_TOKEN="${TG_TOKEN:-}"
TG_CHAT="${TG_CHAT:-${NOTIFY_CHAT:-}}"
PIXELDRAIN="${PIXELDRAIN:-}"
GOFILE_TOKEN="${GOFILE_TOKEN:-}"
GOFILE_FOLDER_ID="${GOFILE_FOLDER_ID:-}"
GOFILE_SERVER="${GOFILE_SERVER:-}"

case "$VARIANT" in
    vanilla)
        GMS_VARIANT="va"
        VARIANT_LABEL="Vanilla"
        ;;
    gapps)
        GMS_VARIANT="gms"
        VARIANT_LABEL="GApps"
        ;;
    *)
        echo "Error: VARIANT must be 'vanilla' or 'gapps' (got '${VARIANT}')" >&2
        exit 1
        ;;
esac

case "$BUILD_TYPE" in
    user|userdebug|eng) ;;
    *)
        echo "Error: unsupported BUILD_TYPE='${BUILD_TYPE}' (use user|userdebug|eng)" >&2
        exit 1
        ;;
esac

if [ ! -f "$LOCAL_MANIFEST" ]; then
    echo "Error: local manifest not found: ${LOCAL_MANIFEST}" >&2
    exit 1
fi

# Never allow an accidental wipe of sensitive paths.
case "$WORK_DIR" in
    ""|"/"|"$HOME"|"$HOME/")
        echo "Refusing unsafe WORK_DIR: '${WORK_DIR}'" >&2
        exit 1
        ;;
esac

BOT_TOKEN="${TG_TOKEN#bot}"
RUN_URL=""
if [ -n "${GITHUB_SERVER_URL:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ] && [ -n "${GITHUB_RUN_ID:-}" ]; then
    RUN_URL="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
fi

RUN_LINE=""
if [ -n "$RUN_URL" ]; then
    RUN_LINE=$'\n'"• Run: ${RUN_URL}"
fi

html_escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

tg_send() {
    local text="$1"
    if [ -z "$TG_TOKEN" ] || [ -z "$TG_CHAT" ]; then
        return 0
    fi
    curl -sS --max-time 30 -X POST "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TG_CHAT}" \
        --data-urlencode "text=${text}" \
        --data-urlencode "parse_mode=HTML" \
        --data-urlencode "disable_web_page_preview=true" \
        >/dev/null || true
}

upload_pd() {
    local file_path="$1"
    local filename
    filename=$(basename "$file_path")
    echo "==> Uploading ${filename} to PixelDrain..." >&2

    local resp fid
    resp=$(curl -sS --retry 3 --retry-delay 5 -u ":${PIXELDRAIN}" -T "$file_path" https://pixeldrain.com/api/file/) || {
        echo "Warning: PixelDrain upload request failed for ${filename}." >&2
        return 1
    }
    fid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null || true)
    if [ -z "$fid" ]; then
        echo "Warning: PixelDrain upload failed for ${filename}: ${resp}" >&2
        return 1
    fi

    curl -sS --retry 3 --retry-delay 5 -u ":${PIXELDRAIN}" -X POST \
        "https://pixeldrain.com/api/file/${fid}/publicity" \
        -H "Content-Type: application/json" \
        -d '{"public": true}' >/dev/null || true

    echo "https://pixeldrain.com/u/${fid}"
}

gofile_get_server() {
    local resp server
    resp=$(curl -fsS --retry 3 --retry-delay 5 --connect-timeout 20 --max-time 60 \
        https://api.gofile.io/servers) || return 1
    server=$(printf '%s' "$resp" | jq -r '.data.servers[0].name // empty' 2>/dev/null || true)
    if [ -z "$server" ]; then
        return 1
    fi
    GOFILE_SERVER="$server"
}

gofile_init() {
    if [ -n "$GOFILE_TOKEN" ] && [ -n "$GOFILE_FOLDER_ID" ]; then
        echo "==> Using configured Gofile account/folder..." >&2
        GOFILE_ROOT_FOLDER="$GOFILE_FOLDER_ID"
    else
        echo "==> Creating Gofile guest account..." >&2
        local acct
        acct=$(curl -fsS --retry 3 --retry-delay 5 --connect-timeout 20 --max-time 60 \
            -X POST https://api.gofile.io/accounts) || return 1
        GOFILE_TOKEN=$(printf '%s' "$acct" | jq -r 'select(.status == "ok") | .data.token // empty' 2>/dev/null || true)
        GOFILE_ROOT_FOLDER=$(printf '%s' "$acct" | jq -r 'select(.status == "ok") | .data.rootFolder // empty' 2>/dev/null || true)
        if [ -z "$GOFILE_TOKEN" ] || [ -z "$GOFILE_ROOT_FOLDER" ]; then
            echo "Warning: could not create Gofile guest account: ${acct}" >&2
            return 1
        fi
    fi

    if [ -z "$GOFILE_SERVER" ]; then
        if ! gofile_get_server; then
            echo "Warning: could not get a Gofile upload server." >&2
            return 1
        fi
    fi
}

gofile_upload() {
    local file_path="$1"
    local filename resp status url
    filename=$(basename "$file_path")
    echo "==> Uploading ${filename} to Gofile (${GOFILE_SERVER})..." >&2

    resp=$(curl -sS --retry 3 --retry-delay 10 --connect-timeout 30 --max-time 1800 \
        -X POST "https://${GOFILE_SERVER}.gofile.io/contents/uploadfile" \
        -H "Authorization: Bearer ${GOFILE_TOKEN}" \
        -H "Accept: application/json" \
        -H "Expect:" \
        -F "folderId=${GOFILE_ROOT_FOLDER}" \
        -F "file=@${file_path}") || {
        echo "Warning: Gofile upload request failed for ${filename}." >&2
        return 1
    }

    status=$(printf '%s' "$resp" | jq -r '.status // empty' 2>/dev/null || true)
    url=$(printf '%s' "$resp" | jq -r '.data.downloadPage // empty' 2>/dev/null || true)
    if [ "$status" != "ok" ] || [ -z "$url" ]; then
        echo "Warning: Gofile upload failed for ${filename}: ${resp:0:500}" >&2
        return 1
    fi

    echo "Gofile folder: ${url}" >&2
    printf '%s\n' "$url"
}

START_TIME=$(date +%s)
CURRENT_STEP="initialization"

copy_diagnostics() {
    if [ -n "${GITHUB_WORKSPACE:-}" ] && [ -f "${WORK_DIR}/build.log" ]; then
        mkdir -p "${GITHUB_WORKSPACE}/build-diagnostics"
        cp -f "${WORK_DIR}/build.log" "${GITHUB_WORKSPACE}/build-diagnostics/build.log" 2>/dev/null || true
    fi
}

on_error() {
    local rc="${1:-1}"
    if [ "${BASH_SUBSHELL:-0}" -gt 0 ]; then
        exit "$rc"
    fi

    copy_diagnostics

    local elapsed=$(( $(date +%s) - START_TIME ))
    local tail_err=""
    if [ -f "${WORK_DIR}/build.log" ]; then
        tail_err=$(tail -n 25 "${WORK_DIR}/build.log" 2>/dev/null | cut -c1-3000 | html_escape || true)
    fi

    local text
    text="❌ <b>${ROM_NAME} ${VARIANT_LABEL} build failed</b>
• Device: <code>${DEVICE}</code>
• Branch: <code>${ROM_BRANCH}</code>
• Build type: <code>${BUILD_TYPE}</code>
• Step: <code>${CURRENT_STEP}</code>
• Exit code: <code>${rc}</code>
• Duration: <code>$((elapsed / 60))m $((elapsed % 60))s</code>${RUN_LINE}"
    if [ -n "$tail_err" ]; then
        text="${text}
<pre>${tail_err}</pre>"
    fi

    tg_send "$text"
    echo "Build failed at step '${CURRENT_STEP}' (exit ${rc})." >&2
    exit "$rc"
}

trap 'on_error $?' ERR

tg_send "🚀 <b>${ROM_NAME} ${VARIANT_LABEL} build started</b>
• Device: <code>${DEVICE}</code> (Xiaomi Creek / Redmi 15 4G / POCO M7 4G)
• Branch: <code>${ROM_BRANCH}</code>
• Build type: <code>${BUILD_TYPE}</code>
• Variant: <code>${GMS_VARIANT}</code>${RUN_LINE}"

CURRENT_STEP="clean workspace"
if [ "$CLEAN_WORKDIR" = "1" ]; then
    echo "==> Cleaning workspace ${WORK_DIR}..."
    rm -rf "$WORK_DIR"
fi
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

CURRENT_STEP="repo init"
echo "==> Initializing ${ROM_NAME} manifest (${ROM_BRANCH})..."
repo init -u "$MANIFEST_URL" -b "$ROM_BRANCH" --git-lfs --depth=1

mkdir -p .repo/local_manifests
rm -f .repo/local_manifests/*.xml
cp -f "$LOCAL_MANIFEST" .repo/local_manifests/local_manifest.xml

CURRENT_STEP="repo sync"
tg_send "🔄 <b>${ROM_NAME} ${VARIANT_LABEL} (${DEVICE})</b>
• Step 2/4: <code>repo sync</code>..."

echo "==> Syncing sources..."
JOBS="$(nproc --all)"
REPO_JOBS="${REPO_JOBS:-$JOBS}"
if [ "$REPO_JOBS" -gt 24 ]; then
    REPO_JOBS=24
fi
rm -f "${WORK_DIR}/build.log"
SYNC_ATTEMPTS="${SYNC_ATTEMPTS:-3}"
if [ "$SYNC_ATTEMPTS" -lt 1 ]; then
    SYNC_ATTEMPTS=1
fi

SYNC_RC=1
for attempt in $(seq 1 "$SYNC_ATTEMPTS"); do
    if [ "$attempt" -gt 1 ]; then
        echo "==> Retrying repo sync (attempt ${attempt}/${SYNC_ATTEMPTS}) after transient failures..."
        sleep 30
    fi

    set +e
    GIT_LFS_SKIP_SMUDGE=1 repo sync -c -j"$REPO_JOBS" --force-sync --prune \
        --no-clone-bundle --no-tags --optimized-fetch 2>&1 | tee -a "${WORK_DIR}/build.log"
    SYNC_RC=${PIPESTATUS[0]}
    set -e

    if [ "$SYNC_RC" -eq 0 ]; then
        break
    fi
done

copy_diagnostics
if [ "$SYNC_RC" -ne 0 ]; then
    echo "Error: repo sync failed after ${SYNC_ATTEMPTS} attempt(s) (exit ${SYNC_RC})." >&2
    exit "$SYNC_RC"
fi

LFS_ATTEMPTS="${LFS_ATTEMPTS:-5}"
if [ "$LFS_ATTEMPTS" -lt 1 ]; then
    LFS_ATTEMPTS=1
fi

LFS_RC=1
for attempt in $(seq 1 "$LFS_ATTEMPTS"); do
    if [ "$attempt" -gt 1 ]; then
        delay=$((30 * (2 ** (attempt - 2))))
        echo "==> Retrying Git LFS downloads (attempt ${attempt}/${LFS_ATTEMPTS}) in ${delay}s..."
        sleep "$delay"
    fi

    set +e
    repo forall -j"$REPO_JOBS" -c 'git lfs pull' 2>&1 | tee -a "${WORK_DIR}/build.log"
    LFS_RC=${PIPESTATUS[0]}
    set -e

    if [ "$LFS_RC" -eq 0 ]; then
        break
    fi
done

copy_diagnostics
if [ "$LFS_RC" -ne 0 ]; then
    echo "Error: Git LFS downloads failed after ${LFS_ATTEMPTS} attempt(s) (exit ${LFS_RC})." >&2
    exit "$LFS_RC"
fi

CURRENT_STEP="install signing keys"
echo "==> Installing signing keys..."
KEYS_TMP="${WORK_DIR}/.signing-keys-tmp"
rm -rf "$KEYS_TMP"
mkdir -p "$KEYS_TMP"

if [ -n "$SIGNING_KEYS_B64" ]; then
    printf '%s' "$SIGNING_KEYS_B64" | base64 -d | tar -xzf - -C "$KEYS_TMP"

    if [ -d "$KEYS_TMP/lineage-priv/keys" ]; then
        KEYS_SRC="$KEYS_TMP/lineage-priv/keys"
    elif [ -d "$KEYS_TMP/keys" ] && [ -f "$KEYS_TMP/keys/keys.mk" ]; then
        KEYS_SRC="$KEYS_TMP/keys"
    else
        KEYS_SRC="$KEYS_TMP"
    fi

    rm -rf vendor/lineage-priv/keys
    mkdir -p vendor/lineage-priv
    cp -a "$KEYS_SRC" vendor/lineage-priv/keys
else
    git clone --depth=1 -b "$SIGNING_KEYS_BRANCH" "$SIGNING_KEYS_REPO" "$KEYS_TMP/repo"
    rm -rf vendor/lineage-priv/keys
    mkdir -p vendor/lineage-priv
    cp -a "$KEYS_TMP/repo/lineage-priv/keys" vendor/lineage-priv/keys
fi
rm -rf "$KEYS_TMP"

KEYS_MK="vendor/lineage-priv/keys/keys.mk"
if [ ! -f "$KEYS_MK" ]; then
    echo "Error: ${KEYS_MK} not found after installing signing keys!" >&2
    exit 1
fi
if ! grep -q 'PRODUCT_MAINLINE_SEPOLICY_DEV_CERTIFICATES' "$KEYS_MK"; then
    # shellcheck disable=SC2016 # Make syntax must stay literal.
    echo 'PRODUCT_MAINLINE_SEPOLICY_DEV_CERTIFICATES := $(dir $(PRODUCT_DEFAULT_DEV_CERTIFICATE))' >> "$KEYS_MK"
fi
if ! grep -q 'PRODUCT_MAINLINE_BLUETOOTH_SEPOLICY_DEV_CERTIFICATES' "$KEYS_MK"; then
    # shellcheck disable=SC2016 # Make syntax must stay literal.
    echo 'PRODUCT_MAINLINE_BLUETOOTH_SEPOLICY_DEV_CERTIFICATES := $(dir $(PRODUCT_DEFAULT_DEV_CERTIFICATE))' >> "$KEYS_MK"
fi

CURRENT_STEP="patch device tree (EPPE)"
CREEK_PRODUCT_MK="device/xiaomi/creek/lineage_creek.mk"
if [ ! -f "$CREEK_PRODUCT_MK" ]; then
    echo "Error: ${CREEK_PRODUCT_MK} not found after repo sync!" >&2
    exit 1
fi
if ! grep -q '^TARGET_DISABLE_EPPE' "$CREEK_PRODUCT_MK"; then
    python3 - "$CREEK_PRODUCT_MK" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
needle = "$(call inherit-product, vendor/lineage/config/common_full_phone.mk)"
line = "TARGET_DISABLE_EPPE := true\n"
if needle in text:
    text = text.replace(needle, line + needle, 1)
else:
    text = line + text
path.write_text(text)
PY
fi

CURRENT_STEP="build"
tg_send "✅ <b>${ROM_NAME} ${VARIANT_LABEL} (${DEVICE})</b>
• Step 3/4: source sync completed
• Configuring <code>axion ${DEVICE} ${BUILD_TYPE} ${GMS_VARIANT}</code>
• Starting <code>ax -br</code>..."

echo "==> Building ${ROM_NAME} (${VARIANT_LABEL}) for ${DEVICE}..."
export BUILD_USERNAME BUILD_HOSTNAME
export SKIP_ABI_CHECKS=true

rm -f "${WORK_DIR}/build.log"
trap - ERR
set +u +e
# shellcheck source=/dev/null
source build/envsetup.sh >> "${WORK_DIR}/build.log" 2>&1
ENVSETUP_RC=$?
if [ "$ENVSETUP_RC" -ne 0 ]; then
    echo "Error: sourcing build/envsetup.sh failed (exit ${ENVSETUP_RC})." >&2
    tail -n 100 "${WORK_DIR}/build.log" >&2
    copy_diagnostics
    exit "$ENVSETUP_RC"
fi

if ! command -v axion >/dev/null 2>&1 && ! declare -F axion >/dev/null 2>&1; then
    echo "Error: axion command/function was not provided by build/envsetup.sh." >&2
    tail -n 100 "${WORK_DIR}/build.log" >&2
    copy_diagnostics
    exit 127
fi

axion "$DEVICE" "$BUILD_TYPE" "$GMS_VARIANT" >> "${WORK_DIR}/build.log" 2>&1
AXION_RC=$?
if [ "$AXION_RC" -ne 0 ]; then
    echo "Error: axion configuration failed (exit ${AXION_RC})." >&2
    tail -n 100 "${WORK_DIR}/build.log" >&2
    copy_diagnostics
    exit "$AXION_RC"
fi

if ! command -v ax >/dev/null 2>&1 && ! declare -F ax >/dev/null 2>&1; then
    echo "Error: ax build command/function was not provided by build/envsetup.sh." >&2
    tail -n 100 "${WORK_DIR}/build.log" >&2
    copy_diagnostics
    exit 127
fi

ax -br -j"$(nproc --all)" 2>&1 | tee "${WORK_DIR}/build.log"
AX_RC=${PIPESTATUS[0]}
set -e
set -u
trap 'on_error $?' ERR
copy_diagnostics
if [ "$AX_RC" -ne 0 ]; then
    echo "Error: ax build failed (exit ${AX_RC})." >&2
    if [ -f "${WORK_DIR}/build.log" ]; then
        echo "==> Final build errors:" >&2
        tail -n 100 "${WORK_DIR}/build.log" >&2
    fi
    exit "$AX_RC"
fi

CURRENT_STEP="collect outputs"
echo "==> Collecting build outputs..."
ROM_DIR="out/target/product/${DEVICE}"

ZIP_FILE=$(find "$ROM_DIR" -maxdepth 1 -type f -name '*.zip' -size +300M -printf '%T@ %f\n' 2>/dev/null \
    | sort -nr | head -n 1 | cut -d' ' -f2- || true)
if [ -z "$ZIP_FILE" ]; then
    ZIP_FILE=$(find "$ROM_DIR" -maxdepth 1 -type f -name '*.zip' ! -name '*ota*' -printf '%T@ %f\n' 2>/dev/null \
        | sort -nr | head -n 1 | cut -d' ' -f2- || true)
fi

if [ -z "$ZIP_FILE" ] || [ ! -f "${ROM_DIR}/${ZIP_FILE}" ]; then
    echo "Error: build finished but no ROM ZIP found in ${ROM_DIR}" >&2
    exit 1
fi

ZIP_PATH="${WORK_DIR}/${ROM_DIR}/${ZIP_FILE}"
REC_PATH=""
if [ -f "${WORK_DIR}/${ROM_DIR}/recovery.img" ]; then
    REC_PATH="${WORK_DIR}/${ROM_DIR}/recovery.img"
fi

ROM_URL=""
REC_URL=""
GOFILE_URL=""
GOFILE_REC_UPLOADED=0

if [ -n "$PIXELDRAIN" ]; then
    CURRENT_STEP="upload ROM to PixelDrain"
    if ! ROM_URL=$(upload_pd "$ZIP_PATH"); then
        echo "Warning: PixelDrain upload failed for ROM; continuing without PixelDrain link." >&2
        ROM_URL=""
    fi

    if [ -n "$REC_PATH" ]; then
        CURRENT_STEP="upload recovery to PixelDrain"
        if ! REC_URL=$(upload_pd "$REC_PATH"); then
            echo "Warning: PixelDrain upload failed for recovery; continuing." >&2
            REC_URL=""
        fi
    fi
else
    echo "Warning: PIXELDRAIN secret is not set; skipping PixelDrain upload." >&2
fi

if command -v jq >/dev/null 2>&1; then
    CURRENT_STEP="initialize Gofile upload"
    if gofile_init; then
        CURRENT_STEP="upload ROM to Gofile"
        if ! GOFILE_URL=$(gofile_upload "$ZIP_PATH"); then
            GOFILE_URL=""
        fi

        if [ -n "$REC_PATH" ]; then
            CURRENT_STEP="upload recovery to Gofile"
            if GOFILE_REC_URL=$(gofile_upload "$REC_PATH"); then
                GOFILE_REC_UPLOADED=1
                if [ -z "$GOFILE_URL" ]; then
                    GOFILE_URL="$GOFILE_REC_URL"
                fi
            else
                GOFILE_REC_URL=""
            fi
        fi
    else
        echo "Warning: Gofile upload skipped (initialization failed)." >&2
    fi
else
    echo "Warning: jq is not installed; skipping Gofile upload." >&2
fi

SHA256=$(sha256sum "$ZIP_PATH" | awk '{print $1}')
SIZE=$(du -h "$ZIP_PATH" | cut -f1)
ELAPSED=$(( $(date +%s) - START_TIME ))

if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
        echo "zip_path=${ZIP_PATH}"
        echo "zip_name=${ZIP_FILE}"
        echo "recovery_path=${REC_PATH}"
        echo "rom_url=${ROM_URL}"
        echo "rec_url=${REC_URL}"
        echo "gofile_url=${GOFILE_URL}"
        echo "gms_variant=${GMS_VARIANT}"
    } >> "$GITHUB_OUTPUT"
fi

add_link() {
    local url="$1"
    local label="$2"
    if [ -n "$url" ]; then
        if [ -n "$LINKS" ]; then
            LINKS="${LINKS} | "
        fi
        LINKS="${LINKS}<a href=\"${url}\">${label}</a>"
    fi
}

LINKS=""
add_link "$ROM_URL" "ROM Download (PixelDrain)"
add_link "$REC_URL" "Recovery Download (PixelDrain)"
if [ -n "$GOFILE_URL" ]; then
    if [ "$GOFILE_REC_UPLOADED" = "1" ]; then
        add_link "$GOFILE_URL" "ROM + Recovery (Gofile)"
    else
        add_link "$GOFILE_URL" "ROM Download (Gofile)"
    fi
fi
if [ -z "$LINKS" ]; then
    LINKS="No upload links available (upload services failed or are not configured)."
fi

tg_send "🎉 <b>${ROM_NAME} ${ROM_BRANCH} ${VARIANT_LABEL} — Build Ready!</b>
<blockquote>• <b>Device:</b> <code>${DEVICE}</code>
• <b>Build type:</b> <code>${BUILD_TYPE}</code>
• <b>Variant:</b> <code>${GMS_VARIANT}</code>
• <b>ROM file:</b> <code>${ZIP_FILE}</code>
• <b>Size:</b> <code>${SIZE}</code>
• <b>SHA256:</b> <code>${SHA256}</code>
• <b>Duration:</b> <code>$((ELAPSED / 60))m $((ELAPSED % 60))s</code></blockquote>

${LINKS}${RUN_LINE}"

echo "ALL DONE: ROM=${ROM_URL:-n/a} REC=${REC_URL:-n/a} GOFILE=${GOFILE_URL:-n/a} ZIP=${ZIP_PATH}"
