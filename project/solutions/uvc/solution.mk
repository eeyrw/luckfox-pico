#!/bin/bash
# UVC camera solution (RV1106): UVC + CDC-NCM + ADB composite gadget.
#
# Owns the complete UVC stack deltas on top of the common BSP:
#   - UVC gadget request tracking kernel patch
#   - clean configfs gadget manager and boot init scripts
#   - camera/ISP/MPP/NPU/RGA/rockit module loading order
#   - rk_mpi_uvc is built into /oem, rk_webrtc into rootfs; both auto-start
#     at boot and share the camera (UVC + WebRTC can be used simultaneously)

solution_add_kernel_patch_dir "kernel/patches"
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_set_hook pre-oem "hooks/pre-oem.sh"
solution_add_app "app"
# Camera resources packaged into /oem for this solution.
export RK_CAMERA_SENSOR_IQFILES="sc4336_OT01_40IRC_F16.json sc3336_CMK-OT2119-PC1_30IRC-F16.json mis5001_CMK-OT2115-PC1_30IRC-F16.json"
export RK_CAMERA_SENSOR_CAC_BIN="CAC_sc4336_OT01_40IRC_F16"
# Product partition layout belongs to the solution (SPI NAND Pro Max IPC).
solution_set_partition_table "rootfs oem userdata" \
	env:256K:raw \
	idblock:256K@256K:raw \
	uboot:512K:raw \
	boot:4M:fit \
	oem:30M:ubifs:/oem \
	userdata:10M:ubifs:/userdata \
	rootfs:210M:ubifs:IGNORE
