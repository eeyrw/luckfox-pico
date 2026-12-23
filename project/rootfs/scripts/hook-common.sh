#!/bin/bash
# Shared helpers for rootfs/OEM/userdata packaging hooks.

lf_rm() {
	local file
	for file in "$@"; do
		if [ -e "$file" ] || [ -L "$file" ]; then
			echo "Deleting: $file"
			rm -rf "$file"
		fi
	done
}

lf_rm_link() {
	local link
	for link in "$@"; do
		if [ -L "$link" ]; then
			echo "Deleting: $link"
			rm -rf "$link"
		fi
	done
}
