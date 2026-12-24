/*
 * Local H.264 tap for the WebRTC backend.
 *
 * The normal UVC application owns the camera only while a USB host streams.
 * For a PC browser receiver we need the same ISP/VI/VPSS/VENC pipeline without
 * requiring a UVC host.  This tap runs that pipeline with the existing UVC
 * helper functions and exposes encoded H.264 frames over a Unix domain socket.
 */

#include "uvc_tap.h"
#include "uvc_log.h"

#include "uvc_mpi_config.h"
#include "uvc_mpi_vi.h"
#include "uvc_mpi_venc.h"
#include "uvc_mpi_vpss.h"

#include "rk_mpi_sys.h"
#include "rk_mpi_venc.h"
#include "rk_mpi_mb.h"

#include <arpa/inet.h>
#include <linux/videodev2.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define TAP_DEFAULT_SOCKET "/tmp/rk_cam_h264.sock"
#define TAP_MAX_PACKS 32

extern int app_quit;

static int env_int(const char *name, int def, int min_v, int max_v) {
  const char *s = getenv(name);
  if (!s || !s[0])
    return def;
  char *end = NULL;
  long v = strtol(s, &end, 10);
  if (end == s || v < min_v || v > max_v)
    return def;
  return (int)v;
}

static int write_all(int fd, const void *buf, size_t len) {
  const uint8_t *p = (const uint8_t *)buf;
  while (len > 0) {
    ssize_t n = write(fd, p, len);
    if (n > 0) {
      p += n;
      len -= (size_t)n;
      continue;
    }
    if (n < 0 && errno == EINTR)
      continue;
    return -1;
  }
  return 0;
}

static int wait_client(int srv_fd) {
  while (!app_quit) {
    struct pollfd pfd;
    pfd.fd = srv_fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int rc = poll(&pfd, 1, 200);
    if (rc > 0 && (pfd.revents & POLLIN)) {
      int fd = accept(srv_fd, NULL, NULL);
      if (fd >= 0)
        return fd;
      if (errno != EINTR)
        return -1;
    } else if (rc < 0 && errno != EINTR) {
      return -1;
    }
  }
  return -1;
}

static void cleanup_pipeline(UVC_MPI_CFG *cfg, unsigned started) {
  MPP_CHN_S vi, vpss, venc;
  memset(&vi, 0, sizeof(vi));
  memset(&vpss, 0, sizeof(vpss));
  memset(&venc, 0, sizeof(venc));
  vi.enModId = RK_ID_VI;
  vi.s32DevId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  vi.s32ChnId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id;
  vpss.enModId = RK_ID_VPSS;
  vpss.s32DevId = cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].group_id;
  vpss.s32ChnId = cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].channel_id;
  venc.enModId = RK_ID_VENC;
  venc.s32DevId = 0;
  venc.s32ChnId = cfg->venc_cfg.common_cfg.channel_id;

  if (started & 8) {
    RK_MPI_SYS_UnBind(&vpss, &venc);
    RK_MPI_SYS_UnBind(&vi, &vpss);
  }
  if (started & 4)
    uvc_venc_stop(*cfg);
  if (started & 2)
    uvc_vpss_stop(*cfg, MPI_VPSS_CHANNEL_TYPE_UVC);
  if (started & 1) {
    uvc_vi_stop(*cfg, MPI_VI_CHANNEL_TYPE_UVC);
    uvc_vi_disable_dev(*cfg);
  }
}

