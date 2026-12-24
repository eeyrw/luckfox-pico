// Small-resolution VI channel -> RVE Hist -> OSD snapshot.
#include "uvc_rve_stats.h"
#include "uvc_log.h"

#include "rk_mpi_mb.h"
#include "rk_mpi_mmz.h"
#include "rk_mpi_sys.h"
#include "rk_mpi_vi.h"
#include "rockive/rk_mpi_ive.h"
#include "uvc_video.h"

#include <pthread.h>
#include <stdbool.h>
#include <string.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define RVE_STATS_WIDTH 320
#define RVE_STATS_HEIGHT 180
#define RVE_STATS_PERIOD_MS 80 // about 12 fps

static pthread_t g_thread;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static volatile int g_running;
static int g_started;
static int g_pipe_id;
static int g_chn_id;
static MB_BLK g_hist_blk;
static IVE_MEM_INFO_S g_hist_mem;
static UvcRveStatsSnapshot g_snapshot;
static uint32_t g_seq;
static uint32_t g_frame_count;
static uint32_t g_job_count;
static uint64_t g_last_log_ms;

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

static int choose_free_chn(const UVC_MPI_CFG *cfg) {
  int used[4] = {0};
  int uvc_chn = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id;
  int nn_chn = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_NN].channel_id;
  if (uvc_chn >= 0 && uvc_chn < 4)
    used[uvc_chn] = 1;
  if (cfg->common_cfg.nn_enable && nn_chn >= 0 && nn_chn < 4)
    used[nn_chn] = 1;
  for (int i = 0; i < 4; i++) {
    if (!used[i])
      return i;
  }
  return -1;
}

static int vi_stats_channel_create(int pipe, int chn, int width, int height) {
  VI_CHN_ATTR_S attr;
  memset(&attr, 0, sizeof(attr));
  attr.stSize.u32Width = (RK_U32)width;
  attr.stSize.u32Height = (RK_U32)height;
  attr.enPixelFormat = RK_FMT_YUV420SP;
  attr.enDynamicRange = DYNAMIC_RANGE_SDR8;
  attr.enVideoFormat = VIDEO_FORMAT_LINEAR;
  attr.enCompressMode = COMPRESS_MODE_NONE;
  attr.u32Depth = 1;
  attr.stFrameRate.s32SrcFrameRate = -1;
  attr.stFrameRate.s32DstFrameRate = -1;
  attr.stIspOpt.bNoUseLibV4L2 = RK_FALSE;
  attr.stIspOpt.u32BufCount = 2;
  attr.stIspOpt.u32BufSize = 0;
  attr.stIspOpt.enMemoryType = VI_V4L2_MEMORY_TYPE_DMABUF;

  RK_S32 ret = RK_MPI_VI_SetChnAttr(pipe, chn, &attr);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve stats: VI SetChnAttr(%d,%d) failed %#x\n", pipe, chn, ret);
    return -1;
  }
  ret = RK_MPI_VI_EnableChn(pipe, chn);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve stats: VI EnableChn(%d,%d) failed %#x\n", pipe, chn, ret);
    return -1;
  }
  return 0;
}

static void update_snapshot(const RK_U32 *hist, uint32_t cost_ms) {
  uint32_t bars[UVC_RVE_HIST_BARS];
  uint64_t total = 0;
  uint64_t sum = 0;
  uint32_t bar_max = 0;

  memset(bars, 0, sizeof(bars));
  for (int i = 0; i < UVC_RVE_HIST_BINS; i++) {
    RK_U32 v = hist[i];
    total += v;
    sum += (uint64_t)i * v;
    uint32_t bin = (uint32_t)i * UVC_RVE_HIST_BARS / UVC_RVE_HIST_BINS;
    bars[bin] += v;
  }
  for (int i = 0; i < UVC_RVE_HIST_BARS; i++) {
    if (bars[i] > bar_max)
      bar_max = bars[i];
  }

  pthread_mutex_lock(&g_lock);
  g_seq++;
  g_snapshot.seq = g_seq;
  g_snapshot.frame_count = g_frame_count;
  g_snapshot.total_pixels = (uint32_t)total;
  g_snapshot.mean = total ? (uint32_t)(sum / total) : 0;
  memcpy(g_snapshot.bars, bars, sizeof(bars));
  g_snapshot.bar_max = bar_max;
  g_snapshot.rve_jobs = g_job_count;
  g_snapshot.last_cost_ms = cost_ms;
  pthread_mutex_unlock(&g_lock);
}

