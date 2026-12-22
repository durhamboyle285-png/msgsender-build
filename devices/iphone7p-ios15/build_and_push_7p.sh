#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source ./device_env.sh
PACKAGE_ONLY=0
case "${1:-}" in
  --package-only) PACKAGE_ONLY=1 ;;
  "") ;;
  *) echo "Usage: $0 [--package-only]" >&2; exit 1 ;;
esac
export THEOS="${THEOS:-$HOME/theos}"
[[ -f "$THEOS/makefiles/common.mk" ]] || { echo "Theos missing: $THEOS" >&2; exit 1; }
[[ -d "$THEOS/vendor/mod/rootless" ]] || { echo 'Theos rootless module is required.' >&2; exit 1; }
if [[ "$PACKAGE_ONLY" == 0 ]]; then ms_device_require; fi
find layout app -type d -exec chmod 755 {} +
find layout app -type f -exec chmod 644 {} +
chmod +x layout/DEBIAN/postinst layout/DEBIAN/prerm
make clean
make package FINALPACKAGE=1
DEB="$(find packages -maxdepth 1 -name '*.deb' -printf '%T@ %p\n' | sort -nr | head -n1 | cut -d' ' -f2-)"
[[ -n "$DEB" ]] || { echo 'No .deb produced' >&2; exit 1; }
[[ "$(dpkg-deb -f "$DEB" Architecture)" == iphoneos-arm64 ]] || { echo 'Wrong rootless package architecture' >&2; exit 1; }
echo "==> $DEB"
[[ "$PACKAGE_ONLY" == 1 ]] && exit 0
ms_device_ssh_commands
TARGET="${DEVICE_USER}@${DEVICE_IP}"
"${SCP[@]}" "$DEB" "$TARGET:/var/mobile/Media/msgsender-7p.deb"
if [[ "${DEVICE_INSTALL:-1}" == 0 ]]; then
  echo 'Uploaded /var/mobile/Media/msgsender-7p.deb; open it in Sileo to install.'
  exit 0
fi
if [[ "$DEVICE_USER" == root ]]; then
  "${SSH[@]}" "$TARGET" '/var/jb/usr/bin/dpkg -i /var/mobile/Media/msgsender-7p.deb'
elif [[ -n "${DEVICE_SUDO_PASS:-$DEVICE_PASS}" ]]; then
  # Password goes through stdin, never in the SSH command or process arguments.
  printf '%s\n' "${DEVICE_SUDO_PASS:-$DEVICE_PASS}" | "${SSH[@]}" "$TARGET" \
    "/var/jb/usr/bin/sudo -S -p '' /var/jb/usr/bin/dpkg -i /var/mobile/Media/msgsender-7p.deb"
else
  "${SSH[@]}" -t "$TARGET" '/var/jb/usr/bin/sudo /var/jb/usr/bin/dpkg -i /var/mobile/Media/msgsender-7p.deb'
fi
echo 'Installed. Reopen MsgSender; run bash devices/iphone7p-ios15/verify_7p.sh.'
