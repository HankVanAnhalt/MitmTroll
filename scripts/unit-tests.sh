#!/bin/sh
# Runs the unit tests with the Command Line Tools, which Homebrew builds with too.
#
#   scripts/unit-tests.sh
#
# The build folder and the module cache are new each time. With Swift's shared module
# cache, which other builds use too (e.g. an editor's, with Xcode's toolchain), the Command
# Line Tools can fail to find Swift Testing's macros ("plugin for module 'TestingMacros'
# not found").
set -eu
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --scratch-path "$work" \
  -Xswiftc -module-cache-path -Xswiftc "$work/module-cache"