static void *rve_stats_thread(void *arg) {
  (void)arg;
  prctl(PR_SET_NAME, "rveStatsThread", 0, 0, 0);

  while (g_running) {
    uint64_t loop_start = now_ms();
    VIDEO_FRAME_INFO_S frame;
    memset(&frame, 0, sizeof(frame));
    RK_S32 ret = RK_MPI_VI_GetChnFrame(g_pipe_id, g_chn_id, &frame, 100);
    if (ret != RK_SUCCESS) {
      if (!g_running)
        break;
      usleep(10 * 1000);
      continue;
    }

    uint32_t width = frame.stVFrame.u32Width;
    uint32_t height = frame.stVFrame.u32Height;
    MB_BLK blk = frame.stVFrame.pMbBlk;
    if (blk && width && height) {
      RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE);

      IVE_SRC_IMAGE_S src;
      memset(&src, 0, sizeof(src));
      src.enType = IVE_IMAGE_TYPE_U8C1;
      src.u32Width = width;
      src.u32Height = height;
      src.au32Stride[0] = frame.stVFrame.u32VirWidth
                              ? frame.stVFrame.u32VirWidth
                              : width;
      src.au64PhyAddr[0] = RK_MPI_MB_Handle2PhysAddr(blk);
      src.au64VirAddr[0] =
          (RK_U64)(uintptr_t)RK_MPI_MB_Handle2VirAddr(blk);

      uint64_t t0 = now_ms();
      IVE_HANDLE handle = 0;
      bool hist_ok = false;
      ret = RK_MPI_IVE_Hist(&handle, &src, &g_hist_mem, RK_TRUE);
      if (ret == RK_SUCCESS) {
        bool finish = false;
        do {
          ret = RK_MPI_IVE_Query(handle, &finish, true);
        } while (ret == ERR_IVE_QUERY_TIMEOUT);
        if (ret == RK_SUCCESS && finish) {
          hist_ok = true;
        } else {
          LOG_WARN("rve stats: Hist query ret=%#x finish=%d\n", ret, finish);
        }
      } else {
        LOG_WARN("rve stats: RK_MPI_IVE_Hist failed %#x\n", ret);
      }

      if (hist_ok) {
        uint32_t cost_ms = (uint32_t)(now_ms() - t0);
        const RK_U32 *hist =
            (const RK_U32 *)(uintptr_t)g_hist_mem.u64VirAddr;
        ++g_frame_count;
        ++g_job_count;
        update_snapshot(hist, cost_ms);
        uint64_t now = now_ms();
        if (g_frame_count <= 3 || (g_frame_count % 100) == 0 ||
            (now - g_last_log_ms) >= 5000) {
          UvcRveStatsSnapshot snap;
          rve_stats_get_latest(&snap);
          LOG_INFO("rve stats: frame %u %ux%u mean=%u max_bar=%u cost=%ums\n",
                   g_frame_count, width, height, snap.mean, snap.bar_max,
                   cost_ms);
          g_last_log_ms = now;
        }
      }
    }
    RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);

    uint64_t elapsed = now_ms() - loop_start;
    if (g_running && elapsed < RVE_STATS_PERIOD_MS)
      usleep((useconds_t)((RVE_STATS_PERIOD_MS - elapsed) * 1000ULL));
  }

  LOG_INFO("rve stats: thread exit after %u frames\n", g_frame_count);
  return NULL;
}

int rve_stats_start(const UVC_MPI_CFG *cfg) {
  if (!cfg)
    return -1;
  if (g_started)
    return 0;

  g_pipe_id = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  g_chn_id = choose_free_chn(cfg);
  if (g_chn_id < 0) {
    LOG_ERROR("rve stats: no free VI channel\n");
    return -1;
  }

  RK_S32 ret = RK_MPI_IVE_Init();
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve stats: RK_MPI_IVE_Init failed %#x\n", ret);
    return -1;
  }

  ret = RK_MPI_MMZ_Alloc(&g_hist_blk,
                         UVC_RVE_HIST_BINS * sizeof(RK_U32),
                         RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE);
  if (ret != RK_SUCCESS || !g_hist_blk) {
    LOG_ERROR("rve stats: MMZ alloc failed %#x\n", ret);
    g_hist_blk = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }
  memset(&g_hist_mem, 0, sizeof(g_hist_mem));
  g_hist_mem.u64PhyAddr = RK_MPI_MMZ_Handle2PhysAddr(g_hist_blk);
  g_hist_mem.u64VirAddr =
      (RK_U64)(uintptr_t)RK_MPI_MMZ_Handle2VirAddr(g_hist_blk);
  g_hist_mem.u32Size = UVC_RVE_HIST_BINS * sizeof(RK_U32);

  if (vi_stats_channel_create(g_pipe_id, g_chn_id, RVE_STATS_WIDTH,
                              RVE_STATS_HEIGHT) != 0) {
    RK_MPI_MMZ_Free(g_hist_blk);
    g_hist_blk = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }

  pthread_mutex_lock(&g_lock);
  memset(&g_snapshot, 0, sizeof(g_snapshot));
  g_frame_count = 0;
  g_job_count = 0;
  g_seq = 0;
  g_last_log_ms = 0;
  pthread_mutex_unlock(&g_lock);

  g_running = 1;
  if (pthread_create(&g_thread, NULL, rve_stats_thread, NULL) != 0) {
    LOG_ERROR("rve stats: pthread_create failed\n");
    g_running = 0;
    RK_MPI_VI_DisableChn(g_pipe_id, g_chn_id);
    RK_MPI_MMZ_Free(g_hist_blk);
    g_hist_blk = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }

  g_started = 1;
  LOG_INFO("rve stats: ready pipe=%d chn=%d size=%dx%d\n", g_pipe_id,
           g_chn_id, RVE_STATS_WIDTH, RVE_STATS_HEIGHT);
  return 0;
}

void rve_stats_stop(void) {
  if (!g_started)
    return;
  g_running = 0;
  pthread_join(g_thread, NULL);
  g_started = 0;

  RK_MPI_VI_DisableChn(g_pipe_id, g_chn_id);
  if (g_hist_blk) {
    RK_MPI_MMZ_Free(g_hist_blk);
    g_hist_blk = NULL;
  }
  RK_MPI_IVE_Deinit();
  LOG_INFO("rve stats: stopped after %u frames\n", g_frame_count);
}

void rve_stats_get_latest(UvcRveStatsSnapshot *snapshot) {
  if (!snapshot)
    return;
  pthread_mutex_lock(&g_lock);
  *snapshot = g_snapshot;
  pthread_mutex_unlock(&g_lock);
}

int rve_stats_is_running(void) { return g_started && g_running; }
