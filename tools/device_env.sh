#!/usr/bin/env bash
# Shared by build and diagnostic scripts. Shell variables override the local .env file.
: "${MS_DEVICE_DIR:?Source a device-specific device_env.sh wrapper first}"
MS_DEVICE_ENV_FILE="${DEVICE_ENV_FILE:-$MS_DEVICE_DIR/.env}"
MS_DEVICE_ENV_KEYS=(DEVICE_IP DEVICE_PORT DEVICE_USER DEVICE_PASS DEVICE_SUDO_PASS DEVICE_INSTALL THEOS)
declare -A MS_DEVICE_OVERRIDES=()
for key in "${MS_DEVICE_ENV_KEYS[@]}"; do
  if [[ -v "$key" ]]; then MS_DEVICE_OVERRIDES["$key"]="${!key}"; fi
done
if [[ -f "$MS_DEVICE_ENV_FILE" ]]; then
  # .env is a trusted, local Bash file (supports quoted passwords and paths).
  source "$MS_DEVICE_ENV_FILE"
fi
for key in "${!MS_DEVICE_OVERRIDES[@]}"; do export "$key=${MS_DEVICE_OVERRIDES[$key]}"; done
export DEVICE_IP="${DEVICE_IP:-}" DEVICE_PORT="${DEVICE_PORT:-22}"
export DEVICE_USER="${DEVICE_USER:-$MS_DEVICE_DEFAULT_USER}" DEVICE_PASS="${DEVICE_PASS:-}"

ms_device_require() {
  if [[ -z "$DEVICE_IP" || "$DEVICE_IP" == -* || "$DEVICE_IP" == *[[:space:]]* ]]; then
    echo "请在 $MS_DEVICE_ENV_FILE 设置 DEVICE_IP（参考 .env.example）。" >&2
    return 1
  fi
  if [[ ! "$DEVICE_PORT" =~ ^[0-9]+$ ]]; then
    echo "DEVICE_PORT 必须是数字。" >&2
    return 1
  fi
}

ms_device_ssh_commands() {
  SSH=(ssh -p "$DEVICE_PORT" -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
  SCP=(scp -P "$DEVICE_PORT" -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
  # Ubuntu 18.04's OpenSSH 7.6 already uses legacy SCP and does not support -O.
  if ssh -V 2>&1 | grep -Eq 'OpenSSH_(9\.|[1-9][0-9]\.)'; then SCP+=(-O); fi
  if [[ -n "$DEVICE_PASS" ]] && command -v sshpass >/dev/null 2>&1; then
    export SSHPASS="$DEVICE_PASS"
    SSH=(sshpass -e "${SSH[@]}")
    SCP=(sshpass -e "${SCP[@]}")
  fi
}
