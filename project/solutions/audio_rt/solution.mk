#!/bin/bash
# Real-time audio solution (RV1106): PREEMPT_RT + low-latency ALSA/sequencer.
#
# Owns the complete RT audio stack deltas on top of the common BSP:
#   - PREEMPT_RT kernel patch series and ARM32 RV1106 fixes
#   - RT kernel config fragment (HZ/performance/SND_SEQUENCER)
#   - audio-oriented kernel module loader
#   - fluidsynth_rt application source reference and deployment

solution_add_kernel_patch_dir "kernel/patches"
solution_add_kernel_fragment "kernel/config/rv1106-preempt-rt.config"
solution_add_buildroot_fragment "buildroot/libglib2.config"
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_add_app "app"
# Audio solution does not package camera IQ/CAC resources.
unset RK_CAMERA_SENSOR_IQFILES
unset RK_CAMERA_SENSOR_CAC_BIN
# Product partition layout belongs to the solution (SPI NAND Pro Max IPC).
solution_set_partition_table "rootfs oem userdata" \
	env:256K:raw \
	idblock:256K@256K:raw \
	uboot:512K:raw \
	boot:4M:fit \
	oem:30M:ubifs:/oem \
	userdata:10M:ubifs:/userdata \
	rootfs:210M:ubifs:IGNORE
