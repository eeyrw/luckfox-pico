#!/bin/bash
# Query partition information from RK_PARTITION_CMD_IN_ENV.
# Usage:
#   get_part_info.sh [PART_NUM|PART_SIZE|PART_OFFSET] <partition_def> <part_name> [emmc]

SCRIPT_DIR=$(cd "$(dirname "$(realpath "$0")")" && pwd)
source "$SCRIPT_DIR/partition_common.sh"

C_RED="\e[1;31m"
C_GREEN="\e[1;32m"
C_YELLOW="\e[1;33m"
C_NORMAL="\e[0;39m"

function msg_info() {
	echo -e "${C_GREEN}[$(basename "$0"):info] $1${C_NORMAL}" >&2
}

function msg_error() {
	echo -e "${C_RED}[$(basename "$0"):error] $1${C_NORMAL}" >&2
	echo "FAIL"
}

function help_msg() {
	msg_info "Command format:"
	msg_info "    $(basename "$0") [PART_NUM|PART_SIZE|PART_OFFSET] [partition_def] [partition name] [medium type]"
	echo "FAIL"
}

if [ -z "$1" ] || [ -z "$2" ] || [ -z "$3" ]; then
	msg_error "Invalid Parameter, type is [$1] partition is [$2] target part name is [$3]"
	help_msg
	exit 0
fi

PARTITION_FIRST_NO=1
if [ "$4" = "emmc" ]; then
	PARTITION_FIRST_NO=0
fi

if ! partition_normalize "$2"; then
	exit 0
fi

partition_get_info "$1" "$3"
