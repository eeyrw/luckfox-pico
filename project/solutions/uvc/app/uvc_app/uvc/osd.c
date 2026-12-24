/*
 * Copyright (C) 2019 Rockchip Electronics Co., Ltd.
 *
 * Face bounding-box overlay attached to the UVC VENC channel.
 *
 * RV1106 vendor RGN cannot apply one large full-frame RGBA canvas reliably,
 * so face boxes are drawn on small tiled overlay regions.  The regions are
 * prepared first and committed back-to-back to minimize cross-tile tearing.
 * The RVE statistics panel uses its own single small region (no tile seams)
 * and both paths only update canvases when their content actually changes.
 */

#include "osd.h"
#include "face_detect.h"
#include "uvc_rve_stats.h"
#include "uvc_log.h"

#include <pthread.h>
#include <stdbool.h>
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
#define OSD_STATS_X 12
#define OSD_STATS_Y 12

typedef struct {
  RGN_HANDLE handle;
  int x;
  int y;
  int w;
  int h;
} OsdTile;

static OsdTile g_tiles[OSD_MAX_TILES];
static int g_tile_count = 0;
static OsdTile g_stats_tile;
static int g_stats_tile_created = 0;
static MPP_CHN_S g_chn;
static pthread_t g_thread;
static volatile int g_run = 0;
static int g_thread_started = 0;
static int g_width = 0;
static int g_height = 0;
static int g_line_px = 2;

static UvcFaceSnapshot g_prev_snap;
static int g_prev_count = 0;
static bool g_prev_valid = false;
static bool g_stats_valid = false;
static bool g_last_show_stats = false;
static uint32_t g_last_stats_seq = 0;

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

static void stats_panel_rect(int *x, int *y, int *w, int *h) {
  *x = OSD_STATS_X;
  *y = OSD_STATS_Y;
  *w = g_width >= 1280 ? 432 : 288;
  *h = g_height >= 720 ? 144 : 96;
}

