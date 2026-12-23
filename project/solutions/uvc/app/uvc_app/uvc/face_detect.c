// Face detection front-end based on RockIVA (RV1106 NPU).
//
// Pipeline:
//   VI ch2 (640x360 NV12, user frame) -> RockIVA DETECT (PFP model)
//   -> normalized face boxes (0..9999) -> osd.c overlay thread.
//
// The NN VI channel is sampled at about 10 fps; each pushed frame stays
// alive until RockIVA invokes its frame-release callback.

#include "face_detect.h"
#include "uvc_log.h"

#include "rk_comm_video.h"
#include "rk_mpi_mb.h"
#include "rk_mpi_sys.h"
#include "rk_mpi_vi.h"

#include "rockiva/rockiva_common.h"
#include "rockiva/rockiva_det_api.h"

#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define FACE_MODEL_FILE "object_detection_pfp.data"
#define FACE_DETECT_PERIOD_MS 100  // ~10 fps
#define FACE_PUSH_TIMEOUT_MS 300
#define FACE_DETECT_SCORE_MIN 50

static RockIvaHandle g_iva = NULL;
static int g_detect_inited = 0;
static pthread_t g_thread;
static volatile int g_running = 0;
static volatile int g_started = 0;

static int g_pipe_id = 0;
static int g_chn_id = 0;
static int g_width = 0;
static int g_height = 0;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_cond = PTHREAD_COND_INITIALIZER;
static UvcFaceSnapshot g_snapshot;
static uint32_t g_seq = 0;
static uint32_t g_push_id = 0;
static uint32_t g_released_id = 0;

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

static const char *select_model_dir(char *buf, size_t len) {
  const char *env = getenv("ROCKIVA_MODEL_PATH");
  const char *candidates[] = {
      "/oem/usr/share/rockiva/",
      "/usr/share/rockiva/",
      "/usr/local/share/rockiva/",
      NULL,
  };
  char path[256];

  if (env && env[0]) {
    snprintf(path, sizeof(path), "%s", env);
    size_t n = strlen(path);
    if (n + 1 < sizeof(path) && path[n - 1] != '/')
      strcat(path, "/");
    snprintf(path + strlen(path), sizeof(path) - strlen(path), "%s",
             FACE_MODEL_FILE);
    if (access(path, R_OK) == 0) {
      snprintf(buf, len, "%s", env);
      return buf;
    }
  }
  for (int i = 0; candidates[i]; i++) {
    snprintf(path, sizeof(path), "%s%s", candidates[i], FACE_MODEL_FILE);
    if (access(path, R_OK) == 0) {
      snprintf(buf, len, "%s", candidates[i]);
      return buf;
    }
  }
  snprintf(buf, len, "%s", candidates[0]);
  return buf;
}

static void rockiva_release_callback(const RockIvaReleaseFrames *releaseFrames,
                                     void *userdata) {
  (void)userdata;
  uint32_t count = 1;
  if (releaseFrames && releaseFrames->count)
    count = releaseFrames->count;

  pthread_mutex_lock(&g_lock);
  g_released_id += count;
  pthread_cond_broadcast(&g_cond);
  pthread_mutex_unlock(&g_lock);
}

static void rockiva_detect_callback(const RockIvaDetectResult *result,
                                    const RockIvaExecuteStatus status,
                                    void *userdata) {
  (void)userdata;
  UvcFaceSnapshot snap;
  memset(&snap, 0, sizeof(snap));

  if (result && status == ROCKIVA_SUCCESS) {
    for (uint32_t i = 0; i < result->objNum && snap.count < UVC_FACE_MAX_BOXES;
         i++) {
      const RockIvaObjectInfo *obj = &result->objInfo[i];
      if (obj->type != ROCKIVA_OBJECT_TYPE_FACE)
        continue;
      UvcFaceBox *box = &snap.boxes[snap.count];
      box->x1 = obj->rect.topLeft.x;
      box->y1 = obj->rect.topLeft.y;
      box->x2 = obj->rect.bottomRight.x;
      box->y2 = obj->rect.bottomRight.y;
      box->score = (int)obj->score;
      if (box->x1 < 0)
        box->x1 = 0;
      if (box->y1 < 0)
        box->y1 = 0;
      if (box->x2 > 9999)
        box->x2 = 9999;
      if (box->y2 > 9999)
        box->y2 = 9999;
      if (box->x2 <= box->x1 || box->y2 <= box->y1)
        continue;
      snap.count++;
    }
  }

  pthread_mutex_lock(&g_lock);
  g_seq++;
  snap.seq = g_seq;
  g_snapshot = snap;
  pthread_mutex_unlock(&g_lock);
}

