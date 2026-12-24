// In-process H.264 tap for the WebRTC backend, sharing the running UVC app's
// ISP/camera session via independent VI/VPSS/VENC channels.

#include "uvc_share.h"
#include "uvc_log.h"

#include "uvc_mpi_config.h"
#include "camera_control.h"
#include "uvc_process.h"
#include "uvc_mpi_vi.h"
#include "uvc_mpi_venc.h"

#include "rk_mpi_sys.h"
#include "rk_mpi_venc.h"
#include "rk_mpi_mb.h"

#include <arpa/inet.h>
#include <errno.h>
#include <linux/videodev2.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define SHARE_DATA_SOCK "/tmp/rk_cam_h264.sock"
#define SHARE_CTL_SOCK "/tmp/rk_cam_h264_ctl.sock"
#define SHARE_VI_CHN 0
#define SHARE_VENC_CHN 1
#define SHARE_MAX_PACKS 32

struct ShareCfg {
  int width;
  int height;
  int fps;
  int bitrate;
};

static ShareCfg g_cfg = {1280, 720, 30, 4000};
static int g_cfg_version = 1;
static volatile int g_running;
static volatile int g_camera_active;
static int g_started;
static int g_need_isp_reset;
static pthread_t g_thread;

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

static int write_all(int fd, const void *buf, size_t len) {
  const uint8_t *p = (const uint8_t *)buf;
  while (len > 0) {
    if (!g_running)
      return -1;
    ssize_t n = send(fd, p, len, MSG_NOSIGNAL);
    if (n > 0) {
      p += n;
      len -= (size_t)n;
      continue;
    }
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK))
      continue;
    return -1;
  }
  return 0;
}

static int make_listener(const char *path) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    LOG_ERROR("webrtc share: socket failed errno=%d\n", errno);
    return -1;
  }
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof(addr.sun_path)) {
    close(fd);
    return -1;
  }
  strcpy(addr.sun_path, path);
  unlink(path);
  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    LOG_ERROR("webrtc share: bind %s failed errno=%d\n", path, errno);
    close(fd);
    return -1;
  }
  if (listen(fd, 2) != 0) {
    LOG_ERROR("webrtc share: listen %s failed errno=%d\n", path, errno);
    close(fd);
    unlink(path);
    return -1;
  }
  return fd;
}

static void cleanup_pipeline(UVC_MPI_CFG *cfg, unsigned started) {
  MPP_CHN_S vi, venc;
  memset(&vi, 0, sizeof(vi));
  memset(&venc, 0, sizeof(venc));
  vi.enModId = RK_ID_VI;
  vi.s32DevId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  vi.s32ChnId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id;
  venc.enModId = RK_ID_VENC;
  venc.s32DevId = 0;
  venc.s32ChnId = cfg->venc_cfg.common_cfg.channel_id;

  if (started & 8)
    RK_MPI_SYS_UnBind(&vi, &venc);
  if (started & 4)
    uvc_venc_stop(*cfg);
  if (started & 1)
    uvc_vi_stop(*cfg, MPI_VI_CHANNEL_TYPE_UVC);
}

static void fill_share_cfg(const ShareCfg &sc, UVC_MPI_CFG *cfg) {
  memset(cfg, 0, sizeof(*cfg));
  uvc_mpi_cfg_set_default(cfg);
  cfg->uvc_cfg.width = (RK_U32)sc.width;
  cfg->uvc_cfg.height = (RK_U32)sc.height;
  cfg->uvc_cfg.fps = (RK_U32)sc.fps;
  cfg->uvc_cfg.fcc = V4L2_PIX_FMT_H264;
  check_uvc_mpi_cfg_file_init(cfg);

  cfg->common_cfg.nn_enable = 0;
  cfg->common_cfg.uvc_enable_vpss = 0;
  cfg->common_cfg.rve_stats_enable = 0;
  cfg->common_cfg.uvc_debug = 0;
  cfg->common_cfg.yuyv_debug = 0;
  snprintf(cfg->common_cfg.rve_effect, sizeof(cfg->common_cfg.rve_effect),
           "off");
  cfg->osd_cfg.enable = 0;

  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id = 0;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id = SHARE_VI_CHN;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].assign_width = sc.width;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].assign_height = sc.height;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].format = RK_FMT_YUV420SP;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].buf_cnt = 1;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].fps_in = -1;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].fps_out = -1;
  cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].change = MPI_VI_CFG_CHANGE_ALL;

  cfg->venc_cfg.common_cfg.channel_id = SHARE_VENC_CHN;
  cfg->venc_cfg.common_cfg.rotation = ROTATION_0;
  cfg->venc_cfg.common_cfg.mirror = MIRROR_NONE;
  cfg->venc_cfg.common_cfg.enable_vpss = 0;
  cfg->venc_cfg.common_cfg.change = MPI_VENC_COMMON_CFG_CHANGE_ALL;

  RK_U32 bps = (sc.bitrate > 0) ? (RK_U32)sc.bitrate : 4000;
  cfg->venc_cfg.h264_cfg.fps_in = (RK_U32)sc.fps;
  cfg->venc_cfg.h264_cfg.fps_out = (RK_U32)sc.fps;
  cfg->venc_cfg.h264_cfg.buf_cnt = 1;
  cfg->venc_cfg.h264_cfg.profile = 66;
  cfg->venc_cfg.h264_cfg.gop = (RK_U32)sc.fps;
  cfg->venc_cfg.h264_cfg.bps = bps;
  cfg->venc_cfg.h264_cfg.rc_mode = VENC_RC_MODE_H264CBR;
  cfg->venc_cfg.h264_cfg.change = MPI_VENC_H264_CFG_CHANGE_ALL;
}

