#!/bin/bash
. "$(dirname "$0")/hook-common.sh"

# Remove ModemManager service links.
lf_rm_link "$HOOK_STAGE_ROOTFS/etc/systemd/system/dbus-org.freedesktop.ModemManager1.service"
lf_rm_link "$HOOK_STAGE_ROOTFS/etc/systemd/system/multi-user.target.wants/ModemManager.service"
