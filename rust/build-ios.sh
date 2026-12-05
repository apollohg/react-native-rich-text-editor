#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/v2-symbols.sh"
CRATE_DIR="$SCRIPT_DIR/editor-core"
OUT_DIR="$SCRIPT_DIR/ios"
LIB_NAME="libeditor_core.a"
XCFRAMEWORK_NAME="EditorCore.xcframework"
XZ_COMPRESSION_LEVEL=9
IOS_DEPLOYMENT_TARGET="16.4"

source "$SCRIPT_DIR/toolchain.sh"
source "$SCRIPT_DIR/release-profile.sh"
TARGET_DIR="${CARGO_TARGET_DIR:-$CRATE_DIR/target}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/editor-core-ios.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

IOS_TARGETS=(
    "aarch64-apple-ios"
    "aarch64-apple-ios-sim"
    "x86_64-apple-ios"
)

echo "==> Building editor-core for iOS targets..."

for target in "${IOS_TARGETS[@]}"; do
    echo "  -> $target"
    IPHONEOS_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" \
        "$RUST_TOOLCHAIN_CARGO" rustc --manifest-path "$CRATE_DIR/Cargo.toml" --release \
        --target "$target" --target-dir "$TARGET_DIR" --crate-type staticlib
    mkdir -p "$OUT_DIR/$target"
    bash "$SCRIPT_DIR/strip-native-library.sh" ios \
        "$TARGET_DIR/$target/release/$LIB_NAME" "$WORK_DIR/$target-$LIB_NAME"
    IPHONEOS_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" bash "$SCRIPT_DIR/prelink-ios-library.sh" \
        "$target" "$WORK_DIR/$target-$LIB_NAME" "$OUT_DIR/$target/$LIB_NAME"
done

echo "==> Verifying v2 symbols in every slice..."
for target in "${IOS_TARGETS[@]}"; do
    v2_count="$(nm -gU "$OUT_DIR/$target/$LIB_NAME" 2>/dev/null | grep -c 'uniffi_editor_core_fn_func_editor_v2_' || true)"
    legacy_lines="$(nm -gU "$OUT_DIR/$target/$LIB_NAME" 2>/dev/null | grep -E 'uniffi_editor_core_(fn|checksum)_func_(editor_|collaboration_)' | grep -v 'editor_v2\|editor_core_version' || true)"
    echo "  $target: $v2_count editor_v2 symbols"
    if [ "$v2_count" -ne "${#V2_SYMBOLS[@]}" ]; then
        echo "ERROR: expected exactly ${#V2_SYMBOLS[@]} editor_v2 symbols in $target slice" >&2
        exit 1
    fi
    if [ -n "$legacy_lines" ]; then
        echo "ERROR: legacy symbols present in $target slice:" >&2
        echo "$legacy_lines" >&2
        exit 1
    fi
done

echo "==> Creating fat library for simulator targets..."

mkdir -p "$OUT_DIR/sim-fat" "$OUT_DIR"

lipo -create \
    "$OUT_DIR/aarch64-apple-ios-sim/$LIB_NAME" \
    "$OUT_DIR/x86_64-apple-ios/$LIB_NAME" \
    -output "$OUT_DIR/sim-fat/$LIB_NAME"

echo "==> Creating XCFramework..."

# Remove previous framework if it exists
rm -rf "$OUT_DIR/$XCFRAMEWORK_NAME"

xcodebuild -create-xcframework \
    -library "$OUT_DIR/aarch64-apple-ios/$LIB_NAME" \
    -library "$OUT_DIR/sim-fat/$LIB_NAME" \
    -output "$OUT_DIR/$XCFRAMEWORK_NAME"

echo "==> Compressing XCFramework for the npm package..."
COPYFILE_DISABLE=1 tar --options "xz:compression-level=$XZ_COMPRESSION_LEVEL" \
    -cJf "$OUT_DIR/$XCFRAMEWORK_NAME.tar.xz" -C "$OUT_DIR" "$XCFRAMEWORK_NAME"

echo "==> Expanding XCFramework into package ios/ for CocoaPods..."
bash "$SCRIPT_DIR/expand-ios-xcframework.sh"

echo "==> iOS build complete: $OUT_DIR/$XCFRAMEWORK_NAME.tar.xz"