static void *face_detect_thread(void *arg) {
  (void)arg;
  prctl(PR_SET_NAME, "faceDetectThread", 0, 0, 0);

  uint32_t frame_id = 0;
  uint32_t pushed = 0;
  uint32_t completed = 0;
  uint64_t total_wait_ms = 0;

  while (g_running) {
    uint64_t loop_start = now_ms();
    VIDEO_FRAME_INFO_S frame;
    memset(&frame, 0, sizeof(frame));

    RK_S32 ret = RK_MPI_VI_GetChnFrame(g_pipe_id, g_chn_id, &frame, 100);
    if (ret != RK_SUCCESS) {
      if (!g_running)
        break;
      usleep(20 * 1000);
      continue;
    }

    if (!g_running) {
      RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);
      break;
    }

    MB_BLK blk = frame.stVFrame.pMbBlk;
    if (!blk) {
      RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);
      continue;
    }

    uint32_t width = frame.stVFrame.u32Width ? frame.stVFrame.u32Width : g_width;
    uint32_t height =
        frame.stVFrame.u32Height ? frame.stVFrame.u32Height : g_height;
    int fd = RK_MPI_MB_Handle2Fd(blk);
    if (fd < 0) {
      LOG_WARN("face detect: invalid frame fd %d\n", fd);
      RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);
      continue;
    }

    RockIvaImage image;
    memset(&image, 0, sizeof(image));
    image.frameId = frame_id++;
    image.info.width = width;
    image.info.height = height;
    image.info.format = ROCKIVA_IMAGE_FORMAT_YUV420SP_NV12;
    image.info.transformMode = ROCKIVA_IMAGE_TRANSFORM_NONE;
    image.dataAddr = NULL;
    image.dataPhyAddr = NULL;
    image.dataFd = fd;

    pthread_mutex_lock(&g_lock);
    uint32_t expect = ++g_push_id;
    pthread_mutex_unlock(&g_lock);

    uint64_t wait_start = now_ms();
    ret = ROCKIVA_PushFrame(g_iva, &image, NULL);
    if (ret == ROCKIVA_RET_SUCCESS) {
      struct timespec ts;
      clock_gettime(CLOCK_REALTIME, &ts);
      ts.tv_nsec += FACE_PUSH_TIMEOUT_MS * 1000000LL;
      if (ts.tv_nsec >= 1000000000LL) {
        ts.tv_sec += ts.tv_nsec / 1000000000LL;
        ts.tv_nsec %= 1000000000LL;
      }

      pthread_mutex_lock(&g_lock);
      while (g_released_id < expect) {
        int rc = pthread_cond_timedwait(&g_cond, &g_lock, &ts);
        if (rc == ETIMEDOUT)
          break;
      }
      int released = (g_released_id >= expect);
      pthread_mutex_unlock(&g_lock);
      if (!released)
        LOG_WARN("face detect: timeout waiting frame %u release\n",
                 image.frameId);
      else
        completed++;
      pushed++;
      total_wait_ms += now_ms() - wait_start;
    } else {
      if (frame_id <= 3)
        LOG_WARN("face detect: ROCKIVA_PushFrame failed %d\n", ret);
    }

    RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);

    if (pushed >= 100 && pushed % 100 == 0) {
      pthread_mutex_lock(&g_lock);
      int faces = g_snapshot.count;
      pthread_mutex_unlock(&g_lock);
      LOG_INFO("face detect: %u pushed, %u done, avg wait %llu ms, faces %d\n",
               pushed, completed,
               (unsigned long long)(total_wait_ms / (pushed ? pushed : 1)),
               faces);
      total_wait_ms = 0;
    }

    uint64_t cost = now_ms() - loop_start;
    if (g_running && cost < FACE_DETECT_PERIOD_MS)
      usleep((useconds_t)((FACE_DETECT_PERIOD_MS - cost) * 1000ULL));
  }

  LOG_INFO("face detect thread exit\n");
  return NULL;
}

