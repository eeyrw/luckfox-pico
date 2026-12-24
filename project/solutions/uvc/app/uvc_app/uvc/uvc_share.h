#ifndef __UVC_SHARE_H__
#define __UVC_SHARE_H__

#ifdef __cplusplus
extern "C" {
#endif

/* Background H.264 WebRTC share service inside rk_mpi_uvc.
 *
 * Exposes the camera to the local rk_webrtc server over Unix sockets while the
 * normal UVC gadget pipeline continues to run independently on its own VI /
 * VPSS / VENC channels (WebRTC uses VI ch5, VPSS group 1, VENC ch1):
 *   /tmp/rk_cam_h264.sock      data: [4B BE len][Annex-B H.264 AU]
 *   /tmp/rk_cam_h264_ctl.sock  text: "SET <w> <h> <fps> <kbps>\n" / "GET\n"
 */
int uvc_share_start(void);
void uvc_share_stop(void);
int uvc_share_vi_reserved(void);
int uvc_share_camera_active(void);

#ifdef __cplusplus
}
#endif

#endif /* __UVC_SHARE_H__ */
