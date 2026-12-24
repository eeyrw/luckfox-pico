#!/bin/bash
# Generate U-Boot TFTP and SD-card update command scripts from partition table
# and images in IMAGE_DIRS.
#
# Usage: mk-tftp_sd_update.sh <normalized-partitions> <image-dir> <boot-medium>
set -eo pipefail

if [ "$#" -lt 3 ]; then
	echo "Usage: $0 <partitions> <image-dir> <boot-medium>" >&2
	exit 1
fi

GLOBAL_PARTITIONS=$1
IMAGE_DIRS=$2
BOOT_MEDIUM=$3

[ -n "$GLOBAL_PARTITIONS" ] || { echo "$0:error empty partition list" >&2; exit 1; }
[ -n "$IMAGE_DIRS" ] || { echo "$0:error empty image directory" >&2; exit 1; }
[ -n "$BOOT_MEDIUM" ] || { echo "$0:error empty boot medium" >&2; exit 1; }

mkdir -p "$IMAGE_DIRS"
TFTP_FILE_NAME="$IMAGE_DIRS/tftp_update.txt"
SD_FILE_NAME="$IMAGE_DIRS/sd_update.txt"

function eraseddr() {
	local file_size=$1 dstname=$2
	echo -n "mw.b \${ramdisk_addr_r} 0xff $file_size;" >>"$dstname"
}

function mktftp() {
	local file_name=$1 dstname=$2
	echo -n " tftp \${ramdisk_addr_r} $file_name;" >>"$dstname"
}

function mkfatload() {
	local file_name=$1 dstname=$2
	echo -n " fatload mmc 1 \${ramdisk_addr_r} $file_name;" >>"$dstname"
}

function mkemmc() {
	local offset=$1 sector_count=$2 dstname=$3
	echo " mmc write \${ramdisk_addr_r} $offset $sector_count;" >>"$dstname"
}

function mkspinand() {
	local partition_offset=$1 partition_size=$2 dstname=$3 file_size=$4
	echo -n " mtd erase spi-nand0 $partition_offset $partition_size;" >>"$dstname"
	echo " mtd write spi-nand0 \${ramdisk_addr_r} $partition_offset $file_size;" >>"$dstname"
}

function mkslcnand() {
	local partition_offset=$1 partition_size=$2 dstname=$3 file_size=$4
	echo -n " nand erase $partition_offset $partition_size;" >>"$dstname"
	echo " nand write \${ramdisk_addr_r} $partition_offset $file_size;" >>"$dstname"
}

function mkspinor() {
	local offset=$1 sector_count=$2 dstname=$3
	echo -n " mtd_blk dev 2;" >>"$dstname"
	echo " mtd_blk write \${ramdisk_addr_r} $offset $sector_count;" >>"$dstname"
}

