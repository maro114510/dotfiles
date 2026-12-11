#!/bin/bash
# Creates the LaunchAgent's log directory, owner-only because the logs carry a login token, before launchd writes to it.
# Stops loaded services when this Mac has not opted in to shared-account execution.
set -uo pipefail
umask 077
state_dir="${XDG_STATE_HOME:-${HOME}/.local/state}/dsh-web"
mkdir -p "${state_dir}" 2>/dev/null && chmod 700 "${state_dir}" 2>/dev/null || true
dsh_home="${DSH_HOME:-${HOME}/.dsh}"
[ ! -f "${dsh_home}/web-allow-same-uid" ] || exit 0
command -v launchctl >/dev/null 2>&1 || exit 0

status=0
for label in local.dsh-web-login local.dsh-web; do
  service="gui/$(id -u)/${label}"
  if launchctl print "${service}" >/dev/null 2>&1; then
    launchctl bootout "${service}" || status=1
  fi
done
exit "${status}"
