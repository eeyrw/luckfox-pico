/*
 * Live RVE image effects over the UVC camera stream.
 *
 * A small/extra VI channel (the same free VI channel used by RVE stats) is
 * read in user space at the negotiated UVC resolution.  The Y plane is sent
 * directly (no CPU copy) through one of several RKIVE/RVE operator chains:
 *
 *   sketch : Canny -> Dilate -> Map invert -> ink/paper palette
 *   neon   : Canny -> Dilate -> Filter blur -> Add -> cyan neon palette
 *   comic  : Canny -> Dilate (ink outline) + OrdStat median -> Map posterize
 *            -> comic palette with ink overlay
 *   thermal: OrdStat median -> EqualizeHist -> ironbow palette
 *   dream  : Filter blur -> Add with original -> Map brighten -> pastel palette
 *
 * The final grayscale/RGBA result is written to RGN overlay tiles attached to
 * VENC; it is opaque, so it replaces the live view with the RVE effect while
 * the main ISP -> VI -> VPSS -> VENC encoding path stays untouched.
 */

#include "uvc_rve_effect.h"
#include "uvc_log.h"

#include "rk_mpi_mb.h"
#include "rk_mpi_mmz.h"
#include "rk_mpi_rgn.h"
#include "rk_mpi_sys.h"
#include "rk_mpi_vi.h"
#include "rockive/rk_mpi_ive.h"

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define EFF_TILE_W 640
#define EFF_TILE_H 368
#define EFF_MAX_TILES 8
#define EFF_MAX_LAYERS 8
#define EFF_BUF_COUNT 4
#define EFF_CYCLE_MS 5000
#define EFF_LOG_PERIOD_MS 5000

typedef enum {
  EFF_SKETCH = 0,
  EFF_NEON,
  EFF_COMIC,
  EFF_THERMAL,
  EFF_DREAM,
  EFF_MODE_COUNT
} EffectMode;

typedef struct {
  RGN_HANDLE handle;
  int x;
  int y;
  int w;
  int h;
} EffTile;

typedef struct {
  uint32_t colors[256];
} EffectPalette;

typedef struct {
  int pos;
  int r;
  int g;
  int b;
} ColorStop;

static const char *g_mode_names[EFF_MODE_COUNT] = {
    "sketch", "neon", "comic", "thermal", "dream",
};

static const ColorStop g_sketch_stops[] = {
    {0, 20, 16, 24}, {120, 70, 54, 48}, {255, 248, 240, 222}};
static const ColorStop g_neon_stops[] = {
    {0, 2, 4, 12},   {45, 10, 26, 78},   {105, 0, 110, 210},
    {165, 0, 220, 255}, {218, 160, 255, 240}, {255, 255, 255, 255}};
static const ColorStop g_thermal_stops[] = {
    {0, 6, 2, 18},   {45, 50, 6, 100},  {95, 140, 20, 120},
    {145, 225, 60, 40}, {200, 255, 190, 20}, {255, 255, 255, 235}};
static const ColorStop g_dream_stops[] = {
    {0, 26, 18, 48},  {70, 96, 72, 132}, {135, 196, 138, 164},
    {195, 255, 214, 186}, {255, 255, 248, 232}};

static const uint8_t g_dilate_mask[25] = {
    0, 0, 255, 0, 0,   0, 0, 255, 0, 0,   255, 255, 255, 255, 255,
    0, 0, 255, 0, 0,   0, 0, 255, 0, 0};
static const int8_t g_canny_mask[25] = {
    0, 0, 0, 0, 0,   0, -1, 0, 1, 0,   0, -2, 0, 2, 0,
    0, -1, 0, 1, 0,  0, 0, 0, 0, 0};
static const int8_t g_gauss_mask[25] = {
    1, 2, 3, 2, 1,   2, 5, 6, 5, 2,   3, 6, 8, 6, 3,
    2, 5, 6, 5, 2,   1, 2, 3, 2, 1};
static const int8_t g_box_mask[25] = {
    1, 1, 1, 1, 1,   1, 1, 1, 1, 1,   1, 1, 1, 1, 1,
    1, 1, 1, 1, 1,   1, 1, 1, 1, 1};

static MPP_CHN_S g_chn;
static pthread_t g_thread;
static volatile int g_running = 0;
static int g_started = 0;
static int g_pipe_id = 0;
static int g_chn_id = 0;
static int g_width = 0;
static int g_height = 0;
static int g_stride = 0;
static int g_cycle = 0;
static int g_fixed_mode = EFF_SKETCH;
static int g_current_mode = EFF_SKETCH;

