#!/usr/bin/env bash
set -euo pipefail

# SVGgh 1.12.1 has no Package.swift. Stage its sources with CocoaPods' flat header layout.
version=1.12.1
sha256=c0181d9121cb091bca4649ba3ada477f5aaba039b1fb776eb7980eafafe56901
root="$(cd "$(dirname "$0")/.." && pwd)"
destination="$root/ios/SwiftPM/SVGgh/Sources"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
curl -fsSL --retry 3 "https://codeload.github.com/GenerallyHelpfulSoftware/SVGgh/tar.gz/refs/tags/v$version" -o SVGgh.tar.gz
echo "$sha256  SVGgh.tar.gz" | shasum -a 256 -c -
tar -xzf SVGgh.tar.gz "SVGgh-$version/SVGgh" "SVGgh-$version/LICENSE"
mkdir -p Sources/include/SVGgh
find "SVGgh-$version/SVGgh" -type f -name '*.h' -exec cp {} Sources/include/SVGgh/ \;
find "SVGgh-$version/SVGgh" -type f -name '*.m' -exec cp {} Sources/ \;
cp "SVGgh-$version/LICENSE" Sources/
rm -rf "$destination"
mv Sources "$destination"
