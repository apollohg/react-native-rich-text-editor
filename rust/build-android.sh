#!/usr/bin/env bash

set -euo pipefail

export RUST_MIN_STACK="${RUST_MIN_STACK:-16777216}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/v2-symbols.sh"
CRATE_DIR="$SCRIPT_DIR/editor-core"
OUT_DIR="$SCRIPT_DIR/android"
LIB_NAME="libeditor_core.so"
MIN_SDK_VERSION=24

source "$SCRIPT_DIR/toolchain.sh"
source "$SCRIPT_DIR/release-profile.sh"
export CARGO="$RUST_TOOLCHAIN_CARGO"
TARGET_DIR="${CARGO_TARGET_DIR:-$CRATE_DIR/target}"
if [[ -n "${RUST_TOOLCHAIN_CARGO_PLUGIN_DIR:-}" ]]; then
    export PATH="$RUST_TOOLCHAIN_CARGO_PLUGIN_DIR:$PATH"
fi
if [[ -n "${CARGO_HOME:-}" ]]; then
    export PATH="$CARGO_HOME/bin:$PATH"
fi

# Verify cargo-ndk is installed
if ! command -v cargo-ndk &>/dev/null; then
    echo "ERROR: cargo-ndk is not installed." >&2
    echo "Install it with: cargo install cargo-ndk" >&2
    exit 1
fi

# Bash 3.2 on macOS does not support associative arrays, so keep this as a
# simple list of "target abi" pairs.
TARGET_ABI_PAIRS=(
    "aarch64-linux-android arm64-v8a"
    "armv7-linux-androideabi armeabi-v7a"
    "i686-linux-android x86"
    "x86_64-linux-android x86_64"
)

echo "==> Building editor-core for Android targets..."

cd "$CRATE_DIR"

for pair in "${TARGET_ABI_PAIRS[@]}"; do
    target="${pair%% *}"
    abi="${pair#* }"
    echo "  -> $target ($abi)"

    "$RUST_TOOLCHAIN_CARGO" ndk \
        --target "$target" \
        --platform "$MIN_SDK_VERSION" \
        build --release --target-dir "$TARGET_DIR"

    mkdir -p "$OUT_DIR/$abi"
    bash "$SCRIPT_DIR/strip-native-library.sh" android \
        "$TARGET_DIR/$target/release/$LIB_NAME" "$OUT_DIR/$abi/$LIB_NAME"

    v2_count="$(nm -D -g "$OUT_DIR/$abi/$LIB_NAME" 2>/dev/null | grep -c 'uniffi_editor_core_fn_func_editor_v2_' || true)"
    legacy_lines="$(nm -D -g "$OUT_DIR/$abi/$LIB_NAME" 2>/dev/null | grep -E 'uniffi_editor_core_(fn|checksum)_func_(editor_|collaboration_)' | grep -v 'editor_v2\|editor_core_version' || true)"
    echo "  $target: $v2_count editor_v2 symbols"
    if [ "$v2_count" -ne "${#V2_SYMBOLS[@]}" ]; then
        echo "ERROR: expected exactly ${#V2_SYMBOLS[@]} editor_v2 symbols in $target .so" >&2
        exit 1
    fi
    if [ -n "$legacy_lines" ]; then
        echo "ERROR: legacy symbols present in $target .so:" >&2
        echo "$legacy_lines" >&2
        exit 1
    fi

    test -s "$OUT_DIR/$abi/$LIB_NAME"

    python3 "$SCRIPT_DIR/xz-native-library.py" compress \
        "$OUT_DIR/$abi/$LIB_NAME" "$OUT_DIR/$abi/$LIB_NAME.xz"
done

echo "==> Android build complete: $OUT_DIR/"
