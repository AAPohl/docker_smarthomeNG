#!/bin/bash
# report.sh - print size information about the image as markdown
#
# The CI appends the output to $GITHUB_STEP_SUMMARY, so every build documents its image size.
# Usage: tests/report.sh <image>
set -euo pipefail

IMAGE="${1:?usage: $0 <image>}"

# biggest entries of the given paths (globs are expanded inside the image)
_du() { # <title> <paths>
  echo "### $1"
  echo '```'
  docker run --rm --entrypoint sh "$IMAGE" -c "du -sh $2 2>/dev/null | sort -rh | head -n 20"
  echo '```'
}

SIZE="$(docker image inspect -f '{{.Size}}' "$IMAGE")"

echo "## Image report: \`$IMAGE\`"
echo
echo "**Size:** $(awk -v s="$SIZE" 'BEGIN { printf "%.0f MB", s / 1000 / 1000 }')"
echo
echo "### Layers (without empty ones)"
echo '```'
docker history --no-trunc --format '{{.Size}}\t{{.CreatedBy}}' "$IMAGE" \
  | awk -F'\t' '$1 != "0B"' | cut -c1-150
echo '```'
_du "Overview" "/usr/local/lib/* /usr/local/smarthome /usr/lib /usr/share /var"
_du "Python packages (top 20)" "/usr/local/lib/python3*/site-packages/*"
_du "Plugins (top 20)" "/usr/local/smarthome/plugins/*"
