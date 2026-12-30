#!/bin/bash
# smoke.sh - start the image with empty volumes and check that SmartHomeNG comes up cleanly
#
# Usage: tests/smoke.sh <image> [<scenario>]
#        scenario: directory like tests/scenarios/my-plugins with
#          etc/                  copied to /mnt/conf/etc, every section of etc/plugin.yaml must be initialized
#          known-log-errors.txt  additional accepted log lines
# Env:   TIMEOUT          seconds to wait for the startup (default 180)
#        SMARTVISU        1 = clone smartVISU into the html volume (default 1)
#        KEEP             1 = keep container and volumes for debugging (default 0)
#        DOCKER_RUN_ARGS  additional arguments for docker run, e.g. "--user 1000:1000"
set -euo pipefail

IMAGE="${1:?usage: $0 <image> [<scenario>]}"
SCENARIO="${2:-}"
TIMEOUT="${TIMEOUT:-180}"
SMARTVISU="${SMARTVISU:-1}"
KEEP="${KEEP:-0}"
read -ra RUN_ARGS <<< "${DOCKER_RUN_ARGS:-}"

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="$(mktemp -d)"
NAME="shng-smoke-$$"
LOG="$WORK_DIR/mnt/data/log/smarthome-details.log"
INIT_DONE="SmartHomeNG initialization finished"
ERROR_PATTERN="Traceback|CRITICAL|Exception|ModuleNotFoundError|ImportError|ERROR"

_print() { echo -e "\033[1;34mSMOKE:\033[0m $*"; }
_fail() { echo -e "\033[1;31mSMOKE FAILED:\033[0m $*"; exit 1; }

# collapsible output on GitHub, plain headline elsewhere
_group() { if [ "${GITHUB_ACTIONS:-}" ]; then echo "::group::$*"; else echo "=== $* ==="; fi; }
_endgroup() { if [ "${GITHUB_ACTIONS:-}" ]; then echo "::endgroup::"; fi; }

_show_logs() {
  _group "docker logs"
  docker logs "$NAME" 2>&1 || true
  _endgroup
  _group "smarthome-details.log"
  cat "$LOG" 2>/dev/null || echo "(no log file)"
  _endgroup
}

_cleanup() {
  if [ "$KEEP" = "1" ]; then
    _print "Keeping container $NAME and volumes in $WORK_DIR"
    return
  fi
  docker rm -f "$NAME" > /dev/null 2>&1 || true
  # files in the volumes belong to the container user, so remove them from inside a container
  docker run --rm --entrypoint rm -v "$WORK_DIR:/work" "$IMAGE" -rf /work/mnt /work/html > /dev/null 2>&1 || true
  rm -rf "$WORK_DIR"
}
trap _cleanup EXIT

# --- start ---------------------------------------------------------------------
mkdir -p "$WORK_DIR/mnt" "$WORK_DIR/html"
if [ "$SMARTVISU" = "1" ]; then
  _print "Clone smartVISU"
  git clone --quiet --depth 1 https://github.com/Martin-Gleiss/smartvisu.git "$WORK_DIR/html/smartvisu"
fi
if [ "$SCENARIO" ]; then
  _print "Use scenario $SCENARIO"
  mkdir -p "$WORK_DIR/mnt/conf"
  cp -r "$SCENARIO/etc" "$WORK_DIR/mnt/conf/"
  # default logging, plus the INFO message "Initialized plugin ..." checked below
  docker run --rm -i --user "$(id -u):$(id -g)" -v "$WORK_DIR/mnt/conf/etc:/out" --entrypoint python3 "$IMAGE" - <<'EOF'
from ruamel.yaml import YAML
yaml = YAML()
with open('/usr/local/smarthome/templates/logging.yaml.default') as file:
    conf = yaml.load(file)
conf['loggers']['lib.plugin'] = {'level': 'INFO'}
with open('/out/logging.yaml', 'w') as file:
    yaml.dump(conf, file)
EOF
fi
# writable for any container user: without root (DOCKER_RUN_ARGS="--user ...") the entrypoint does no chown
chmod -R a+rwX "$WORK_DIR/mnt" "$WORK_DIR/html"

_print "Start $IMAGE ${RUN_ARGS[*]}"
docker run -d --name "$NAME" \
  -v "$WORK_DIR/mnt:/mnt" \
  -v "$WORK_DIR/html:/mnt/html" \
  "${RUN_ARGS[@]}" \
  "$IMAGE" > /dev/null

# --- wait for initialization ---------------------------------------------------
_print "Wait up to ${TIMEOUT}s for SmartHomeNG"
SECONDS=0
until grep -qF "$INIT_DONE" "$LOG" 2>/dev/null; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" != "true" ]; then
    _show_logs
    _fail "container stopped before initialization finished"
  fi
  if [ "$SECONDS" -ge "$TIMEOUT" ]; then
    _show_logs
    _fail "initialization not finished within ${TIMEOUT}s"
  fi
  sleep 2
done
_print "Initialization finished after ${SECONDS}s"
_show_logs

# --- volume layout -------------------------------------------------------------
# SmartHomeNG creates the config structure itself (config_etc), the log proves --var_dir
_print "Check volume layout"
for path in etc/items etc/logics etc/scenes etc/functions etc/structs etc/logging.yaml; do
  [ -e "$WORK_DIR/mnt/conf/$path" ] || _fail "/mnt/conf/$path missing"
done

# --- plugins of the scenario ---------------------------------------------------
if [ "$SCENARIO" ]; then
  _print "Check plugins"
  for section in $(grep -oE '^[A-Za-z0-9_]+:' "$SCENARIO/etc/plugin.yaml" | tr -d :); do
    if grep -qE "Initialized plugin '[^']+' (instance '[^']*' )?from section '$section'" "$LOG"; then
      echo "  $section: initialized"
    else
      grep -F "$section" "$LOG" || true
      _fail "plugin section '$section' not initialized"
    fi
  done
fi

# --- admin interface -----------------------------------------------------------
# any HTTP answer below 500 means the web server is up (the admin may require a login)
_print "Check admin interface"
docker exec -i "$NAME" python3 - <<'EOF' || _fail "admin interface not reachable"
import sys, time, urllib.error, urllib.request

url = 'http://localhost:8383/admin/'
for attempt in range(10):
    try:
        code = urllib.request.urlopen(url, timeout=10).status
    except urllib.error.HTTPError as e:
        code = e.code
    except OSError as e:
        print(f'{url} -> {e}')
        time.sleep(3)
        continue
    print(f'{url} -> HTTP {code}')
    sys.exit(0 if code < 500 else 1)
sys.exit(1)
EOF

# --- errors in log -------------------------------------------------------------
_print "Check log for errors"
ERRORS="$(grep -E -- "$ERROR_PATTERN" "$LOG" || true)"
ALLOWED="$(cat "$TESTS_DIR/known-log-errors.txt" ${SCENARIO:+"$SCENARIO/known-log-errors.txt"}   | grep -vE '^[[:space:]]*(#|$)' || true)"
if [ -n "$ERRORS" ] && [ -n "$ALLOWED" ]; then
  ERRORS="$(grep -vE -f <(echo "$ALLOWED") <<< "$ERRORS" || true)"
fi
if [ -n "$ERRORS" ]; then
  echo "$ERRORS"
  _fail "errors in smarthome-details.log (accept known ones in tests/known-log-errors.txt or the scenario)"
fi

_print "OK"
