#ifndef __UVC_TAP_H__
#define __UVC_TAP_H__

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Local H.264 tap server for the WebRTC backend.
 *
 * Runs the camera pipeline (ISP -> VI -> VPSS -> VENC H264) without the UVC
 * gadget and serves length-prefixed H.264 access units on a Unix domain socket
 * (default /tmp/rk_cam_h264.sock, or socket_path when non-NULL).
 * Each frame on the socket is: big-endian uint32 length + Annex-B bytes.
 */
int uvc_tap_run(const char *socket_path);

#ifdef __cplusplus
}
#endif

#endif /* __UVC_TAP_H__ */
