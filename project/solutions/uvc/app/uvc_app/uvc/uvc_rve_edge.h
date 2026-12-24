#ifndef __UVC_RVE_EDGE_H__
#define __UVC_RVE_EDGE_H__

#ifdef __cplusplus
extern "C" {
#endif

#include "rk_comm_video.h"

/*
 * Optional RVE Sobel edge filter for the UVC stream.
 *
 * Input is an NV12 frame (only the Y plane is processed), output is an NV12
 * frame with Y = |SobelH| + |SobelV| (clamped to 0..255) and neutral UV.
 * Frames returned by uvc_rve_edge_run() must be released with
 * uvc_rve_edge_release() after they have been handed to VENC.
 */
int uvc_rve_edge_init(int width, int height);
int uvc_rve_edge_run(const VIDEO_FRAME_INFO_S *src,
                     VIDEO_FRAME_INFO_S *dst);
int uvc_rve_edge_release(VIDEO_FRAME_INFO_S *frame);
void uvc_rve_edge_deinit(void);

#ifdef __cplusplus
}
#endif

#endif /* __UVC_RVE_EDGE_H__ */
