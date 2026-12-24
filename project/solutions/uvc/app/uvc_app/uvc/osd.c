/*
 * Copyright (C) 2019 Rockchip Electronics Co., Ltd.
 *
 * Face bounding-box overlay attached to the UVC VENC channel.
 *
 * The RV1106 RGN path used by this vendor build reliably renders smaller
 * RK_FMT_RGBA8888 overlay canvases, while a single 1280x720 canvas was not
 * applied to the VENC output.  Cover the frame with tiled <=640x368 overlay
 * regions and draw each border segment clipped to every tile it intersects.
 */

#include "osd.h"
#include "face_detect.h"
#include "uvc_rve_stats.h"
#include "uvc_log.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define OSD_TILE_W 640
#define OSD_TILE_H 368
#define OSD_MAX_TILES 16
#define OSD_MAX_LAYERS 8
#define OSD_STALE_TIMEOUT_MS 500
#define OSD_BOX_PIXEL 0xFFFFFFFFu

typedef struct {
  RGN_HANDLE handle;
  int x;
  int y;
  int w;
  int h;
} OsdTile;

static OsdTile g_tiles[OSD_MAX_TILES];
static int g_tile_count = 0;
static MPP_CHN_S g_chn;
static pthread_t g_thread;
static volatile int g_run = 0;
static int g_thread_started = 0;
static int g_width = 0;
static int g_height = 0;
static int g_line_px = 2;

static uint64_t monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

static void fill_rect_clipped(uint32_t *base, uint32_t stride, uint32_t ch,
                              uint32_t cw, int tx, int ty, int gx0, int gy0,
                              int gx1, int gy1, uint32_t val) {
  int x0 = gx0 - tx;
  int y0 = gy0 - ty;
  int x1 = gx1 - tx;
  int y1 = gy1 - ty;
  if (x0 < 0)
    x0 = 0;
  if (y0 < 0)
    y0 = 0;
  if (x1 > (int)cw)
    x1 = (int)cw;
  if (y1 > (int)ch)
    y1 = (int)ch;
  if (x1 <= x0 || y1 <= y0)
    return;
  for (int y = y0; y < y1; y++) {
    uint32_t *row = base + (size_t)y * stride;
    for (int x = x0; x < x1; x++)
      row[x] = val;
  }
}

static void draw_box_on_tile(uint32_t *base, uint32_t stride, uint32_t ch,
                             const OsdTile *tile, int x0, int y0, int x1,
                             int y1, int thickness) {
  if (x0 < 0)
    x0 = 0;
  if (y0 < 0)
    y0 = 0;
  if (x1 > g_width)
    x1 = g_width;
  if (y1 > g_height)
    y1 = g_height;
  if (x1 - x0 < 2 || y1 - y0 < 2)
    return;

  if (thickness < 1)
    thickness = 1;
  if (thickness > (x1 - x0) / 2)
    thickness = (x1 - x0) / 2;
  if (thickness > (y1 - y0) / 2)
    thickness = (y1 - y0) / 2;
  if (thickness < 1)
    thickness = 1;

  int top_end = y0 + thickness;
  int bottom_start = y1 - thickness;

  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, y0, x1,
                    top_end, OSD_BOX_PIXEL);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0,
                    bottom_start, x1, y1, OSD_BOX_PIXEL);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, top_end,
                    x0 + thickness, bottom_start, OSD_BOX_PIXEL);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y,
                    x1 - thickness, top_end, x1, bottom_start, OSD_BOX_PIXEL);
}

