#!/bin/bash
. "$(dirname "$0")/hook-common.sh"

# Keep only the media bits needed by the SBC rootfs/OEM firmware.
lf_rm "$HOOK_STAGE_OEM"/usr/lib/*.aiisp
lf_rm "$HOOK_STAGE_OEM"/usr/lib/*.data
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libkms*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libfreetype*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libiconv*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/librkAVS*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libjpeg*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libpng*
lf_rm "$HOOK_STAGE_OEM"/usr/share/vqefiles/*