static int setup_pipeline(const ShareCfg &sc, UVC_MPI_CFG *cfg,
                          unsigned *started) {
  fill_share_cfg(sc, cfg);
  *started = 0;
  RK_S32 ret = uvc_vi_config(cfg, MPI_VI_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: vi config failed %#x\n", ret);
    return -1;
  }
  ret = uvc_venc_config(cfg);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: venc config failed %#x\n", ret);
    return -1;
  }

  ret = uvc_vi_start(*cfg, MPI_VI_CHANNEL_TYPE_UVC);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: vi start failed %#x\n", ret);
    return -1;
  }
  *started |= 1;
  ret = uvc_venc_start(*cfg);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: venc start failed %#x\n", ret);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  *started |= 4;

  MPP_CHN_S vi, venc;
  memset(&vi, 0, sizeof(vi));
  memset(&venc, 0, sizeof(venc));
  vi.enModId = RK_ID_VI;
  vi.s32DevId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  vi.s32ChnId = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id;
  venc.enModId = RK_ID_VENC;
  venc.s32DevId = 0;
  venc.s32ChnId = cfg->venc_cfg.common_cfg.channel_id;

  ret = RK_MPI_SYS_Bind(&vi, &venc);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: bind VI->VENC failed %#x\n", ret);
    cleanup_pipeline(cfg, *started);
    *started = 0;
    return -1;
  }
  *started |= 8;
  return 0;
}

static int update_bitrate_inplace(UVC_MPI_CFG *cur_cfg, const ShareCfg &sc) {
  UVC_MPI_CFG newcfg;
  fill_share_cfg(sc, &newcfg);
  RK_S32 ret = uvc_venc_set_chn_attr(newcfg);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("webrtc share: VENC SetChnAttr(bitrate) failed %#x\n", ret);
    return -1;
  }
  *cur_cfg = newcfg;
  return 0;
}

static void reset_isp_if_needed(const ShareCfg &sc) {
  if (!g_need_isp_reset)
    return;
  g_need_isp_reset = 0;
  if (uvc_process_is_active()) {
    LOG_INFO("webrtc share: skip ISP reset while UVC pipeline is active\n");
    return;
  }
  LOG_INFO("webrtc share: resetting ISP/3A after VI stream off\n");
  camera_control_stop(0);
  camera_control_start(0, sc.width, sc.height, sc.fps, V4L2_PIX_FMT_H264, 0);
}

