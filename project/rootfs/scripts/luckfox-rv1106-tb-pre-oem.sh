#!/bin/bash

# The Thunder Boot fastboot image maps the erofs rootfs into a fixed 20 MiB
# ramdisk window declared by the fastboot board DTS (ramdisk_r). Keep the
# legacy busybox rootfs inside that limit by dropping debug tools and audio
# models that the standalone board firmware does not ship anyway.

lf_rm() {
	local path
	for path in "$@"; do
		[ -e "$path" ] || [ -L "$path" ] || continue
		rm -rf "$path"
	done
}

lf_rm \
	"$RK_PROJECT_PACKAGE_ROOTFS_DIR"/bin/gdb* \
	"$RK_PROJECT_PACKAGE_ROOTFS_DIR"/usr/bin/gdb* \
	"$RK_PROJECT_PACKAGE_ROOTFS_DIR"/usr/bin/adbd \
	"$RK_PROJECT_PACKAGE_ROOTFS_DIR"/lib/libstdc++.so.6.0.25-gdb.py

lf_rm "$RK_PROJECT_PACKAGE_OEM_DIR"/usr/share/vqefiles/*