function mkcmdline() {
	local file_name=$1
	local partition_offset_sector=$2
	local partition_size_sector=$3
	local file_size_hex=$4
	local partition_offset partition_size file_size_sector
	local partition_offset_hex partition_size_hex file_size_sector_hex

	partition_offset=$((partition_offset_sector * 512))
	partition_offset_hex=$(printf '0x%X' "$partition_offset")

	partition_size=$((partition_size_sector * 512))
	partition_size_hex=$(printf '0x%X' "$partition_size")

	file_size_sector=$(((file_size_hex + 511) / 512))
	file_size_sector_hex=$(printf '0x%X' "$file_size_sector")

	echo "#$file_name $partition_offset_sector:$partition_offset_hex $partition_size_sector:$partition_size_hex $file_size_sector_hex:$file_size_hex" >>"$TFTP_FILE_NAME"
	eraseddr "$file_size_hex" "$TFTP_FILE_NAME"
	mktftp "$file_name" "$TFTP_FILE_NAME"

	echo "#$file_name $partition_offset_sector:$partition_offset_hex $partition_size_sector:$partition_size_hex $file_size_sector_hex:$file_size_hex" >>"$SD_FILE_NAME"
	eraseddr "$file_size_hex" "$SD_FILE_NAME"
	mkfatload "$file_name" "$SD_FILE_NAME"

	case "$BOOT_MEDIUM" in
	emmc)
		mkemmc "$partition_offset_sector" "$file_size_sector_hex" "$TFTP_FILE_NAME"
		mkemmc "$partition_offset_sector" "$file_size_sector_hex" "$SD_FILE_NAME"
		;;
	spi_nand)
		mkspinand "$partition_offset_hex" "$partition_size_hex" "$TFTP_FILE_NAME" "$file_size_hex"
		mkspinand "$partition_offset_hex" "$partition_size_hex" "$SD_FILE_NAME" "$file_size_hex"
		;;
	slc_nand)
		mkslcnand "$partition_offset_hex" "$partition_size_hex" "$TFTP_FILE_NAME" "$file_size_hex"
		mkslcnand "$partition_offset_hex" "$partition_size_hex" "$SD_FILE_NAME" "$file_size_hex"
		;;
	spi_nor)
		mkspinor "$partition_offset_sector" "$file_size_sector_hex" "$TFTP_FILE_NAME"
		mkspinor "$partition_offset_sector" "$file_size_sector_hex" "$SD_FILE_NAME"
		;;
	*)
		echo "Not support storage medium type: $BOOT_MEDIUM" >&2
		exit 1
		;;
	esac

	echo "" >>"$TFTP_FILE_NAME"
	echo "" >>"$SD_FILE_NAME"
}

function list_partition() {
	local IFS=,
	local part part_size part_offset part_name
	local file_name image_path file_size
	local partition_size partition_offset remainder
	local partition_size_sector partition_offset_sector
	local partition_offset_hex partition_size_hex file_size_hex

	for part in $GLOBAL_PARTITIONS; do
		part_size=${part%%@*}
		part_offset=${part#*@}
		part_name=${part_offset#*(}
		part_name=${part_name%)}
		part_offset=${part_offset%%(*}

		if [[ "$part_size" == "-" ]]; then
			echo "$0: Partition Name ($part_name) is growup partiton, ignore!!!"
			continue
		fi

		for image_path in "$IMAGE_DIRS"/*; do
			[ -f "$image_path" ] || continue
			file_name=${image_path##*/}
			if [[ "${part_name%_[ab]}.img" == "$file_name" ]]; then
				[[ "${part_name%_[ab]}" == "idblock" ]] && [[ "$BOOT_MEDIUM" == "slc_nand" ]] && continue
				file_size=$(stat -c "%s" "$image_path")

				# partition size (base 10 bytes)
				partition_size=$((part_size))
				remainder=$((partition_size % 512))
				partition_size_sector=$((partition_size / 512))
				if [ "$remainder" -ne 0 ]; then
					partition_size_sector=$((partition_size_sector + 1))
				fi

				# partition offset (base 10 bytes)
				partition_offset=$((part_offset))
				remainder=$((partition_offset % 512))
				partition_offset_sector=$((partition_offset / 512))
				if [ "$remainder" -ne 0 ]; then
					partition_offset_sector=$((partition_offset_sector + 1))
				fi

				if [ "$file_size" -gt "$partition_size" ]; then
					echo -e "\e[35mERROR:\e[0m The \e[35m$file_name\e[0m file size is larger than the partition size!" >&2
					echo -e "Please check the image size or the partition in BoardConfig." >&2
					exit 1
				fi
				# Convert base 10 to base 16
				partition_offset_hex=$(printf '0x%X' "$partition_offset_sector")
				partition_size_hex=$(printf '0x%X' "$partition_size_sector")
				file_size_hex=$(printf '0x%X' "$file_size")
				mkcmdline "$file_name" "$partition_offset_hex" "$partition_size_hex" "$file_size_hex"
			fi
		done
	done
}

: >"$TFTP_FILE_NAME"
: >"$SD_FILE_NAME"

list_partition

echo "reset" >>"$TFTP_FILE_NAME"
# echo "reset" >>"$SD_FILE_NAME"
echo "% <- this is end of file symbol" >>"$SD_FILE_NAME"
echo "% <- this is end of file symbol" >>"$TFTP_FILE_NAME"