static int handle_control(int ctl_lfd, int timeout_ms) {
  if (ctl_lfd < 0)
    return 0;
  struct pollfd pfd;
  pfd.fd = ctl_lfd;
  pfd.events = POLLIN;
  pfd.revents = 0;
  int pr = poll(&pfd, 1, timeout_ms);
  if (pr <= 0 || !(pfd.revents & POLLIN))
    return 0;
  int fd = accept(ctl_lfd, NULL, NULL);
  if (fd < 0)
    return 0;
  struct timeval tv;
  tv.tv_sec = 0;
  tv.tv_usec = 200000;
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

  char buf[160];
  memset(buf, 0, sizeof(buf));
  ssize_t n = recv(fd, buf, sizeof(buf) - 1, 0);
  if (n > 0) {
    buf[n] = 0;
    char *nl = strpbrk(buf, "\r\n");
    if (nl)
      *nl = 0;
    if (!strncmp(buf, "SET ", 4)) {
      int w = 0, h = 0, fps = 0, bps = 0;
      if (sscanf(buf + 4, "%d %d %d %d", &w, &h, &fps, &bps) == 4 &&
          w >= 320 && w <= 1920 && (w % 16) == 0 && h >= 240 && h <= 1080 &&
          (h % 2) == 0 && fps >= 10 && fps <= 60 && bps >= 200 &&
          bps <= 20000) {
        if (g_cfg.width != w || g_cfg.height != h || g_cfg.fps != fps ||
            g_cfg.bitrate != bps) {
          g_cfg.width = w;
          g_cfg.height = h;
          g_cfg.fps = fps;
          g_cfg.bitrate = bps;
          g_cfg_version++;
          LOG_INFO("webrtc share: config %dx%d@%d bitrate=%d kbps\n", w, h, fps,
                   bps);
        }
        char resp[96];
        snprintf(resp, sizeof(resp), "OK %d %d %d %d\n", g_cfg.width,
                 g_cfg.height, g_cfg.fps, g_cfg.bitrate);
        (void)!send(fd, resp, strlen(resp), MSG_NOSIGNAL);
      } else {
        const char *err = "ERR invalid config\n";
        (void)!send(fd, err, strlen(err), MSG_NOSIGNAL);
      }
    } else if (!strcmp(buf, "GET")) {
      char resp[96];
      snprintf(resp, sizeof(resp), "OK %d %d %d %d\n", g_cfg.width,
               g_cfg.height, g_cfg.fps, g_cfg.bitrate);
      (void)!send(fd, resp, strlen(resp), MSG_NOSIGNAL);
    } else {
      const char *err = "ERR unknown command\n";
      (void)!send(fd, err, strlen(err), MSG_NOSIGNAL);
    }
  }
  close(fd);
  return 1;
}

static void handle_client(int fd, int ctl_lfd) {
  struct timeval stv;
  stv.tv_sec = 0;
  stv.tv_usec = 500000;
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &stv, sizeof(stv));
  LOG_INFO("webrtc share: client connected\n");

  g_camera_active = 1;
  VENC_PACK_S *packs =
      (VENC_PACK_S *)calloc(SHARE_MAX_PACKS, sizeof(VENC_PACK_S));
  uint8_t *frame = NULL;
  size_t frame_cap = 0;
  VENC_STREAM_S stream;
  memset(&stream, 0, sizeof(stream));

  while (g_running) {
    ShareCfg sc = g_cfg;
    int version = g_cfg_version;
    UVC_MPI_CFG cfg;
    unsigned started = 0;

    reset_isp_if_needed(sc);
    if (setup_pipeline(sc, &cfg, &started) != 0) {
      LOG_ERROR("webrtc share: pipeline setup failed\n");
      break;
    }
    LOG_INFO("webrtc share: pipeline started %dx%d@%d bitrate=%d kbps "
             "VI chn=%d -> VENC chn=%d\n",
             sc.width, sc.height, sc.fps, sc.bitrate, SHARE_VI_CHN,
             SHARE_VENC_CHN);
    if (!packs) {
      LOG_ERROR("webrtc share: calloc packs failed\n");
      cleanup_pipeline(&cfg, started);
      break;
    }
    stream.pstPack = packs;

    uint32_t frames = 0;
    uint32_t win_frames = 0;
    uint64_t last_log = now_ms();
    int restart = 0;
    int dead = 0;
    while (g_running && !restart && !dead) {
      handle_control(ctl_lfd, 0);
      if (g_cfg_version != version) {
        ShareCfg newsc = g_cfg;
        version = g_cfg_version;
        if (newsc.width == sc.width && newsc.height == sc.height &&
            newsc.fps == sc.fps) {
          // Bitrate-only change: update VENC RC attr in place, leaving VI/ISP
          // untouched so the shared camera stream keeps running smoothly.
          LOG_INFO("webrtc share: reconfiguring bitrate %d -> %d kbps\n",
                   sc.bitrate, newsc.bitrate);
          if (update_bitrate_inplace(&cfg, newsc) == 0) {
            sc = newsc;
            LOG_INFO("webrtc share: bitrate updated to %d kbps\n", sc.bitrate);
          } else {
            LOG_ERROR("webrtc share: bitrate update failed\n");
          }
          continue;
        }
        LOG_INFO("webrtc share: resolution/fps changed to %dx%d@%d bitrate=%d; "
                 "restarting share pipeline\n",
                 newsc.width, newsc.height, newsc.fps, newsc.bitrate);
        if (!uvc_process_is_active())
          g_need_isp_reset = 1;
        restart = 1;
        break;
      }
      memset(packs, 0, sizeof(VENC_PACK_S) * SHARE_MAX_PACKS);
      stream.u32PackCount = 0;
      stream.u32Seq = 0;
      RK_S32 vret = RK_MPI_VENC_GetStream(SHARE_VENC_CHN, &stream, 33);
      if (vret != RK_SUCCESS)
        continue;

      uint32_t pack_cnt = stream.u32PackCount;
      if (pack_cnt == 0)
        pack_cnt = 1;
      if (pack_cnt > SHARE_MAX_PACKS)
        pack_cnt = SHARE_MAX_PACKS;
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
            LOG_ERROR("webrtc share: frame realloc failed\n");
            dead = 1;
            break;
          }
          frame = nf;
          frame_cap = new_cap;
        }
        memcpy(frame + total, base, len);
        total += len;
      }
      RK_MPI_VENC_ReleaseStream(SHARE_VENC_CHN, &stream);
      if (dead)
        break;

      if (total > 0) {
        uint32_t net_len = htonl((uint32_t)total);
        if (write_all(fd, &net_len, sizeof(net_len)) != 0 ||
            write_all(fd, frame, total) != 0) {
          dead = 1;
          break;
        }
        frames++;
        win_frames++;
        uint64_t now = now_ms();
        if (now - last_log >= 5000) {
          double sec = (double)(now - last_log) / 1000.0;
          LOG_INFO("webrtc share: %u frames, %.1f fps, last frame %zu bytes\n",
                   frames, sec > 0 ? win_frames / sec : 0.0, total);
          last_log = now;
          win_frames = 0;
        }
      }
    }
    cleanup_pipeline(&cfg, started);
    if (!uvc_process_is_active())
      g_need_isp_reset = 1;
    if (dead || !g_running) {
      LOG_INFO("webrtc share: client disconnected after %u frames total\n",
               frames);
      break;
    }
  }

  g_camera_active = 0;
  if (packs)
    free(packs);
  if (frame)
    free(frame);
  close(fd);
}

