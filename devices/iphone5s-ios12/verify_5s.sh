#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/device_env.sh"
ms_device_require
ms_device_ssh_commands
case "${1:-}" in
  log) "${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" 'tail -f /var/mobile/Library/Logs/MsgSender.log'; exit ;;
  self-test) "${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" '/usr/bin/msgsender-events --self-test'; exit ;;
  "") ;;
  *) echo "Usage: $0 [log|self-test]" >&2; exit 1 ;;
esac
"${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" zsh -s <<'REMOTE'
set +e
echo '== iOS12 file event service =='
launchctl list | grep -E 'com.msgsender.events|com.msgsender.daemon'
ps -axc | grep -E 'msgsender-events|msgsenderd'
ls -l /usr/bin/msgsender-events /Library/LaunchDaemons/com.msgsender.events.plist
echo '== SMS database and WAL =='
ls -l /var/mobile/Library/SMS/sms.db*
echo '== Status: expect file events, no polling =='
cat /var/mobile/Library/Caches/MsgSender/status.json
echo
echo '== Durable event queue =='
ls -l /var/mobile/Library/Caches/MsgSender/events.plist
echo '== Service errors =='
tail -n 15 /var/mobile/Library/Logs/MsgSenderEvents.err
echo 'Send one SMS after a long screen-off period; check lastEventAt, cursor and webhook latency.'
echo 'No updates while idle is normal; Messages app need not be open.'
REMOTE
