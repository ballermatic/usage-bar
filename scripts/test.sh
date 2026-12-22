#!/bin/bash
# Run provider regression tests with only Apple's Command Line Tools installed.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -parse-as-library Sources/usage-bar/Providers.swift Sources/usage-bar/Icons.swift Tests/usage-bar-tests/codex-tests.swift -o "$scratch/codex-tests"
"$scratch/codex-tests" "$@"
