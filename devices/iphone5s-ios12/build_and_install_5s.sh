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
if [[ ! -f "$THEOS/makefiles/common.mk" ]]; then
  echo "Theos missing at $THEOS. Run bash tools/setup_ubuntu.sh first." >&2
  exit 1
fi
if [[ "$PACKAGE_ONLY" == 0 ]]; then ms_device_require; fi
# Files copied from /mnt/d can carry mode 777; dpkg rejects an executable/writable control directory.
find layout app -type d -exec chmod 755 {} +
find layout app -type f -exec chmod 644 {} +
chmod +x layout/DEBIAN/postinst layout/DEBIAN/prerm
make clean
make package FINALPACKAGE=1
DEB="$(find packages -maxdepth 1 -name '*.deb' -printf '%T@ %p\n' | sort -nr | head -n1 | cut -d' ' -f2-)"
[[ -n "$DEB" ]] || { echo "No .deb produced" >&2; exit 1; }
echo "==> $DEB"
[[ "$PACKAGE_ONLY" == 1 ]] && exit 0
ms_device_ssh_commands
"${SCP[@]}" "$DEB" "${DEVICE_USER}@${DEVICE_IP}:/tmp/msgsender-5s.deb"
"${SSH[@]}" "${DEVICE_USER}@${DEVICE_IP}" 'dpkg -i /tmp/msgsender-5s.deb'
echo "Installed. Run bash devices/iphone5s-ios12/verify_5s.sh; Messages app need not be open."
