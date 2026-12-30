#!/bin/bash
# entrypoint.sh - prepare the volumes and start SmartHomeNG as user smarthome
#
# Directories and default config files are created by SmartHomeNG itself
# (lib/smarthome.py, templates/*.default), this script only handles the container specific parts.

PATH_SHNG=/usr/local/smarthome
PATH_CONF=/mnt/conf    # --config_dir
PATH_DATA=/mnt/data    # --var_dir
PATH_HTML=/mnt/html    # smartVISU
DIRS_USER_CONF="items logics scenes functions structs"
USER_SHNG="smarthome:smarthome"
USER_WWW="smarthome:www-data"

_print() { echo -e "\033[1;33mSHNG-PREPAIR:\033[0m $*"; }

# print the value of an ID variable (PUID, ...) if it is set to a positive integer
_id() { # <variable name>
  local value="${!1:-}"
  [ -z "$value" ] && return 1
  if [ "${value//[0-9]}" ]; then
    _print "ERR: $1 has to be an integer." >&2
    return 1
  fi
  [ "$value" -gt 0 ] && echo "$value"
}

# the image contains a .not_mounted file in each volume directory, a mounted volume hides it
_check_mounted() { # <directory> <description>
  if [ -f "$1/.not_mounted" ]; then
    _print "WARN: $1 not mounted. $2 will not be permanent!"
  fi
}

if [ "${EUID:-$(id -u)}" != "0" ]; then
  _print "WARN: Start this Container as root to achieve full feature set."
  USER_SHNG=""
fi

_print "Prepare Volumes"
_check_mounted "$PATH_CONF" "Config files"
_check_mounted "$PATH_DATA" "Data files (logs, databases, backups)"

# needed if the volume is mounted to /mnt as a whole
mkdir -p "$PATH_CONF/etc" "$PATH_DATA" "$PATH_HTML"

# migrate config directories of SmartHomeNG < 2.0 to the new layout below etc/
for i in $DIRS_USER_CONF; do
  if [ -d "$PATH_CONF/$i" ]; then
    if [ -e "$PATH_CONF/etc/$i" ]; then
      _print "ERR: Both $PATH_CONF/$i and $PATH_CONF/etc/$i exist; resolve the conflict before starting."
      exit 1
    fi
    if ! mv "$PATH_CONF/$i" "$PATH_CONF/etc/$i"; then
      _print "ERR: Could not migrate $PATH_CONF/$i to $PATH_CONF/etc/$i."
      exit 1
    fi
    _print "Migrated $i directory to $PATH_CONF/etc/$i"
  fi
done

if [ "$USER_SHNG" ]; then
  # adjust user and groups
  if uid="$(_id PUID)"; then usermod -ou "$uid" "${USER_SHNG%:*}"; fi
  if gid="$(_id PGID)"; then groupmod -og "$gid" "${USER_SHNG#*:}"; fi
  if gid="$(_id WWW_GID)"; then
    usermod -aG "$gid" "${USER_SHNG%:*}"
    USER_WWW="${USER_WWW%:*}:$gid"
  fi
  if gid="$(_id ADD_GID)"; then usermod -aG "$gid" "${USER_SHNG%:*}"; fi

  # ownership of the volumes
  if [ "${SKIP_CHOWN_CONF:-}" != "1" ]; then
    chown -R "$USER_SHNG" "$PATH_CONF"
  fi

  if [ "${SKIP_CHOWN_DATA:-}" != "1" ]; then
    chown -R "$USER_SHNG" "$PATH_DATA"
  fi

  if [ "${SKIP_CHOWN_HTML:-}" != "1" ]; then
    chown -R "$USER_WWW" "$PATH_HTML"
    find "$PATH_HTML" -type d -exec chmod g+rwsx {} +
    find "$PATH_HTML" -type f -exec chmod g+r {} +
    find "$PATH_HTML" -name '*.ini' -exec chmod g+rw {} +
    find "$PATH_HTML" -name '*.var' -exec chmod g+rw {} +
  fi
fi

# start SmartHomeNG
cd "$PATH_SHNG"
if [ "$USER_SHNG" ]; then
  exec gosu "$USER_SHNG" /shng_wrapper.sh --config_dir "$PATH_CONF" --var_dir "$PATH_DATA" "$@"
else
  exec /shng_wrapper.sh --config_dir "$PATH_CONF" --var_dir "$PATH_DATA" "$@"
fi