static void draw_rve_stats_on_tile(uint32_t *base, uint32_t stride, uint32_t ch,
                                   const OsdTile *tile,
                                   const UvcRveStatsSnapshot *stats) {
  int pw = g_width >= 1280 ? 420 : 280;
  int ph = g_height >= 720 ? 130 : 86;
  int x0 = 12;
  int y0 = 12;
  int x1 = x0 + pw;
  int y1 = y0 + ph;
  if (x0 < 0)
    x0 = 0;
  if (y0 < 0)
    y0 = 0;
  if (x1 > g_width)
    x1 = g_width;
  if (y1 > g_height)
    y1 = g_height;
  if (x1 - x0 < 40 || y1 - y0 < 24)
    return;

  const uint32_t panel_color = 0xFF181818u;
  /* Top-left panel stays in tile 0 on every resolution. */
  const uint32_t border_color = 0xFF707070u;
  const uint32_t bar_color = 0xFFE0E0E0u;
  const uint32_t mean_color = 0xFFFFFFFFu;
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, y0, x1,
                    y1, panel_color);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, y0, x1,
                    y0 + 1, border_color);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, y1 - 1,
                    x1, y1, border_color);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x0, y0,
                    x0 + 1, y1, border_color);
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, x1 - 1, y0,
                    x1, y1, border_color);

  int inner_x0 = x0 + 6;
  int inner_y0 = y0 + 6;
  int inner_x1 = x1 - 6;
  int inner_y1 = y1 - 7;
  int inner_w = inner_x1 - inner_x0;
  int inner_h = inner_y1 - inner_y0;
  if (inner_w <= 0 || inner_h <= 0)
    return;

  uint32_t max_val = stats->bar_max ? stats->bar_max : 1;
  int slot = inner_w / UVC_RVE_HIST_BARS;
  if (slot < 2)
    slot = 2;
  int bar_w = slot > 1 ? slot - 1 : 1;
  for (int i = 0; i < UVC_RVE_HIST_BARS; i++) {
    int bx0 = inner_x0 + i * slot;
    if (bx0 >= inner_x1)
      break;
    int bx1 = bx0 + bar_w;
    if (bx1 > inner_x1)
      bx1 = inner_x1;
    int bh = (int)((uint64_t)stats->bars[i] * (uint64_t)inner_h / max_val);
    if (bh < 1 && stats->bars[i] > 0)
      bh = 1;
    if (bh > inner_h)
      bh = inner_h;
    if (bh > 0)
      fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, bx0,
                        inner_y1 - bh, bx1, inner_y1, bar_color);
  }

  int mx = inner_x0 +
           (int)((uint64_t)stats->mean * (uint64_t)(inner_w - 1) / 255);
  if (mx >= inner_x1)
    mx = inner_x1 - 1;
  fill_rect_clipped(base, stride, ch, tile->w, tile->x, tile->y, mx, inner_y0,
                    mx + 2 > inner_x1 ? inner_x1 : mx + 2, inner_y1,
                    mean_color);
}

static int osd_update_canvas(const UvcFaceSnapshot *snap, int count) {
  UvcRveStatsSnapshot stats;
  memset(&stats, 0, sizeof(stats));
  rve_stats_get_latest(&stats);
  int show_stats = rve_stats_is_running() && stats.frame_count > 0;

  for (int t = 0; t < g_tile_count; t++) {
    const OsdTile *tile = &g_tiles[t];
    RGN_CANVAS_INFO_S info;
    memset(&info, 0, sizeof(info));
    RK_S32 ret = RK_MPI_RGN_GetCanvasInfo(tile->handle, &info);
    if (ret != RK_SUCCESS || !info.u64VirAddr) {
      LOG_ERROR("face osd: GetCanvasInfo(%d) failed: %#x\n", tile->handle,
                ret);
      continue;
    }

    uint32_t *base = (uint32_t *)(uintptr_t)info.u64VirAddr;
    uint32_t stride = info.u32VirWidth;
    uint32_t ch = info.u32VirHeight;
    if (stride < 4 || ch < 1)
      continue;

    size_t bytes = (size_t)stride * ch * sizeof(uint32_t);
    memset(base, 0, bytes);
    for (int i = 0; i < count && i < UVC_FACE_MAX_BOXES; i++) {
      const UvcFaceBox *box = &snap->boxes[i];
      int x0 = box->x1 * g_width / 10000;
      int y0 = box->y1 * g_height / 10000;
      int x1 = box->x2 * g_width / 10000;
      int y1 = box->y2 * g_height / 10000;
      draw_box_on_tile(base, stride, ch, tile, x0, y0, x1, y1, g_line_px);
    }
    if (show_stats)
      draw_rve_stats_on_tile(base, stride, ch, tile, &stats);

    ret = RK_MPI_RGN_UpdateCanvas(tile->handle);
    if (ret != RK_SUCCESS)
      LOG_ERROR("face osd: UpdateCanvas(%d) failed: %#x\n", tile->handle,
                ret);
  }
  return 0;
}

