#!/usr/bin/env bash
set -euo pipefail

CONFIG_NAME="aueb"
CONFIG_FILE="${HOME}/aueb.ovpn"
ACTION="${1:-status}"

notify() {
  local title="$1"
  local body="${2:-}"
  local urgency="${3:-low}"
  if command -v omarchy-notification-send >/dev/null 2>&1; then
    omarchy-notification-send -u "$urgency" -g "󰦝" "$title" "$body" >/dev/null 2>&1 || true
  fi
}

is_config_imported() {
  local list_json=""
  if command -v jq >/dev/null 2>&1 && list_json="$(openvpn3 configs-list --json 2>/dev/null)"; then
    jq -e --arg name "$CONFIG_NAME" '
      to_entries[] | select((.value.name // "") == $name)
    ' >/dev/null 2>&1 <<<"$list_json"
    return $?
  fi

  local list_text=""
  if list_text="$(openvpn3 configs-list 2>/dev/null)"; then
    awk -v target="$CONFIG_NAME" '
      /^[[:space:]]*Name:/ {
        sub(/^[[:space:]]*Name:[[:space:]]*/, "")
        if ($0 == target) found = 1
      }
      /^[[:space:]]*Configuration path:/ { next }
      END { exit found ? 0 : 1 }
    ' <<<"$list_text"
    return $?
  fi

  return 1
}

parse_sessions() {
  local sessions_output="$1"
  awk -v target="$CONFIG_NAME" '
    function flush_block() {
      if (path != "" && cfg == target) {
        s = tolower(status)
        if (s ~ /connected/ && s !~ /disconnected/ && s !~ /connecting/ && s !~ /reconnecting/) {
          st = "connected"
        } else if (s ~ /connecting/ || s ~ /authenticating/ || s ~ /reconnecting/ || s ~ /pending/) {
          st = "connecting"
        } else if (s ~ /paused/) {
          st = "paused"
        } else {
          st = "disconnected"
        }
        print st "\t" path "\t" dev
      }
      path = ""
      cfg = ""
      dev = ""
      status = ""
    }
    /^-{5,}/ {
      flush_block()
      next
    }
    /^[[:space:]]*Path:[[:space:]]*/ {
      flush_block()
      val = $0
      sub(/^[[:space:]]*Path:[[:space:]]*/, "", val)
      sub(/[[:space:]]+$/, "", val)
      path = val
      next
    }
    /Device:/ {
      val = $0
      sub(/.*Device:[[:space:]]*/, "", val)
      sub(/[[:space:]]+$/, "", val)
      dev = val
      next
    }
    /^[[:space:]]*Config name:/ {
      val = $0
      sub(/^[[:space:]]*Config name:[[:space:]]*/, "", val)
      sub(/[[:space:]]*\(.*\)[[:space:]]*$/, "", val)
      sub(/[[:space:]]+$/, "", val)
      cfg = val
      next
    }
    /^[[:space:]]*Status:/ {
      val = $0
      sub(/^[[:space:]]*Status:[[:space:]]*/, "", val)
      sub(/[[:space:]]+$/, "", val)
      status = val
      next
    }
    END {
      flush_block()
    }
  ' <<<"$sessions_output"
}

emit_status() {
  local config_exists="false"
  if [[ -f "$CONFIG_FILE" ]]; then
    config_exists="true"
  fi

  if ! command -v openvpn3 >/dev/null 2>&1; then
    printf '{"state":"unavailable","device":"","imported":false,"configExists":%s}\n' "$config_exists"
    return 0
  fi

  local sessions_output=""
  if ! sessions_output="$(openvpn3 sessions-list 2>/dev/null)"; then
    printf '{"state":"unavailable","device":"","imported":false,"configExists":%s}\n' "$config_exists"
    return 0
  fi

  local imported="false"
  if is_config_imported; then
    imported="true"
  fi

  local best_state="disconnected"
  local best_device=""
  local st="" path="" dev=""
  while IFS=$'\t' read -r st path dev; do
    [[ -z "$st" ]] && continue
    if [[ "$st" == "connected" ]]; then
      best_state="connected"
      best_device="$dev"
      break
    elif [[ "$st" == "connecting" && "$best_state" != "connected" ]]; then
      best_state="connecting"
      best_device="$dev"
    elif [[ "$st" == "paused" && "$best_state" != "connected" && "$best_state" != "connecting" ]]; then
      best_state="paused"
      best_device="$dev"
    fi
  done < <(parse_sessions "$sessions_output")

  # Allow only simple interface names before emitting JSON.
  if [[ ! "$best_device" =~ ^[a-zA-Z0-9_.:-]{1,32}$ ]]; then
    best_device=""
  fi

  printf '{"state":"%s","device":"%s","imported":%s,"configExists":%s}\n' \
    "$best_state" "$best_device" "$imported" "$config_exists"
}

import_config() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Config file not found: $CONFIG_FILE" >&2
    notify "AUEB VPN" "Missing config file: ~/aueb.ovpn" "critical"
    exit 1
  fi
  echo "Importing OpenVPN3 config '$CONFIG_NAME' from $CONFIG_FILE..."
  openvpn3 config-import --config "$CONFIG_FILE" --name "$CONFIG_NAME" --persistent
}

cmd_connect() {
  if ! is_config_imported; then
    import_config
  else
    echo "Config '$CONFIG_NAME' is already imported (skipping duplicate import)."
  fi

  echo "Starting OpenVPN3 session '$CONFIG_NAME'..."
  if openvpn3 session-start --config "$CONFIG_NAME"; then
    notify "AUEB VPN" "Connected" "low"
  else
    local code=$?
    if (( code != 130 )); then
      notify "AUEB VPN" "Failed to connect (exit $code)" "critical"
    fi
    exit "$code"
  fi
}

cmd_disconnect() {
  local sessions_output=""
  if ! sessions_output="$(openvpn3 sessions-list 2>/dev/null)"; then
    notify "AUEB VPN" "Failed to list OpenVPN3 sessions" "critical"
    exit 1
  fi

  local found_active=0
  local failed=0
  local st="" path="" dev=""
  while IFS=$'\t' read -r st path dev; do
    if [[ "$st" == "connected" || "$st" == "connecting" || "$st" == "paused" ]]; then
      if [[ "$path" =~ ^/net/openvpn/v3/sessions/[a-zA-Z0-9_-]+$ ]]; then
        found_active=1
        echo "Disconnecting session $path..."
        if ! openvpn3 session-manage --path "$path" --disconnect; then
          failed=1
        fi
      fi
    fi
  done < <(parse_sessions "$sessions_output")

  if (( found_active == 0 )); then
    # Fall back to config-name disconnect in case session list format changes unexpectedly.
    if openvpn3 session-manage --config "$CONFIG_NAME" --disconnect; then
      notify "AUEB VPN" "Disconnected" "low"
      return 0
    fi
    notify "AUEB VPN" "No active session to disconnect" "low"
    return 0
  fi

  if (( failed != 0 )); then
    notify "AUEB VPN" "Failed to disconnect one or more sessions" "critical"
    exit 1
  fi

  notify "AUEB VPN" "Disconnected" "low"
}

cmd_reimport() {
  import_config
  notify "AUEB VPN" "Config imported: $CONFIG_NAME" "low"
}

case "$ACTION" in
  status)
    emit_status
    ;;
  connect)
    cmd_connect
    ;;
  disconnect)
    cmd_disconnect
    ;;
  reimport)
    cmd_reimport
    ;;
  *)
    echo "Usage: $0 {status|connect|disconnect|reimport}" >&2
    exit 2
    ;;
esac
