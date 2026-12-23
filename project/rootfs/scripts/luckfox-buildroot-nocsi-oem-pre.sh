#!/bin/bash
. "$(dirname "$0")/hook-common.sh"

# Non-CSI build: also drop camera/ISP/RGA/NPU/MPP modules from OEM.
lf_rm "$HOOK_STAGE_OEM"/usr/lib/*.aiisp
lf_rm "$HOOK_STAGE_OEM"/usr/lib/*.data
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libkms*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libfreetype*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libiconv*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/librkAVS*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libjpeg*
lf_rm "$HOOK_STAGE_OEM"/usr/lib/libpng*
lf_rm "$HOOK_STAGE_OEM"/usr/share/vqefiles/*
for ko in phy-rockchip-csi2-dphy-hw phy-rockchip-csi2-dphy rga3 rknpu rockit \
	sc3336 video_rkcif video_rkisp mpp_vcodec; do
	lf_rm "$HOOK_STAGE_OEM/usr/ko/$ko.ko"
done
