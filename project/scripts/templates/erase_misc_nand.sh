#!/bin/sh
set -e
COMMON_DIR=`dirname $(realpath $0)`
TOP_DIR=$(realpath $COMMON_DIR/../..)
cd $TOP_DIR
echo "Erase misc partition"
flash_eraseall /dev/block/by-name/misc
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
