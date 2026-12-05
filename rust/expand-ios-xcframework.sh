#!/usr/bin/env bash
set -euo pipefail

package_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
framework_name="EditorCore.xcframework"
archive="$package_root/rust/ios/$framework_name.tar.xz"
framework="$package_root/ios/$framework_name"
digest_file_name="source-archive.sha256"

[[ -f "$archive" ]] || {
    echo "error: $archive is missing; in a source checkout run npm run build:rust:ios" >&2
    exit 1
}

archive_digest="$(shasum -a 256 "$archive" | cut -d ' ' -f 1)"
if [[ -f "$framework/$digest_file_name" && "$(<"$framework/$digest_file_name")" == "$archive_digest" ]]; then
    exit 0
fi

staging="$(mktemp -d "$package_root/ios/$framework_name.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
tar -xJf "$archive" -C "$staging"
printf '%s\n' "$archive_digest" > "$staging/$framework_name/$digest_file_name"
rm -rf "$framework"
mv "$staging/$framework_name" "$framework"