static EffTile g_tiles[EFF_MAX_TILES];
static int g_tile_count = 0;

static MB_BLK g_blk[EFF_BUF_COUNT];
static IVE_IMAGE_S g_img[EFF_BUF_COUNT];

static MB_BLK g_canny_blk = NULL;
static IVE_MEM_INFO_S g_canny_mem;
static IVE_CANNY_EDGE_CTRL_S g_canny_ctrl;

static MB_BLK g_hist_blk = NULL;
static IVE_MEM_INFO_S g_hist_mem;

enum {
  LUT_INVERT = 0,
  LUT_POSTER,
  LUT_BRIGHT,
  LUT_COUNT,
};
static MB_BLK g_lut_blk[LUT_COUNT];
static IVE_SRC_MEM_INFO_S g_lut_mem[LUT_COUNT];

static EffectPalette g_palette[EFF_MODE_COUNT];

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

/* Native RK_FMT_RGBA8888 word as used by the existing OSD code:
 * high byte alpha, then R/G/B. */
static uint32_t pack_rgba(int r, int g, int b) {
  if (r < 0)
    r = 0;
  if (r > 255)
    r = 255;
  if (g < 0)
    g = 0;
  if (g > 255)
    g = 255;
  if (b < 0)
    b = 0;
  if (b > 255)
    b = 255;
  /* The overlay canvas on this VENC path consumes AABBGGRR words: the low
   * byte is displayed as red and the high colour byte as blue. */
  return 0xFF000000u | ((uint32_t)b << 16) | ((uint32_t)g << 8) |
         (uint32_t)r;
}

static void build_gradient_palette(uint32_t pal[256], const ColorStop *stops,
                                   int n) {
  for (int i = 0; i < 256; i++) {
    int k = 0;
    while (k + 1 < n && i > stops[k + 1].pos)
      k++;
    if (k + 1 >= n) {
      pal[i] = pack_rgba(stops[n - 1].r, stops[n - 1].g, stops[n - 1].b);
      continue;
    }
    int p0 = stops[k].pos, p1 = stops[k + 1].pos;
    int t = p1 > p0 ? (i - p0) * 256 / (p1 - p0) : 256;
    int r = stops[k].r + (stops[k + 1].r - stops[k].r) * t / 256;
    int g = stops[k].g + (stops[k + 1].g - stops[k].g) * t / 256;
    int b = stops[k].b + (stops[k + 1].b - stops[k].b) * t / 256;
    pal[i] = pack_rgba(r, g, b);
  }
}

static void build_comic_palette(uint32_t pal[256]) {
  static const int levels[6][3] = {
      {28, 24, 48},    /* deep indigo */
      {82, 46, 132},   /* purple */
      {196, 58, 142},  /* magenta */
      {246, 112, 62},  /* orange */
      {255, 190, 72},  /* yellow */
      {255, 242, 214}, /* cream */
  };
  for (int i = 0; i < 256; i++) {
    int lvl = (i * 5 + 127) / 255;
    if (lvl < 0)
      lvl = 0;
    if (lvl > 5)
      lvl = 5;
    pal[i] = pack_rgba(levels[lvl][0], levels[lvl][1], levels[lvl][2]);
  }
}

static void build_palettes(void) {
  build_gradient_palette(g_palette[EFF_SKETCH].colors, g_sketch_stops,
                         (int)(sizeof(g_sketch_stops) / sizeof(g_sketch_stops[0])));
  build_gradient_palette(g_palette[EFF_NEON].colors, g_neon_stops,
                         (int)(sizeof(g_neon_stops) / sizeof(g_neon_stops[0])));
  build_comic_palette(g_palette[EFF_COMIC].colors);
  build_gradient_palette(g_palette[EFF_THERMAL].colors, g_thermal_stops,
                         (int)(sizeof(g_thermal_stops) / sizeof(g_thermal_stops[0])));
  build_gradient_palette(g_palette[EFF_DREAM].colors, g_dream_stops,
                         (int)(sizeof(g_dream_stops) / sizeof(g_dream_stops[0])));
}

