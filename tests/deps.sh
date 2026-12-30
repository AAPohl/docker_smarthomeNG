#!/bin/bash
# deps.sh - check the installed Python packages inside the image
#
#   1. pip check          - are the installed packages consistent with each other?
#   2. ldd on all *.so    - are all shared libraries of compiled packages available?
#   3. import everything  - can every installed package actually be imported?
#
# Modules listed in tests/import-skip.txt are not imported.
# Usage: tests/deps.sh <image>
set -euo pipefail

IMAGE="${1:?usage: $0 <image>}"
TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"

# module names without comments and empty lines
mapfile -t SKIP < <(sed 's/#.*//' "$TESTS_DIR/import-skip.txt" | awk 'NF { print $1 }')

docker run --rm -i -w /tmp --entrypoint python3 "$IMAGE" \
  - "${SKIP[@]}" < "$TESTS_DIR/check_deps.py"
