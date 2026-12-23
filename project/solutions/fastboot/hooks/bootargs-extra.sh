#!/bin/bash
# Fastboot needs the partition table in bootargs because its kernel cmdline is
# not populated by the generic rootfs partition logic.
[ -n "${HOOK_PARTITION_ARGS:-}" ] && printf '%s\n' "$HOOK_PARTITION_ARGS"
