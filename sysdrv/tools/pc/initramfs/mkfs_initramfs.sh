#!/bin/bash

# source files
src=$1
# generate image
dst=$2

err_handler() {
	ret=$?
	[ "$ret" -eq 0 ] && return

	msg_error "Running ${FUNCNAME[1]} failed!"
	msg_error "exit code $ret from line ${BASH_LINENO[0]}:"
	msg_info "    $BASH_COMMAND"
	exit $ret
}

trap 'err_handler' ERR
if [ -z "${dst:-}" ] || [ ! -d "${src:-}" ]; then
	echo "command format: $(basename "$0") <source> <dest image>" >&2
	exit 1
fi

if ! command -v cpio >/dev/null 2>&1; then
	echo "$(basename "$0") NOT found cpio" >&2
	echo "$(basename "$0") Please install cpio firstly !!!" >&2
	exit 1
fi
# package rootfs in cpio
(cd "$src" && find . | cpio --quiet -o -H newc >"$dst")
