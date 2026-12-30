#!/bin/bash
# verify-versions.sh - check that the SmartHomeNG versions set in the Dockerfile exist upstream
#
# Runs in seconds, so a typo in a version fails before the (long) image build starts.
# Usage: tests/verify-versions.sh [Dockerfile]
set -euo pipefail

DOCKERFILE="${1:-Dockerfile}"
REPO_CORE="https://github.com/smarthomeNG/smarthome.git"
REPO_PLGN="https://github.com/smarthomeNG/plugins.git"

# default value of a build ARG, e.g. SHNG_VER_CORE="v2.0.0" -> v2.0.0
_arg() { sed -nE "s/.*\b$1=\"?([A-Za-z0-9._/-]+).*/\1/p" "$DOCKERFILE" | head -n1; }

# all release tags of a repository, oldest first
_tags() { git ls-remote --tags --refs "$1" | sed 's#.*refs/tags/##' | grep -E '^v[0-9]' | sort -V; }

_check() { # <ARG name> <repository>
  local name=$1 repo=$2 ref latest
  ref="$(_arg "$name")"
  if [ -z "$ref" ]; then
    echo "ERR: $name not found in $DOCKERFILE"
    return 1
  fi
  if ! git ls-remote --exit-code "$repo" "refs/tags/$ref" "refs/heads/$ref" > /dev/null; then
    echo "ERR: $name=$ref is neither a tag nor a branch in $repo"
    echo "     latest tags: $(_tags "$repo" | tail -n5 | tr '\n' ' ')"
    return 1
  fi
  latest="$(_tags "$repo" | tail -n1)"
  echo "OK:  $name=$ref (latest tag: $latest)"
  if [ "$ref" != "$latest" ]; then
    echo "::notice title=Update available::$name=$ref, latest tag is $latest"
  fi
}

RC=0
_check SHNG_VER_CORE "$REPO_CORE" || RC=1
_check SHNG_VER_PLGN "$REPO_PLGN" || RC=1
exit $RC
