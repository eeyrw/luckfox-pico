#!/bin/sh
set -e
COMMON_DIR=`dirname $(realpath $0)`
TOP_DIR=$(realpath $COMMON_DIR/../..)
cd $TOP_DIR
echo "Start to write partitions"
for image in $(ls /dev/block/by-name)
do
	if [ -f $COMMON_DIR/${image}.img ];then
		echo "Writing $image..."
		dd if=$COMMON_DIR/${image}.img of=/dev/block/by-name/$image
		if [ $? -ne 0 ];then
			echo "Error: $image write failed."
			exit 1
		fi
	fi
done
echo "Erase misc partition"
dd if=/dev/zero of=/dev/block/by-name/misc bs=32 count=1 seek=512
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