static int setup_pipeline(UVC_MPI_CFG *cfg, int width, int height, int fps,
                          int req_bitrate, unsigned *started) {
  memset(cfg, 0, sizeof(*cfg));
  uvc_mpi_cfg_set_default(cfg);

  /* check_uvc_mpi_cfg_file_init() dispatches the venc parser by uvc_cfg.fcc,
   * so set the tap format before loading the config file. */
  cfg->uvc_cfg.width = width;
  cfg->uvc_cfg.height = height;
  cfg->uvc_cfg.fps = (RK_U32)fps;
  cfg->uvc_cfg.fcc = V4L2_PIX_FMT_H264;

  /* Keep the same UVC config file for H264 RC/GOP/VI/VPSS defaults, then
   * force the parameters needed by the WebRTC tap. */
  check_uvc_mpi_cfg_file_init(cfg);

  cfg->common_cfg.nn_enable = 0;
  cfg->common_cfg.uvc_enable_vpss = 1;
  cfg->common_cfg.rve_stats_enable = 0;
  cfg->common_cfg.uvc_debug = 0;
  cfg->common_cfg.yuyv_debug = 0;
  snprintf(cfg->common_cfg.rve_effect, sizeof(cfg->common_cfg.rve_effect),
           "off");
  cfg->osd_cfg.enable = 0;

  /* Use VI channel 1, matching the regular UVC path; NN is disabled. */
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id = 0;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id = 1;
  /* Force VI output to the requested 16:9 resolution; leaving assign_* at 0
   * makes uvc_get_vi_ctx() clamp below min_height (480) via the VI min table. */
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].assign_width = width;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].assign_height = height;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].format = RK_FMT_YUV420SP;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].buf_cnt = 1;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].change = MPI_VI_CFG_CHANGE_ALL;

  cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].group_id = 0;
  cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].channel_id = 0;
  cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].buf_cnt = 1;
  cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].change = MPI_VPSS_CFG_CHANGE_ALL;

  cfg->venc_cfg.common_cfg.channel_id = 0;
  cfg->venc_cfg.common_cfg.rotation = ROTATION_0;
  cfg->venc_cfg.common_cfg.mirror = MIRROR_NONE;
  cfg->venc_cfg.common_cfg.enable_vpss = 1;
  cfg->venc_cfg.common_cfg.change = MPI_VENC_COMMON_CFG_CHANGE_ALL;

  unsigned long pixels = (unsigned long)width * (unsigned long)height;
  RK_U32 bps = 2000; /* kbps */
  if (pixels >= 1920UL * 1080UL)
    bps = 6000;
  else if (pixels >= 1280UL * 720UL)
    bps = 4000;
  if (req_bitrate > 0)
    bps = (RK_U32)req_bitrate;

  cfg->venc_cfg.h264_cfg.fps_in = fps;
  cfg->venc_cfg.h264_cfg.fps_out = fps;
  cfg->venc_cfg.h264_cfg.buf_cnt = 1;
  cfg->venc_cfg.h264_cfg.profile = 66; /* baseline for WebRTC compatibility */
  cfg->venc_cfg.h264_cfg.gop = fps;    /* ~1s IDR for browser join */
  cfg->venc_cfg.h264_cfg.bps = bps;
  cfg->venc_cfg.h264_cfg.rc_mode = VENC_RC_MODE_H264CBR;
  cfg->venc_cfg.h264_cfg.change = MPI_VENC_H264_CFG_CHANGE_ALL;

  *started = 0;
  RK_S32 ret = uvc_vi_config(cfg, MPI_VI_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: vi config failed %#x\n", ret);
    return -1;
  }
  ret = uvc_vpss_config(cfg, MPI_VPSS_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: vpss config failed %#x\n", ret);
    return -1;
  }
  ret = uvc_venc_config(cfg);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: venc config failed %#x\n", ret);
    return -1;
  }

  ret = uvc_vi_start(*cfg, MPI_VI_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: vi start failed %#x\n", ret);
    return -1;
  }
  *started |= 1;
  ret = uvc_vpss_start(*cfg, MPI_VPSS_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: vpss start failed %#x\n", ret);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  *started |= 2;
  ret = uvc_venc_start(*cfg);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: venc start failed %#x\n", ret);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  *started |= 4;

  MPP_CHN_S vi, vpss_src, vpss_dst, venc;
  memset(&vi, 0, sizeof(vi));
  memset(&vpss_src, 0, sizeof(vpss_src));
  memset(&vpss_dst, 0, sizeof(vpss_dst));
  memset(&venc, 0, sizeof(venc));

  vi.enModId = RK_ID_VI;
  vi.s32DevId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  vi.s32ChnId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id;
  vpss_dst.enModId = RK_ID_VPSS;
  vpss_dst.s32DevId = cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].group_id;
  vpss_dst.s32ChnId = cfg->vpss_cfg[MPI_VPSS_CHANNEL_TYPE_UVC].channel_id;
  vpss_src = vpss_dst;
  venc.enModId = RK_ID_VENC;
  venc.s32DevId = 0;
  venc.s32ChnId = cfg->venc_cfg.common_cfg.channel_id;

  ret = RK_MPI_SYS_Bind(&vi, &vpss_dst);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: bind VI->VPSS failed %#x\n", ret);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  ret = RK_MPI_SYS_Bind(&vpss_src, &venc);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc tap: bind VPSS->VENC failed %#x\n", ret);
    RK_MPI_SYS_UnBind(&vi, &vpss_dst);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  *started |= 8;
  return 0;
}

