#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
swiftc -swift-version 5 OpenParsec/StreamViewport.swift Tests/StreamViewportTests.swift -o "$test_dir/viewport-tests"
"$test_dir/viewport-tests"
swiftc -swift-version 5 OpenParsec/DesktopLayout.swift Tests/DesktopLayoutTests.swift -o "$test_dir/desktop-tests"
"$test_dir/desktop-tests"