static void init_controls(void) {
  memset(&g_canny_ctrl, 0, sizeof(g_canny_ctrl));
  memcpy(g_canny_ctrl.as8Mask, g_canny_mask, sizeof(g_canny_mask));
  g_canny_ctrl.u16LowThr = 50;
  g_canny_ctrl.u16HighThr = 150;
  g_canny_ctrl.stMem = g_canny_mem;

  uint8_t *invert = (uint8_t *)(uintptr_t)g_lut_mem[LUT_INVERT].u64VirAddr;
  uint8_t *poster = (uint8_t *)(uintptr_t)g_lut_mem[LUT_POSTER].u64VirAddr;
  uint8_t *bright = (uint8_t *)(uintptr_t)g_lut_mem[LUT_BRIGHT].u64VirAddr;
  for (int i = 0; i < 256; i++) {
    invert[i] = (uint8_t)(255 - i);
    int lvl = (i * 5 + 127) / 255;
    poster[i] = (uint8_t)(lvl * 51);
    int v = (i * 5 + 2) / 4;
    bright[i] = (uint8_t)(v > 255 ? 255 : v);
  }
}

static RK_S32 wait_ive(IVE_HANDLE h) {
  bool finish = false;
  RK_S32 ret = RK_FAILURE;
  for (int i = 0; i < 2000; i++) {
    ret = RK_MPI_IVE_Query(h, &finish, true);
    if (ret != ERR_IVE_QUERY_TIMEOUT)
      break;
    usleep(100);
  }
  return (ret == RK_SUCCESS && finish) ? RK_SUCCESS : (ret ? ret : RK_FAILURE);
}

static int alloc_u8_img(int idx) {
  size_t bytes = (size_t)g_stride * g_height;
  RK_S32 ret = RK_MPI_MMZ_Alloc(&g_blk[idx], (RK_U32)bytes,
                                RK_MMZ_ALLOC_TYPE_CMA |
                                    RK_MMZ_ALLOC_UNCACHEABLE);
  if (ret != RK_SUCCESS || !g_blk[idx]) {
    LOG_ERROR("rve effect: MMZ alloc img%d (%ux%u) failed %#x\n", idx,
              g_stride, g_height, ret);
    g_blk[idx] = NULL;
    return -1;
  }
  memset(&g_img[idx], 0, sizeof(g_img[idx]));
  g_img[idx].enType = IVE_IMAGE_TYPE_U8C1;
  g_img[idx].u32Width = (RK_U32)g_width;
  g_img[idx].u32Height = (RK_U32)g_height;
  g_img[idx].au32Stride[0] = (RK_U32)g_stride;
  g_img[idx].au64PhyAddr[0] = RK_MPI_MMZ_Handle2PhysAddr(g_blk[idx]);
  g_img[idx].au64VirAddr[0] =
      (RK_U64)(uintptr_t)RK_MPI_MMZ_Handle2VirAddr(g_blk[idx]);
  memset((void *)(uintptr_t)g_img[idx].au64VirAddr[0], 0, bytes);
  RK_MPI_SYS_MmzFlushCache(g_blk[idx], RK_FALSE);
  return 0;
}

static int alloc_mem_blk(MB_BLK *blk, IVE_MEM_INFO_S *mem, uint32_t size,
                         bool zero) {
  RK_S32 ret = RK_MPI_MMZ_Alloc(blk, size, RK_MMZ_ALLOC_TYPE_CMA |
                                                 RK_MMZ_ALLOC_UNCACHEABLE);
  if (ret != RK_SUCCESS || !*blk) {
    LOG_ERROR("rve effect: MMZ alloc %u bytes failed %#x\n", size, ret);
    *blk = NULL;
    return -1;
  }
  memset(mem, 0, sizeof(*mem));
  mem->u32Size = size;
  mem->u64PhyAddr = RK_MPI_MMZ_Handle2PhysAddr(*blk);
  mem->u64VirAddr = (RK_U64)(uintptr_t)RK_MPI_MMZ_Handle2VirAddr(*blk);
  if (zero)
    memset((void *)(uintptr_t)mem->u64VirAddr, 0, size);
  RK_MPI_SYS_MmzFlushCache(*blk, RK_FALSE);
  return 0;
}

static void free_buffers(void) {
  for (int i = 0; i < EFF_BUF_COUNT; i++) {
    if (g_blk[i]) {
      RK_MPI_MMZ_Free(g_blk[i]);
      g_blk[i] = NULL;
    }
  }
  if (g_canny_blk) {
    RK_MPI_MMZ_Free(g_canny_blk);
    g_canny_blk = NULL;
  }
  if (g_hist_blk) {
    RK_MPI_MMZ_Free(g_hist_blk);
    g_hist_blk = NULL;
  }
  for (int i = 0; i < LUT_COUNT; i++) {
    if (g_lut_blk[i]) {
      RK_MPI_MMZ_Free(g_lut_blk[i]);
      g_lut_blk[i] = NULL;
    }
  }
}