static void draw_rve_stats_on_tile(uint32_t *base, uint32_t stride, uint32_t ch,
                                   const OsdTile *tile,
                                   const UvcRveStatsSnapshot *stats) {
  int x0 = tile->x;
  int y0 = tile->y;
  int x1 = x0 + tile->w;
  int y1 = y0 + tile->h;
  if (x1 - x0 < 40 || y1 - y0 < 24)
    return;

  const uint32_t panel_color = 0xFF181818u;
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

static int face_snapshots_equal(const UvcFaceSnapshot *a, int ac,
                                const UvcFaceSnapshot *b, int bc) {
  if (ac != bc)
    return 0;
  for (int i = 0; i < ac && i < UVC_FACE_MAX_BOXES; i++) {
    const UvcFaceBox *ab = &a->boxes[i];
    const UvcFaceBox *bb = &b->boxes[i];
    if (ab->x1 != bb->x1 || ab->y1 != bb->y1 || ab->x2 != bb->x2 ||
        ab->y2 != bb->y2)
      return 0;
  }
  return 1;
}

static void mark_box_tiles(const UvcFaceSnapshot *snap, int count,
                           uint8_t *dirty) {
  for (int i = 0; i < count && i < UVC_FACE_MAX_BOXES; i++) {
    const UvcFaceBox *box = &snap->boxes[i];
    int x0 = box->x1 * g_width / 10000 - g_line_px - 2;
    int y0 = box->y1 * g_height / 10000 - g_line_px - 2;
    int x1 = box->x2 * g_width / 10000 + g_line_px + 2;
    int y1 = box->y2 * g_height / 10000 + g_line_px + 2;
    if (x0 < 0)
      x0 = 0;
    if (y0 < 0)
      y0 = 0;
    if (x1 > g_width)
      x1 = g_width;
    if (y1 > g_height)
      y1 = g_height;
    for (int t = 0; t < g_tile_count; t++) {
      const OsdTile *tile = &g_tiles[t];
      if (x0 < tile->x + tile->w && x1 > tile->x &&
          y0 < tile->y + tile->h && y1 > tile->y)
        dirty[t] = 1;
    }
  }
}

typedef struct {
  OsdTile *tile;
  RGN_CANVAS_INFO_S info;
  int valid;
} OsdPreparedCanvas;

static int osd_update_canvas(const UvcFaceSnapshot *snap, int count) {
  uint8_t dirty[OSD_MAX_TILES];
  memset(dirty, 0, sizeof(dirty));

  int face_changed =
      !g_prev_valid || !face_snapshots_equal(&g_prev_snap, g_prev_count, snap, count);
  if (!g_prev_valid) {
    for (int t = 0; t < g_tile_count; t++)
      dirty[t] = 1;
  } else if (face_changed) {
    mark_box_tiles(&g_prev_snap, g_prev_count, dirty);
    mark_box_tiles(snap, count, dirty);
  }

  UvcRveStatsSnapshot stats;
  memset(&stats, 0, sizeof(stats));
  rve_stats_get_latest(&stats);
  int show_stats = rve_stats_is_running() && stats.frame_count > 0;
  int stats_changed = !g_stats_valid || show_stats != g_last_show_stats ||
                      (show_stats && stats.seq != g_last_stats_seq);

  OsdPreparedCanvas prepared[OSD_MAX_TILES + 1];
  int prepared_count = 0;

  for (int t = 0; t < g_tile_count; t++) {
    if (!dirty[t])
      continue;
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

    memset(base, 0, (size_t)stride * ch * sizeof(uint32_t));
    for (int i = 0; i < count && i < UVC_FACE_MAX_BOXES; i++) {
      const UvcFaceBox *box = &snap->boxes[i];
      int x0 = box->x1 * g_width / 10000;
      int y0 = box->y1 * g_height / 10000;
      int x1 = box->x2 * g_width / 10000;
      int y1 = box->y2 * g_height / 10000;
      draw_box_on_tile(base, stride, ch, tile, x0, y0, x1, y1, g_line_px);
    }
    prepared[prepared_count].tile = &g_tiles[t];
    prepared[prepared_count].info = info;
    prepared[prepared_count].valid = 1;
    prepared_count++;
  }

  if (stats_changed && g_stats_tile_created) {
    RGN_CANVAS_INFO_S info;
    memset(&info, 0, sizeof(info));
    RK_S32 ret = RK_MPI_RGN_GetCanvasInfo(g_stats_tile.handle, &info);
    if (ret == RK_SUCCESS && info.u64VirAddr && info.u32VirWidth >= 4 &&
        info.u32VirHeight >= 1) {
      uint32_t *base = (uint32_t *)(uintptr_t)info.u64VirAddr;
      memset(base, 0, (size_t)info.u32VirWidth * info.u32VirHeight *
                          sizeof(uint32_t));
      if (show_stats)
        draw_rve_stats_on_tile(base, info.u32VirWidth, info.u32VirHeight,
                               &g_stats_tile, &stats);
      prepared[prepared_count].tile = &g_stats_tile;
      prepared[prepared_count].info = info;
      prepared[prepared_count].valid = 1;
      prepared_count++;
    } else {
      LOG_ERROR("face osd: GetCanvasInfo(stats=%d) failed: %#x\n",
                g_stats_tile.handle, ret);
    }
  }

  /* Commit all changed regions back-to-back to avoid tile-boundary tearing. */
  for (int i = 0; i < prepared_count; i++) {
    if (!prepared[i].valid)
      continue;
    RK_S32 ret = RK_MPI_RGN_UpdateCanvas(prepared[i].tile->handle);
    if (ret != RK_SUCCESS)
      LOG_ERROR("face osd: UpdateCanvas(%d) failed: %#x\n",
                prepared[i].tile->handle, ret);
  }

  g_prev_snap = *snap;
  g_prev_count = count;
  g_prev_valid = true;
  if (stats_changed) {
    g_stats_valid = true;
    g_last_show_stats = show_stats;
    g_last_stats_seq = stats.seq;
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

static int osd_create_one_tile(RGN_HANDLE handle, int x, int y, int w, int h,
                               OsdTile *tile) {
  RGN_ATTR_S attr;
  RGN_CHN_ATTR_S chn_attr;
  memset(&attr, 0, sizeof(attr));
  attr.enType = OVERLAY_RGN;
  attr.unAttr.stOverlay.enPixelFmt = RK_FMT_RGBA8888;
  attr.unAttr.stOverlay.stSize.u32Width = w;
  attr.unAttr.stOverlay.stSize.u32Height = h;
  attr.unAttr.stOverlay.u32ClutNum = 0;

  RK_S32 ret = RK_MPI_RGN_Create(handle, &attr);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("face osd: Create(%d) failed: %#x\n", handle, ret);
    return -1;
  }

  memset(&chn_attr, 0, sizeof(chn_attr));
  chn_attr.bShow = RK_TRUE;
  chn_attr.enType = OVERLAY_RGN;
  chn_attr.unChnAttr.stOverlayChn.stPoint.s32X = x;
  chn_attr.unChnAttr.stOverlayChn.stPoint.s32Y = y;
  chn_attr.unChnAttr.stOverlayChn.u32BgAlpha = 0;
  chn_attr.unChnAttr.stOverlayChn.u32FgAlpha = 255;
  chn_attr.unChnAttr.stOverlayChn.u32Layer = handle % OSD_MAX_LAYERS;
  chn_attr.unChnAttr.stOverlayChn.stQpInfo.bEnable = RK_FALSE;
  chn_attr.unChnAttr.stOverlayChn.stInvertColor.bInvColEn = RK_FALSE;

  ret = RK_MPI_RGN_AttachToChn(handle, &g_chn, &chn_attr);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("face osd: AttachToChn(%d) failed: %#x\n", handle, ret);
    RK_MPI_RGN_Destroy(handle);
    return -1;
  }

  tile->handle = handle;
  tile->x = x;
  tile->y = y;
  tile->w = w;
  tile->h = h;
  return 0;
}

static void osd_destroy_one_tile(OsdTile *tile) {
  RK_S32 ret = RK_MPI_RGN_DetachFromChn(tile->handle, &g_chn);
  if (ret != RK_SUCCESS)
    LOG_WARN("face osd: DetachFromChn(%d) failed: %#x\n", tile->handle, ret);
  ret = RK_MPI_RGN_Destroy(tile->handle);
  if (ret != RK_SUCCESS)
    LOG_WARN("face osd: Destroy(%d) failed: %#x\n", tile->handle, ret);
}

static void osd_destroy_tiles(void) {
  if (g_stats_tile_created) {
    osd_destroy_one_tile(&g_stats_tile);
    g_stats_tile_created = 0;
  }
  for (int i = g_tile_count - 1; i >= 0; i--)
    osd_destroy_one_tile(&g_tiles[i]);
  g_tile_count = 0;
  memset(&g_prev_snap, 0, sizeof(g_prev_snap));
  g_prev_count = 0;
  g_prev_valid = false;
  g_stats_valid = false;
  g_last_show_stats = false;
  g_last_stats_seq = 0;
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
      if (idx >= OSD_MAX_LAYERS) {
        LOG_ERROR("face osd: too many overlay layers for %dx%d\n", g_width,
                  g_height);
        goto fail;
      }
      if (osd_create_one_tile(idx, tx, ty, tw, th, &g_tiles[idx]) != 0)
        goto fail;
      g_tile_count = idx + 1;
      idx++;
    }
  }

  int sx, sy, sw, sh;
  stats_panel_rect(&sx, &sy, &sw, &sh);
  if (idx >= OSD_MAX_LAYERS) {
    LOG_ERROR("face osd: no layer for stats region\n");
    goto fail;
  }
  if (osd_create_one_tile(idx, sx, sy, sw, sh, &g_stats_tile) != 0)
    goto fail;
  g_stats_tile_created = 1;

  LOG_INFO("face osd: %d face tile(s) <=%dx%d + stats %dx%d, VENC chn %d\n",
           g_tile_count, tile_w, tile_h, sw, sh, g_chn.s32ChnId);
  return 0;

fail:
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
