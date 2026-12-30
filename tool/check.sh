#!/usr/bin/env bash
# Runs every check that a change must pass. CI runs this script too.
set -euo pipefail
cd "$(dirname "$0")/.."
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run den test .
dart test
