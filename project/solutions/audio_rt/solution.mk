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
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_add_app "app/fluidsynth_rt"