static int alloc_buffers(void) {
  g_stride = (g_width + 15) & ~15;
  memset(g_blk, 0, sizeof(g_blk));
  memset(g_lut_blk, 0, sizeof(g_lut_blk));
  g_canny_blk = NULL;
  g_hist_blk = NULL;
  for (int i = 0; i < EFF_BUF_COUNT; i++) {
    if (alloc_u8_img(i) != 0)
      return -1;
  }
  if (alloc_mem_blk(&g_canny_blk, &g_canny_mem,
                    (uint32_t)((size_t)g_stride * g_height), true) != 0)
    return -1;
  if (alloc_mem_blk(&g_hist_blk, &g_hist_mem, 256 * sizeof(RK_U32),
                    true) != 0)
    return -1;
  for (int i = 0; i < LUT_COUNT; i++) {
    if (alloc_mem_blk(&g_lut_blk[i], &g_lut_mem[i], 256, true) != 0)
      return -1;
  }
  init_controls();
  build_palettes();
  return 0;
}

static int create_tile(RGN_HANDLE handle, int x, int y, int w, int h,
                       EffTile *tile) {
  RGN_ATTR_S attr;
  RGN_CHN_ATTR_S chn_attr;
  memset(&attr, 0, sizeof(attr));
  attr.enType = OVERLAY_RGN;
  attr.unAttr.stOverlay.enPixelFmt = RK_FMT_RGBA8888;
  attr.unAttr.stOverlay.stSize.u32Width = (RK_U32)w;
  attr.unAttr.stOverlay.stSize.u32Height = (RK_U32)h;
  attr.unAttr.stOverlay.u32ClutNum = 0;

  RK_S32 ret = RK_MPI_RGN_Create(handle, &attr);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve effect: RGN Create(%d) failed %#x\n", handle, ret);
    return -1;
  }

  memset(&chn_attr, 0, sizeof(chn_attr));
  chn_attr.bShow = RK_TRUE;
  chn_attr.enType = OVERLAY_RGN;
  chn_attr.unChnAttr.stOverlayChn.stPoint.s32X = x;
  chn_attr.unChnAttr.stOverlayChn.stPoint.s32Y = y;
  chn_attr.unChnAttr.stOverlayChn.u32BgAlpha = 0;
  chn_attr.unChnAttr.stOverlayChn.u32FgAlpha = 255;
  chn_attr.unChnAttr.stOverlayChn.u32Layer =
      (RK_U32)(handle % EFF_MAX_LAYERS);
  chn_attr.unChnAttr.stOverlayChn.stQpInfo.bEnable = RK_FALSE;
  chn_attr.unChnAttr.stOverlayChn.stInvertColor.bInvColEn = RK_FALSE;

  ret = RK_MPI_RGN_AttachToChn(handle, &g_chn, &chn_attr);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve effect: RGN AttachToChn(%d) failed %#x\n", handle, ret);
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

static void destroy_tiles(void) {
  for (int i = g_tile_count - 1; i >= 0; i--) {
    RK_S32 ret = RK_MPI_RGN_DetachFromChn(g_tiles[i].handle, &g_chn);
    if (ret != RK_SUCCESS)
      LOG_WARN("rve effect: DetachFromChn(%d) failed %#x\n",
               g_tiles[i].handle, ret);
    ret = RK_MPI_RGN_Destroy(g_tiles[i].handle);
    if (ret != RK_SUCCESS)
      LOG_WARN("rve effect: Destroy(%d) failed %#x\n", g_tiles[i].handle,
               ret);
  }
  g_tile_count = 0;
}

static int create_tiles(void) {
  int fw = (g_width + 15) & ~15;
  int fh = (g_height + 15) & ~15;
  int tile_w = EFF_TILE_W;
  int tile_h = EFF_TILE_H;
  if (g_width > 1280 && g_height > 720) {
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
      if (idx >= EFF_MAX_TILES || idx >= EFF_MAX_LAYERS) {
        LOG_ERROR("rve effect: too many tiles/layers for %dx%d\n", g_width,
                  g_height);
        return -1;
      }
      if (create_tile(idx, tx, ty, tw, th, &g_tiles[idx]) != 0)
        return -1;
      g_tile_count = idx + 1;
      idx++;
    }
  }
  LOG_INFO("rve effect: %d tile(s) <=%dx%d, VENC chn %d\n", g_tile_count,
           tile_w, tile_h, g_chn.s32ChnId);
  return 0;
}

