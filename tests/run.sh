#!/bin/sh
# Runs ONLY in GitHub Actions (nothing compiles on the Mac).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -swift-version 5 -o build/restarts_test app/Restarts.swift app/Screens.swift app/OneOfThree.swift tests/main.swift -framework AppKit
./build/restarts_test