static void *osd_thread(void *arg) {
  (void)arg;
  prctl(PR_SET_NAME, "uvcFaceOsd", 0, 0, 0);

  uint32_t last_seen_seq = 0;
  int last_logged_count = -1;
  uint64_t last_result_ms = monotonic_ms();
  int test_box = getenv("UVC_FACE_TEST_BOX") ? 1 : 0;

  while (g_run) {
    usleep(40 * 1000);

    UvcFaceSnapshot snap;
    face_detect_get_latest(&snap);
    uint64_t now = monotonic_ms();

    if (snap.seq != last_seen_seq) {
      last_seen_seq = snap.seq;
      last_result_ms = now;
    }

    int fresh = face_detect_is_running() &&
                (now - last_result_ms <= OSD_STALE_TIMEOUT_MS);
    int count = fresh ? snap.count : 0;
    if (count > UVC_FACE_MAX_BOXES)
      count = UVC_FACE_MAX_BOXES;

    if (test_box && count == 0) {
      memset(&snap, 0, sizeof(snap));
      snap.boxes[0].x1 = 2000;
      snap.boxes[0].y1 = 1500;
      snap.boxes[0].x2 = 6000;
      snap.boxes[0].y2 = 8500;
      snap.boxes[0].score = 99;
      count = 1;
    }

    if (osd_update_canvas(&snap, count) != 0)
      continue;

    if (count != last_logged_count) {
      LOG_INFO("face overlay: %d face(s)\n", count);
      last_logged_count = count;
    }
  }

  LOG_INFO("face osd thread exit\n");
  return NULL;
}

static void osd_destroy_tiles(void) {
  for (int i = 0; i < g_tile_count; i++) {
    RK_S32 ret = RK_MPI_RGN_DetachFromChn(g_tiles[i].handle, &g_chn);
    if (ret != RK_SUCCESS)
      LOG_WARN("face osd: DetachFromChn(%d) failed: %#x\n",
               g_tiles[i].handle, ret);
    ret = RK_MPI_RGN_Destroy(g_tiles[i].handle);
    if (ret != RK_SUCCESS)
      LOG_WARN("face osd: Destroy(%d) failed: %#x\n", g_tiles[i].handle,
               ret);
  }
  g_tile_count = 0;
}