/* ---- RVE operation helpers ---- */
static int op_canny(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst) {
  IVE_HANDLE h = 0;
  RK_S32 ret =
      RK_MPI_IVE_CannyEdge(&h, src, dst, NULL, &g_canny_ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_dilate(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst) {
  IVE_DILATE_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  memcpy(ctrl.au8Mask, g_dilate_mask, sizeof(g_dilate_mask));
  IVE_HANDLE h = 0;
  RK_S32 ret = RK_MPI_IVE_Dilate(&h, src, dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_filter(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst,
                     const int8_t *mask, int norm) {
  IVE_FILTER_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  memcpy(ctrl.as8Mask, mask, 25);
  ctrl.u8Norm = (RK_U8)norm;
  ctrl.u8OutMode = 0;
  IVE_HANDLE h = 0;
  RK_S32 ret = RK_MPI_IVE_Filter(&h, src, dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_map(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst, int lut_idx) {
  IVE_MAP_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  ctrl.enMode = IVE_MAP_MODE_U8;
  IVE_HANDLE h = 0;
  RK_S32 ret =
      RK_MPI_IVE_Map(&h, src, &g_lut_mem[lut_idx], dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_ordstat_median(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst) {
  IVE_ORD_STAT_FILTER_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  /* Current librve raw enMode 1 is the 3x3 median (header enum names differ). */
  ctrl.enMode = (IVE_ORD_STAT_FILTER_MODE_E)1;
  IVE_HANDLE h = 0;
  RK_S32 ret = RK_MPI_IVE_OrdStatFilter(&h, src, dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_equalize_hist(IVE_SRC_IMAGE_S *src, IVE_DST_IMAGE_S *dst) {
  memset((void *)(uintptr_t)g_hist_mem.u64VirAddr, 0, g_hist_mem.u32Size);
  RK_MPI_SYS_MmzFlushCache(g_hist_blk, RK_FALSE);
  IVE_EQHIST_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  ctrl.enMode = IVE_EQUALIZE_MODE_EQHIST;
  ctrl.u32HistMem = g_hist_mem;
  IVE_HANDLE h = 0;
  RK_S32 ret = RK_MPI_IVE_EqualizeHist(&h, src, dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

static int op_add(IVE_SRC_IMAGE_S *src1, IVE_SRC_IMAGE_S *src2,
                  IVE_DST_IMAGE_S *dst, uint16_t x, uint16_t y) {
  IVE_ADD_CTRL_S ctrl;
  memset(&ctrl, 0, sizeof(ctrl));
  ctrl.u0q16X = x;
  ctrl.u0q16Y = y;
  IVE_HANDLE h = 0;
  RK_S32 ret = RK_MPI_IVE_Add(&h, src1, src2, dst, &ctrl, RK_TRUE);
  if (ret == RK_SUCCESS)
    ret = wait_ive(h);
  return ret;
}

/*
 * Run the selected effect pipeline.
 * Returns 0 on success and fills out_a/out_b with CPU-readable 8-bit images.
 * For comic: out_a = posterized image, out_b = dilated outline mask.
 * For other modes: out_a = final grayscale image, out_b = NULL.
 */
static int run_pipeline(int mode, IVE_SRC_IMAGE_S *src, uint8_t **out_a,
                        uint8_t **out_b) {
  *out_b = NULL;
  switch (mode) {
  case EFF_SKETCH:
    if (op_canny(src, &g_img[0]) != RK_SUCCESS)
      return -1;
    if (op_dilate(&g_img[0], &g_img[1]) != RK_SUCCESS)
      return -1;
    if (op_map(&g_img[1], &g_img[2], LUT_INVERT) != RK_SUCCESS)
      return -1;
    RK_MPI_SYS_MmzFlushCache(g_blk[2], RK_TRUE);
    *out_a = (uint8_t *)(uintptr_t)g_img[2].au64VirAddr[0];
    return 0;
  case EFF_NEON:
    if (op_canny(src, &g_img[0]) != RK_SUCCESS)
      return -1;
    if (op_dilate(&g_img[0], &g_img[1]) != RK_SUCCESS)
      return -1;
    if (op_filter(&g_img[1], &g_img[2], g_gauss_mask, 7) != RK_SUCCESS)
      return -1;
    if (op_add(&g_img[1], &g_img[2], &g_img[3], 36045, 29491) != RK_SUCCESS)
      return -1;
    RK_MPI_SYS_MmzFlushCache(g_blk[3], RK_TRUE);
    *out_a = (uint8_t *)(uintptr_t)g_img[3].au64VirAddr[0];
    return 0;
  case EFF_COMIC:
    if (op_canny(src, &g_img[0]) != RK_SUCCESS)
      return -1;
    if (op_dilate(&g_img[0], &g_img[1]) != RK_SUCCESS)
      return -1;
    if (op_ordstat_median(src, &g_img[2]) != RK_SUCCESS)
      return -1;
    if (op_map(&g_img[2], &g_img[3], LUT_POSTER) != RK_SUCCESS)
      return -1;
    RK_MPI_SYS_MmzFlushCache(g_blk[3], RK_TRUE);
    RK_MPI_SYS_MmzFlushCache(g_blk[1], RK_TRUE);
    *out_a = (uint8_t *)(uintptr_t)g_img[3].au64VirAddr[0];
    *out_b = (uint8_t *)(uintptr_t)g_img[1].au64VirAddr[0];
    return 0;
  case EFF_THERMAL:
    if (op_ordstat_median(src, &g_img[0]) != RK_SUCCESS)
      return -1;
    if (op_equalize_hist(&g_img[0], &g_img[1]) != RK_SUCCESS)
      return -1;
    RK_MPI_SYS_MmzFlushCache(g_blk[1], RK_TRUE);
    *out_a = (uint8_t *)(uintptr_t)g_img[1].au64VirAddr[0];
    return 0;
  case EFF_DREAM:
    if (op_filter(src, &g_img[0], g_box_mask, 5) != RK_SUCCESS)
      return -1;
    if (op_add(src, &g_img[0], &g_img[1], 29491, 36045) != RK_SUCCESS)
      return -1;
    if (op_map(&g_img[1], &g_img[2], LUT_BRIGHT) != RK_SUCCESS)
      return -1;
    RK_MPI_SYS_MmzFlushCache(g_blk[2], RK_TRUE);
    *out_a = (uint8_t *)(uintptr_t)g_img[2].au64VirAddr[0];
    return 0;
  default:
    return -1;
  }
}

static void render_overlay(int mode, const uint8_t *a, const uint8_t *b) {
  EffTile *tiles[EFF_MAX_TILES];
  int count = 0;
  const uint32_t *pal = g_palette[mode].colors;
  uint32_t ink = pack_rgba(22, 18, 28);

  for (int i = 0; i < g_tile_count; i++) {
    EffTile *tile = &g_tiles[i];
    RGN_CANVAS_INFO_S info;
    memset(&info, 0, sizeof(info));
    RK_S32 ret = RK_MPI_RGN_GetCanvasInfo(tile->handle, &info);
    if (ret != RK_SUCCESS || !info.u64VirAddr || info.u32VirWidth < 1 ||
        info.u32VirHeight < 1) {
      LOG_WARN("rve effect: GetCanvasInfo(%d) failed %#x\n", tile->handle,
               ret);
      continue;
    }
    uint32_t *dst = (uint32_t *)(uintptr_t)info.u64VirAddr;
    uint32_t cw = info.u32VirWidth;
    uint32_t ch = info.u32VirHeight;
    for (uint32_t y = 0; y < ch; y++) {
      int gy = tile->y + (int)y;
      uint32_t *drow = dst + (size_t)y * cw;
      if (gy >= g_height) {
        memset(drow, 0, (size_t)cw * sizeof(uint32_t));
        continue;
      }
      const uint8_t *arow = a ? a + (size_t)gy * g_stride : NULL;
      const uint8_t *brow = b ? b + (size_t)gy * g_stride : NULL;
      for (uint32_t x = 0; x < cw; x++) {
        int gx = tile->x + (int)x;
        if (gx >= g_width) {
          drow[x] = 0;
          continue;
        }
        uint8_t av = arow[gx];
        if (mode == EFF_COMIC && brow && brow[gx] > 16)
          drow[x] = ink;
        else
          drow[x] = pal[av];
      }
    }
    tiles[count] = tile;
    count++;
  }

  for (int i = 0; i < count; i++) {
    RK_S32 ret = RK_MPI_RGN_UpdateCanvas(tiles[i]->handle);
    if (ret != RK_SUCCESS)
      LOG_WARN("rve effect: UpdateCanvas(%d) failed %#x\n",
               tiles[i]->handle, ret);
  }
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

static int vi_channel_create(int pipe, int chn, int width, int height) {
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
    LOG_ERROR("rve effect: VI SetChnAttr(%d,%d) failed %#x\n", pipe, chn,
              ret);
    return -1;
  }
  ret = RK_MPI_VI_EnableChn(pipe, chn);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve effect: VI EnableChn(%d,%d) failed %#x\n", pipe, chn, ret);
    return -1;
  }
  return 0;
}

static void *effect_thread(void *arg) {
  (void)arg;
  prctl(PR_SET_NAME, "uvcRveEffect", 0, 0, 0);

  uint32_t frames = 0;
  uint32_t jobs = 0;
  uint32_t errors = 0;
  uint32_t frames_window = 0;
  uint64_t window_start = now_ms();
  uint64_t mode_start = window_start;
  uint64_t cost_acc_ms = 0;
  int mode = g_cycle ? EFF_SKETCH : g_fixed_mode;

  while (g_running) {
    uint64_t now = now_ms();
    if (g_cycle && (now - mode_start) >= EFF_CYCLE_MS) {
      mode = (mode + 1) % EFF_MODE_COUNT;
      mode_start = now;
      LOG_INFO("rve effect: cycle mode -> %s\n", g_mode_names[mode]);
    }
    g_current_mode = mode;

    VIDEO_FRAME_INFO_S frame;
    memset(&frame, 0, sizeof(frame));
    RK_S32 ret = RK_MPI_VI_GetChnFrame(g_pipe_id, g_chn_id, &frame, 100);
    if (ret != RK_SUCCESS) {
      if (!g_running)
        break;
      usleep(5 * 1000);
      continue;
    }

    uint64_t t0 = now_ms();
    uint32_t width = frame.stVFrame.u32Width;
    uint32_t height = frame.stVFrame.u32Height;
    uint32_t stride = frame.stVFrame.u32VirWidth
                          ? frame.stVFrame.u32VirWidth
                          : width;
    MB_BLK blk = frame.stVFrame.pMbBlk;
    if (!blk || width != (uint32_t)g_width || height != (uint32_t)g_height) {
      if ((errors++ % 100) == 0)
        LOG_WARN("rve effect: frame size mismatch %ux%u (expect %dx%d)\n",
                 width, height, g_width, g_height);
      RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);
      continue;
    }

    RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE);
    IVE_SRC_IMAGE_S src;
    memset(&src, 0, sizeof(src));
    src.enType = IVE_IMAGE_TYPE_U8C1;
    src.u32Width = width;
    src.u32Height = height;
    src.au32Stride[0] = stride;
    src.au64PhyAddr[0] = RK_MPI_MB_Handle2PhysAddr(blk);
    src.au64VirAddr[0] =
        (RK_U64)(uintptr_t)RK_MPI_MB_Handle2VirAddr(blk);

    uint8_t *out_a = NULL;
    uint8_t *out_b = NULL;
    ret = run_pipeline(mode, &src, &out_a, &out_b);
    if (ret == RK_SUCCESS && out_a) {
      render_overlay(mode, out_a, out_b);
      frames++;
      jobs++;
    } else {
      errors++;
      if ((errors % 50) == 1)
        LOG_WARN("rve effect: pipeline %s failed %#x (errors=%u)\n",
                 g_mode_names[mode], ret, errors);
    }
    RK_MPI_VI_ReleaseChnFrame(g_pipe_id, g_chn_id, &frame);

    uint64_t cost = now_ms() - t0;
    cost_acc_ms += cost;
    frames_window++;

    uint64_t now2 = now_ms();
    if ((now2 - window_start) >= EFF_LOG_PERIOD_MS) {
      double sec = (double)(now2 - window_start) / 1000.0;
      LOG_INFO("rve effect: mode=%s fps=%.1f avg=%llums frames=%u jobs=%u "
               "errors=%u\n",
               g_mode_names[g_current_mode], frames_window / sec,
               (unsigned long long)(frames_window
                                        ? cost_acc_ms / frames_window
                                        : 0),
               frames, jobs, errors);
      window_start = now2;
      frames_window = 0;
      cost_acc_ms = 0;
    }
  }

  LOG_INFO("rve effect: thread exit frames=%u errors=%u\n", frames, errors);
  return NULL;
}

static int parse_mode(const char *s, int *cycle, int *fixed) {
  if (!s || !s[0] || !strcasecmp(s, "off") || !strcmp(s, "0"))
    return 0;
  if (!strcasecmp(s, "on") || !strcasecmp(s, "cycle") ||
      !strcasecmp(s, "auto")) {
    *cycle = 1;
    *fixed = EFF_SKETCH;
    return 1;
  }
  for (int i = 0; i < EFF_MODE_COUNT; i++) {
    if (!strcasecmp(s, g_mode_names[i])) {
      *cycle = 0;
      *fixed = i;
      return 1;
    }
  }
  LOG_WARN("rve effect: unknown mode '%s', use off|sketch|neon|comic|"
           "thermal|dream|cycle\n", s);
  return 0;
}

int rve_effect_requested(const UVC_MPI_CFG *cfg) {
  if (!cfg)
    return 0;
  int cycle = 0, fixed = 0;
  return parse_mode(cfg->common_cfg.rve_effect, &cycle, &fixed);
}

int rve_effect_start(const UVC_MPI_CFG *cfg) {
  if (!cfg)
    return -1;
  if (g_started)
    return 0;

  int cycle = 0, fixed = EFF_SKETCH;
  if (!parse_mode(cfg->common_cfg.rve_effect, &cycle, &fixed)) {
    LOG_INFO("rve effect: disabled\n");
    return -1;
  }
  g_width = cfg->uvc_cfg.width;
  g_height = cfg->uvc_cfg.height;
  if (g_width <= 0 || g_height <= 0) {
    LOG_ERROR("rve effect: invalid stream size %dx%d\n", g_width, g_height);
    return -1;
  }
  g_cycle = cycle;
  g_fixed_mode = fixed;
  g_current_mode = cycle ? EFF_SKETCH : fixed;

  g_pipe_id = cfg->vi_cfg[MPI_VI_CHANNEL_TYPE_UVC].dev_id;
  g_chn_id = choose_free_chn(cfg);
  if (g_chn_id < 0) {
    LOG_ERROR("rve effect: no free VI channel\n");
    return -1;
  }

  RK_S32 ret = RK_MPI_IVE_Init();
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve effect: RK_MPI_IVE_Init failed %#x\n", ret);
    return -1;
  }
  if (alloc_buffers() != 0) {
    free_buffers();
    RK_MPI_IVE_Deinit();
    return -1;
  }

  memset(&g_chn, 0, sizeof(g_chn));
  g_chn.enModId = RK_ID_VENC;
  g_chn.s32DevId = 0;
  g_chn.s32ChnId = cfg->venc_cfg.common_cfg.channel_id;
  if (create_tiles() != 0) {
    destroy_tiles();
    free_buffers();
    RK_MPI_IVE_Deinit();
    return -1;
  }

  if (vi_channel_create(g_pipe_id, g_chn_id, g_width, g_height) != 0) {
    destroy_tiles();
    free_buffers();
    RK_MPI_IVE_Deinit();
    return -1;
  }

  g_running = 1;
  if (pthread_create(&g_thread, NULL, effect_thread, NULL) != 0) {
    LOG_ERROR("rve effect: pthread_create failed\n");
    g_running = 0;
    RK_MPI_VI_DisableChn(g_pipe_id, g_chn_id);
    destroy_tiles();
    free_buffers();
    RK_MPI_IVE_Deinit();
    return -1;
  }
  g_started = 1;
  LOG_INFO("rve effect: started mode=%s %dx%d VI pipe=%d chn=%d VENC chn=%d "
           "tiles=%d\n",
           g_cycle ? "cycle" : g_mode_names[g_fixed_mode], g_width, g_height,
           g_pipe_id, g_chn_id, g_chn.s32ChnId, g_tile_count);
  return 0;
}

void rve_effect_stop(void) {
  if (!g_started)
    return;
  g_running = 0;
  pthread_join(g_thread, NULL);
  g_started = 0;
  RK_MPI_VI_DisableChn(g_pipe_id, g_chn_id);
  destroy_tiles();
  free_buffers();
  RK_MPI_IVE_Deinit();
  LOG_INFO("rve effect: stopped\n");
}
