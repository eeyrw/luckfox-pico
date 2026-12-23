#!/bin/bash

# The Thunder Boot fastboot image maps the erofs rootfs into a fixed 20 MiB
# ramdisk window declared by the fastboot board DTS (ramdisk_r). Keep the
# legacy busybox rootfs inside that limit by dropping debug tools and audio
# models that the standalone board firmware does not ship anyway.

. "${HOOK_PROJECT_DIR}/rootfs/scripts/hook-common.sh"

lf_rm \
	"$HOOK_STAGE_ROOTFS"/bin/gdb* \
	"$HOOK_STAGE_ROOTFS"/usr/bin/gdb* \
	"$HOOK_STAGE_ROOTFS"/usr/bin/adbd \
	"$HOOK_STAGE_ROOTFS"/lib/libstdc++.so.6.0.25-gdb.py

lf_rm "$HOOK_STAGE_OEM"/usr/share/vqefiles/*
