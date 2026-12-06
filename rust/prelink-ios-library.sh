#!/usr/bin/env bash
set -euo pipefail

[[ "$#" -eq 3 ]] || { echo "usage: $0 RUST_TARGET INPUT OUTPUT" >&2; exit 1; }
target="$1"
input="$2"
output="$3"
case "$target" in
    aarch64-apple-ios) architecture=arm64; platform=ios; sdk=iphoneos ;;
    aarch64-apple-ios-sim) architecture=arm64; platform=ios-simulator; sdk=iphonesimulator ;;
    x86_64-apple-ios) architecture=x86_64; platform=ios-simulator; sdk=iphonesimulator ;;
    *) echo "error: unsupported iOS Rust target: $target" >&2; exit 1 ;;
esac
[[ ! "$input" -ef "$output" ]] || { echo "error: preserve the original native library; output must be a separate file" >&2; exit 1; }
deployment_target="${IPHONEOS_DEPLOYMENT_TARGET:?Set IPHONEOS_DEPLOYMENT_TARGET to the minimum supported iOS version}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$script_dir/v2-symbols.sh"
source "$script_dir/llvm-tools.sh"
llvm_ar="$(llvm_tool llvm-ar)"
llvm_objcopy="$(llvm_tool llvm-objcopy)"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/editor-core-prelink.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
merged_object="$work_dir/merged.o"
prelinked_object="$work_dir/editor_core.o"

exported_symbols=()
for prefix in "${UNIFFI_SYMBOL_PREFIXES[@]}"; do
    exported_symbols+=(-exported_symbol "_${prefix}*")
done

xcrun ld -r -x -arch "$architecture" \
    -platform_version "$platform" "$deployment_target" "$(xcrun --sdk "$sdk" --show-sdk-version)" \
    "${exported_symbols[@]}" -exported_symbol "_$RUST_PERSONALITY_SYMBOL" \
    -all_load "$input" -o "$merged_object"
"$llvm_objcopy" --weaken-symbol="_$RUST_PERSONALITY_SYMBOL" "$merged_object" "$prelinked_object"

rm -f "$output"
"$llvm_ar" crs "$output" "$prelinked_object"