static void *share_thread(void *arg) {
  (void)arg;
  prctl(PR_SET_NAME, "webrtcShare", 0, 0, 0);

  int data_lfd = make_listener(SHARE_DATA_SOCK);
  int ctl_lfd = make_listener(SHARE_CTL_SOCK);
  if (data_lfd < 0 || ctl_lfd < 0) {
    if (data_lfd >= 0) {
      close(data_lfd);
      unlink(SHARE_DATA_SOCK);
    }
    if (ctl_lfd >= 0) {
      close(ctl_lfd);
      unlink(SHARE_CTL_SOCK);
    }
    g_running = 0;
    return NULL;
  }
  LOG_INFO("webrtc share: listening data=%s ctl=%s\n", SHARE_DATA_SOCK,
           SHARE_CTL_SOCK);

  while (g_running) {
    struct pollfd pfds[2];
    pfds[0].fd = data_lfd;
    pfds[0].events = POLLIN;
    pfds[0].revents = 0;
    pfds[1].fd = ctl_lfd;
    pfds[1].events = POLLIN;
    pfds[1].revents = 0;
    int pr = poll(pfds, 2, 100);
    if (pr < 0 && errno != EINTR)
      break;
    if (ctl_lfd >= 0 && (pfds[1].revents & POLLIN))
      handle_control(ctl_lfd, 0);
    if (!g_running)
      break;
    if (data_lfd >= 0 && (pfds[0].revents & POLLIN)) {
      int client = accept(data_lfd, NULL, NULL);
      if (client >= 0)
        handle_client(client, ctl_lfd);
    }
  }

  close(data_lfd);
  close(ctl_lfd);
  unlink(SHARE_DATA_SOCK);
  unlink(SHARE_CTL_SOCK);
  g_running = 0;
  LOG_INFO("webrtc share: thread stopped\n");
  return NULL;
}

int uvc_share_start(void) {
  if (g_started)
    return 0;
  g_running = 1;
  g_camera_active = 0;
  if (pthread_create(&g_thread, NULL, share_thread, NULL) != 0) {
    LOG_ERROR("webrtc share: pthread_create failed\n");
    g_running = 0;
    return -1;
  }
  g_started = 1;
  return 0;
}

void uvc_share_stop(void) {
  if (!g_started)
    return;
  g_running = 0;
  pthread_join(g_thread, NULL);
  g_started = 0;
  g_camera_active = 0;
  /* If the UVC stream already stopped while the share service was active it
   * skipped disabling the VI device; the share service now owns the last
   * reference, so release it explicitly during app shutdown. */
  UVC_MPI_CFG cfg;
  memset(&cfg, 0, sizeof(cfg));
  cfg.vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id = 0;
  uvc_vi_disable_dev(cfg);
  LOG_INFO("webrtc share: stopped\n");
}

int uvc_share_vi_reserved(void) {
  return g_started && g_running;
}

int uvc_share_camera_active(void) {
  return g_started && g_camera_active;
}