static int osd_create_tiles(void) {
  int fw = (g_width + 15) & ~15;
  int fh = (g_height + 15) & ~15;
  int tile_w = OSD_TILE_W;
  int tile_h = OSD_TILE_H;
  if (g_width > 1280 && g_height > 720) {
    /* 2x2=4 tiles for 1080p; 9 smaller tiles exceed the working VENC/RGN
     * overlay-layer setup (layers 0..7) and the overlay is not applied. */
    tile_w = 960;
    tile_h = 544;
  }
  int idx = 0;

  for (int ty = 0; ty < fh; ty += tile_h) {
    int th = fh - ty;
    if (th > tile_h)
      th = tile_h;
    for (int tx = 0; tx < fw; tx += tile_w) {
      int tw = fw - tx;
      if (tw > tile_w)
        tw = tile_w;
      if (idx >= OSD_MAX_TILES) {
        LOG_ERROR("face osd: too many tiles for %dx%d\n", g_width, g_height);
        goto fail;
      }

      RGN_ATTR_S attr;
      RGN_CHN_ATTR_S chn_attr;
      memset(&attr, 0, sizeof(attr));
      attr.enType = OVERLAY_RGN;
      attr.unAttr.stOverlay.enPixelFmt = RK_FMT_RGBA8888;
      attr.unAttr.stOverlay.stSize.u32Width = tw;
      attr.unAttr.stOverlay.stSize.u32Height = th;
      attr.unAttr.stOverlay.u32ClutNum = 0;

      RGN_HANDLE handle = idx;
      RK_S32 ret = RK_MPI_RGN_Create(handle, &attr);
      if (ret != RK_SUCCESS) {
        LOG_ERROR("face osd: Create(%d) failed: %#x\n", handle, ret);
        goto fail;
      }

      memset(&chn_attr, 0, sizeof(chn_attr));
      chn_attr.bShow = RK_TRUE;
      chn_attr.enType = OVERLAY_RGN;
      chn_attr.unChnAttr.stOverlayChn.stPoint.s32X = tx;
      chn_attr.unChnAttr.stOverlayChn.stPoint.s32Y = ty;
      chn_attr.unChnAttr.stOverlayChn.u32BgAlpha = 0;
      chn_attr.unChnAttr.stOverlayChn.u32FgAlpha = 255;
      chn_attr.unChnAttr.stOverlayChn.u32Layer = handle % OSD_MAX_LAYERS;
      chn_attr.unChnAttr.stOverlayChn.stQpInfo.bEnable = RK_FALSE;
      chn_attr.unChnAttr.stOverlayChn.stInvertColor.bInvColEn = RK_FALSE;

      ret = RK_MPI_RGN_AttachToChn(handle, &g_chn, &chn_attr);
      if (ret != RK_SUCCESS) {
        LOG_ERROR("face osd: AttachToChn(%d) failed: %#x\n", handle, ret);
        RK_MPI_RGN_Destroy(handle);
        goto fail;
      }

      g_tiles[idx].handle = handle;
      g_tiles[idx].x = tx;
      g_tiles[idx].y = ty;
      g_tiles[idx].w = tw;
      g_tiles[idx].h = th;
      idx++;
    }
  }

  g_tile_count = idx;
  LOG_INFO("face osd: %d tile(s) <=%dx%d region, VENC chn %d\n", g_tile_count,
           tile_w, tile_h, g_chn.s32ChnId);
  return 0;

fail:
  g_tile_count = idx;
  osd_destroy_tiles();
  return -1;
}

RK_S32 osd_start(UVC_MPI_CFG *uvcCfg) {
  if (!uvcCfg)
    return -1;
  if (g_run)
    return 0;

  g_width = uvcCfg->uvc_cfg.width;
  g_height = uvcCfg->uvc_cfg.height;
  if (g_width <= 0 || g_height <= 0) {
    LOG_ERROR("face osd: invalid stream size %dx%d\n", g_width, g_height);
    return -1;
  }
  g_line_px = g_height > 720 ? 4 : 2;

  memset(&g_chn, 0, sizeof(g_chn));
  g_chn.enModId = RK_ID_VENC;
  g_chn.s32DevId = 0;
  g_chn.s32ChnId = uvcCfg->venc_cfg.common_cfg.channel_id;

  if (osd_create_tiles() != 0)
    return -1;

  UvcFaceSnapshot init_snap;
  memset(&init_snap, 0, sizeof(init_snap));
  int init_count = 0;
  if (getenv("UVC_FACE_TEST_BOX")) {
    init_snap.boxes[0].x1 = 2000;
    init_snap.boxes[0].y1 = 1500;
    init_snap.boxes[0].x2 = 6000;
    init_snap.boxes[0].y2 = 8500;
    init_count = 1;
  }
  osd_update_canvas(&init_snap, init_count);

  g_run = 1;
  if (pthread_create(&g_thread, NULL, osd_thread, NULL) != 0) {
    LOG_ERROR("face osd: pthread_create failed\n");
    g_run = 0;
    osd_destroy_tiles();
    return -1;
  }
  g_thread_started = 1;
  LOG_INFO("face osd: overlay %dx%d attached to VENC chn %d\n", g_width,
           g_height, g_chn.s32ChnId);
  return 0;
}

RK_S32 osd_stop(UVC_MPI_CFG *uvcCfg) {
  (void)uvcCfg;
  g_run = 0;
  if (g_thread_started) {
    pthread_join(g_thread, NULL);
    g_thread_started = 0;
  }
  osd_destroy_tiles();
  return 0;
}
