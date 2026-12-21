for i in $(seq 5 8); do
	det_partition="/dev/mmcblk1p$i"
	mount_point=$(mount | grep "$det_partition" | awk '{print $3}')
	if [ -n "$mount_point" ]; then
	echo "Unmounting : $det_partition ($mount_point)"
	umount "$det_partition"
	else
	echo "Partition is not mounted: $det_partition"
	fi
done
