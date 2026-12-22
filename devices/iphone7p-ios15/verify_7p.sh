#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/device_env.sh"
ms_device_require
ms_device_ssh_commands
case "${1:-}" in
  log) "${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" 'tail -f /var/mobile/Library/Logs/MsgSender.log'; exit ;;
  self-test) "${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" '/var/jb/usr/bin/msgsender-events --self-test'; exit ;;
  "") ;;
  *) echo "Usage: $0 [log|self-test]" >&2; exit 1 ;;
esac
"${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" /var/jb/usr/bin/bash -s <<'REMOTE'
set +e
export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/usr/bin:/bin:/usr/sbin:/sbin
echo '== Rootless event service =='
readlink /var/jb
ps -axc | grep -E 'msgsender-events|msgsenderd'
ls -l /var/jb/usr/bin/msgsender-events /var/jb/Library/LaunchDaemons/com.msgsender.events.plist
echo '== SMS database and WAL =='
ls -l /var/mobile/Library/SMS/sms.db*
echo '== Status: expect version 2.2.1, vnode events, no polling =='
cat /var/mobile/Library/Caches/MsgSender/status.json
echo
echo '== Durable queue =='
ls -l /var/mobile/Library/Caches/MsgSender/events.plist
echo '== Service errors =='
tail -n 15 /var/mobile/Library/Logs/MsgSenderEvents.err
echo 'Idle status need not update; test one real SMS after a long screen-off period.'
REMOTE
