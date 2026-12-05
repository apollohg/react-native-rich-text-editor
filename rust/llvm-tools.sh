#!/usr/bin/env bash

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/toolchain.sh"

llvm_tool() {
    local tool="$1"
    local host tool_path

    host="$("$RUSTC" -vV | sed -n 's/^host: //p')"
    tool_path="$("$RUSTC" --print sysroot)/lib/rustlib/$host/bin/$tool"
    [[ -x "$tool_path" ]] || {
        echo "error: missing pinned $tool; run rustup component add llvm-tools-preview --toolchain $RUST_TOOLCHAIN_VERSION" >&2
        return 1
    }
    printf '%s\n' "$tool_path"
}
