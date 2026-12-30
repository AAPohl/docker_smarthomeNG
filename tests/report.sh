#!/bin/bash
# report.sh - print size information about the image as markdown
#
# The CI appends the output to $GITHUB_STEP_SUMMARY, so every build documents its image size.
# Usage: tests/report.sh <image>
set -euo pipefail

IMAGE="${1:?usage: $0 <image>}"
TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"

# output of a shell command inside the image as code block
_run() { # <title> <command>
  echo "### $1"
  echo '```'
  docker run --rm --entrypoint sh "$IMAGE" -c "$2"
  echo '```'
}

# biggest entries of the given paths (globs are expanded inside the image)
_du() { # <title> <paths>
  _run "$1" "du -sh $2 2>/dev/null | sort -rh | head -n 20"
}

_mb() { awk '{ printf "%.0f MB", $1 / 1000 / 1000 }'; }

# docker history prints sizes like 16.4kB, 605MB, 1.2GB
LAYERS="$(docker history --format '{{.Size}}' "$IMAGE" | awk '
  { unit = $1; sub(/^[0-9.]+/, "", unit)
    factor = unit == "kB" ? 1e3 : unit == "MB" ? 1e6 : unit == "GB" ? 1e9 : 1
    sum += ($1 + 0) * factor }
  END { print sum }' | _mb)"

echo "## Image report: \`$IMAGE\`"
echo
echo "| | Size |"
echo "|---|---|"
echo "| \`docker image inspect\` (compressed with the containerd image store) | $(docker image inspect -f '{{.Size}}' "$IMAGE" | _mb) |"
echo "| Sum of all layers (uncompressed) | $LAYERS |"
echo "| Files in the image (\`du -x /\`) | $(docker run --rm --entrypoint du "$IMAGE" -sxb / | _mb) |"
echo
echo "Layers sum minus files = data stored twice, because a later layer overwrites it."
echo
echo "### Layers (without empty ones)"
echo '```'
docker history --no-trunc --format '{{.Size}}\t{{.CreatedBy}}' "$IMAGE" \
  | awk -F'\t' '$1 != "0B"' | cut -c1-150
echo '```'
_du "Overview" "/usr/local/lib/* /usr/local/smarthome /usr/lib /usr/share /var"
_du "Python packages (top 20)" "/usr/local/lib/python3*/site-packages/*"
_du "SmartHomeNG" "/usr/local/smarthome/*"
_du "Plugins (top 20)" "/usr/local/smarthome/plugins/*"
_run "Plugins: old versions (_pv_*) and __pycache__" \
  "printf 'old plugin versions: '; du -sch /usr/local/smarthome/plugins/*/_pv_* 2>/dev/null | tail -n1;
   printf '__pycache__ total:   '; find / -xdev -name __pycache__ -type d -prune -exec du -sb {} + | awk '{ s += \$1 } END { printf \"%.0fM\n\", s / 1e6 }'"
echo
echo "### Cost per plugin (Python packages)"
echo
docker run --rm -i --entrypoint python3 "$IMAGE" - < "$TESTS_DIR/plugin_cost.py"