int face_detect_start(const UVC_MPI_CFG *cfg) {
  if (!cfg)
    return -1;
  if (g_started)
    return 0;

  int width = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_NN].assign_width;
  int height = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_NN].assign_height;
  if (width <= 0 || height <= 0) {
    width = 640;
    height = 360;
  }
  width &= ~1;
  height &= ~1;

  char model_dir[ROCKIVA_PATH_LENGTH];
  select_model_dir(model_dir, sizeof(model_dir));

  char model_file[256];
  snprintf(model_file, sizeof(model_file), "%s%s", model_dir, FACE_MODEL_FILE);
  if (access(model_file, R_OK) != 0) {
    LOG_ERROR("face detect: model not found: %s\n", model_file);
    return -1;
  }

  RockIvaInitParam params;
  memset(&params, 0, sizeof(params));
  params.logLevel = ROCKIVA_LOG_ERROR;
  snprintf(params.modelPath, sizeof(params.modelPath), "%s", model_dir);
  params.coreMask = 0x04;
  params.detModel = ROCKIVA_DET_MODEL_PFP;
  params.imageInfo.width = (uint16_t)width;
  params.imageInfo.height = (uint16_t)height;
  params.imageInfo.format = ROCKIVA_IMAGE_FORMAT_YUV420SP_NV12;
  params.imageInfo.transformMode = ROCKIVA_IMAGE_TRANSFORM_NONE;

  RockIvaRetCode ret =
      ROCKIVA_Init(&g_iva, ROCKIVA_MODE_VIDEO, &params, NULL);
  if (ret != ROCKIVA_RET_SUCCESS || !g_iva) {
    LOG_ERROR("face detect: ROCKIVA_Init failed %d\n", ret);
    g_iva = NULL;
    return -1;
  }
  ROCKIVA_SetFrameReleaseCallback(g_iva, rockiva_release_callback);

  RockIvaDetTaskParams det_params;
  memset(&det_params, 0, sizeof(det_params));
  det_params.detObjectType =
      ROCKIVA_OBJECT_TYPE_BITMASK(ROCKIVA_OBJECT_TYPE_FACE);
  det_params.scores[0] = FACE_DETECT_SCORE_MIN;
  det_params.min_det_count = 1;

  ret = ROCKIVA_DETECT_Init(g_iva, &det_params, rockiva_detect_callback);
  if (ret != ROCKIVA_RET_SUCCESS) {
    LOG_ERROR("face detect: ROCKIVA_DETECT_Init failed %d\n", ret);
    ROCKIVA_Release(g_iva);
    g_iva = NULL;
    return -1;
  }
  g_detect_inited = 1;

  char version[64] = {0};
  if (ROCKIVA_GetVersion(sizeof(version), version) == ROCKIVA_RET_SUCCESS)
    LOG_INFO("face detect: RockIVA %s, model %s, input %dx%d\n", version,
             model_file, width, height);
  else
    LOG_INFO("face detect: model %s, input %dx%d\n", model_file, width, height);

  g_pipe_id = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_NN].dev_id;
  g_chn_id = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_NN].channel_id;
  g_width = width;
  g_height = height;
  if (g_chn_id == cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].channel_id)
    LOG_WARN("face detect: NN channel %d equals UVC channel!\n", g_chn_id);

  pthread_mutex_lock(&g_lock);
  memset(&g_snapshot, 0, sizeof(g_snapshot));
  g_seq++;
  g_snapshot.seq = g_seq;
  g_push_id = 0;
  g_released_id = 0;
  pthread_mutex_unlock(&g_lock);

  g_running = 1;
  if (pthread_create(&g_thread, NULL, face_detect_thread, NULL) != 0) {
    LOG_ERROR("face detect: pthread_create failed\n");
    g_running = 0;
    ROCKIVA_DETECT_Release(g_iva);
    g_detect_inited = 0;
    ROCKIVA_Release(g_iva);
    g_iva = NULL;
    return -1;
  }
  g_started = 1;
  return 0;
}

void face_detect_stop(void) {
  if (!g_started)
    return;

  g_running = 0;
  pthread_mutex_lock(&g_lock);
  pthread_cond_broadcast(&g_cond);
  pthread_mutex_unlock(&g_lock);

  pthread_join(g_thread, NULL);

  if (g_iva) {
    ROCKIVA_WaitFinish(g_iva, -1, 1000);
    if (g_detect_inited) {
      ROCKIVA_DETECT_Release(g_iva);
      g_detect_inited = 0;
    }
    ROCKIVA_Release(g_iva);
    g_iva = NULL;
  }

  pthread_mutex_lock(&g_lock);
  memset(&g_snapshot, 0, sizeof(g_snapshot));
  g_seq++;
  g_snapshot.seq = g_seq;
  pthread_mutex_unlock(&g_lock);

  g_started = 0;
}

void face_detect_get_latest(UvcFaceSnapshot *snapshot) {
  if (!snapshot)
    return;
  pthread_mutex_lock(&g_lock);
  *snapshot = g_snapshot;
  pthread_mutex_unlock(&g_lock);
}

int face_detect_is_running(void) { return g_started && g_running; }