int uvc_tap_run(const char *socket_path) {
  const char *sock = (socket_path && socket_path[0])
                         ? socket_path
                         : (getenv("RK_WEBCAM_SOCKET") &&
                                    getenv("RK_WEBCAM_SOCKET")[0]
                                ? getenv("RK_WEBCAM_SOCKET")
                                : TAP_DEFAULT_SOCKET);
  int width = env_int("RK_WEBCAM_WIDTH", 1280, 320, 1920);
  int height = env_int("RK_WEBCAM_HEIGHT", 720, 240, 1080);
  int fps = env_int("RK_WEBCAM_FPS", 30, 10, 60);
  int req_bitrate = env_int("RK_WEBCAM_BITRATE", 0, 0, 50000);
  width &= ~15;
  height &= ~1;

  signal(SIGPIPE, SIG_IGN);

  int srv_fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (srv_fd < 0) {
    LOG_ERROR("webrtc tap: socket failed errno=%d\n", errno);
    return -1;
  }
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  if (strlen(sock) >= sizeof(addr.sun_path)) {
    LOG_ERROR("webrtc tap: socket path too long: %s\n", sock);
    close(srv_fd);
    return -1;
  }
  strcpy(addr.sun_path, sock);
  unlink(sock);
  if (bind(srv_fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    LOG_ERROR("webrtc tap: bind %s failed errno=%d\n", sock, errno);
    close(srv_fd);
    return -1;
  }
  if (listen(srv_fd, 1) != 0) {
    LOG_ERROR("webrtc tap: listen %s failed errno=%d\n", sock, errno);
    close(srv_fd);
    unlink(sock);
    return -1;
  }
  LOG_INFO("webrtc tap: listening on %s (waiting for client)\n", sock);

  int client_fd = wait_client(srv_fd);
  if (client_fd < 0) {
    close(srv_fd);
    unlink(sock);
    return 0;
  }
  close(srv_fd);
  LOG_INFO("webrtc tap: client connected, starting %dx%d@%d H264 bitrate=%d kbps\n",
           width, height, fps, req_bitrate > 0 ? req_bitrate : -1);

  UVC_MPI_CFG cfg;
  unsigned started = 0;
  int ret = -1;
  VENC_PACK_S *packs = NULL;
  uint8_t *frame = NULL;
  size_t frame_cap = 0;
  VENC_STREAM_S stream;
  memset(&stream, 0, sizeof(stream));
  uint32_t frames = 0;
  uint64_t last_ms = 0;
  uint32_t win_frames = 0;

  if (setup_pipeline(&cfg, width, height, fps, req_bitrate, &started) != 0)
    goto out;

  packs = (VENC_PACK_S *)calloc(TAP_MAX_PACKS, sizeof(VENC_PACK_S));
  if (!packs) {
    LOG_ERROR("webrtc tap: calloc packs failed\n");
    goto out;
  }

  stream.pstPack = packs;

  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  last_ms = (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;

  while (!app_quit) {
    memset(packs, 0, sizeof(VENC_PACK_S) * TAP_MAX_PACKS);
    stream.u32PackCount = 0;
    stream.u32Seq = 0;
    RK_S32 vret = RK_MPI_VENC_GetStream(cfg.venc_cfg.common_cfg.channel_id,
                                        &stream, 100);
    if (vret != RK_SUCCESS)
      continue;

    uint32_t pack_cnt = stream.u32PackCount;
    if (pack_cnt == 0)
      pack_cnt = 1;
    if (pack_cnt > TAP_MAX_PACKS)
      pack_cnt = TAP_MAX_PACKS;

    size_t total = 0;
    for (uint32_t i = 0; i < pack_cnt; i++) {
      VENC_PACK_S *pack = &packs[i];
      if (!pack->pMbBlk || pack->u32Len == 0)
        continue;
      RK_MPI_SYS_MmzFlushCache(pack->pMbBlk, RK_TRUE);
      uint8_t *base = (uint8_t *)RK_MPI_MB_Handle2VirAddr(pack->pMbBlk);
      if (!base)
        continue;
      size_t len = pack->u32Len;
      if (total + len > frame_cap) {
        size_t new_cap = total + len + 65536;
        uint8_t *nf = (uint8_t *)realloc(frame, new_cap);
        if (!nf) {
          LOG_ERROR("webrtc tap: frame realloc failed\n");
          RK_MPI_VENC_ReleaseStream(cfg.venc_cfg.common_cfg.channel_id,
                                    &stream);
          goto out;
        }
        frame = nf;
        frame_cap = new_cap;
      }
      /* VENC's MB mapping already points at the packet payload; u32Offset
       * is not a CPU-read offset (UVC userptr path also reads from base). */
      memcpy(frame + total, base, len);
      total += len;
    }
    RK_MPI_VENC_ReleaseStream(cfg.venc_cfg.common_cfg.channel_id, &stream);

    if (total > 0) {
      uint32_t net_len = htonl((uint32_t)total);
      if (write_all(client_fd, &net_len, sizeof(net_len)) != 0 ||
          write_all(client_fd, frame, total) != 0) {
        LOG_INFO("webrtc tap: client disconnected after %u frames\n", frames);
        break;
      }
      frames++;
      win_frames++;
      struct timespec now;
      clock_gettime(CLOCK_MONOTONIC, &now);
      uint64_t now_ms =
          (uint64_t)now.tv_sec * 1000ULL + now.tv_nsec / 1000000ULL;
      if (now_ms - last_ms >= 5000) {
        double sec = (double)(now_ms - last_ms) / 1000.0;
        LOG_INFO("webrtc tap: %u frames total, %.1f fps, last frame %zu bytes\n",
                 frames, sec > 0 ? win_frames / sec : 0.0, total);
        last_ms = now_ms;
        win_frames = 0;
      }
    }
  }
  ret = 0;

out:
  if (packs)
    free(packs);
  if (frame)
    free(frame);
  if (started)
    cleanup_pipeline(&cfg, started);
  if (client_fd >= 0)
    close(client_fd);
  unlink(sock);
  LOG_INFO("webrtc tap: stopped\n");
  return ret;
}
