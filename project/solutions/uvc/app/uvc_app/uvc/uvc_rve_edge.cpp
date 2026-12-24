// Optional RVE Sobel edge filter for the UVC stream.
#include "uvc_rve_edge.h"
#include "uvc_log.h"

#include "rk_mpi_mb.h"
#include "rk_mpi_mmz.h"
#include "rk_mpi_sys.h"
#include "rockive/rk_mpi_ive.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int g_width;
static int g_height;
static int g_stride;
static RK_U32 g_plane_bytes;

static MB_BLK g_hv_blk;
static RK_VOID *g_hv_vir;
static IVE_IMAGE_S g_dst_h;
static IVE_IMAGE_S g_dst_v;
static MB_POOL g_out_pool = MB_INVALID_POOLID;
static int g_inited;
static unsigned int g_frame_count;

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

int uvc_rve_edge_init(int width, int height) {
  if (g_inited) {
    if (g_width == width && g_height == height)
      return 0;
    uvc_rve_edge_deinit();
  }

  if (width <= 0 || height <= 0 || (width & 1) || (height & 1)) {
    LOG_ERROR("rve edge: invalid size %dx%d\n", width, height);
    return -1;
  }

  RK_S32 ret = RK_MPI_IVE_Init();
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve edge: RK_MPI_IVE_Init failed %#x\n", ret);
    return -1;
  }

  g_width = width;
  g_height = height;
  g_stride = (width + 15) & ~15;
  g_plane_bytes = (RK_U32)g_stride * (RK_U32)height * sizeof(RK_S16);

  ret = RK_MPI_MMZ_Alloc(&g_hv_blk, g_plane_bytes * 2,
                         RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE);
  if (ret != RK_SUCCESS || !g_hv_blk) {
    LOG_ERROR("rve edge: MMZ alloc %u bytes failed %#x\n", g_plane_bytes * 2,
              ret);
    g_hv_blk = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }
  g_hv_vir = RK_MPI_MMZ_Handle2VirAddr(g_hv_blk);
  if (!g_hv_vir) {
    LOG_ERROR("rve edge: MMZ vir addr is null\n");
    RK_MPI_MMZ_Free(g_hv_blk);
    g_hv_blk = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }

  memset(&g_dst_h, 0, sizeof(g_dst_h));
  g_dst_h.enType = IVE_IMAGE_TYPE_S16C1;
  g_dst_h.u32Width = width;
  g_dst_h.u32Height = height;
  g_dst_h.au32Stride[0] = g_stride;
  g_dst_h.au64PhyAddr[0] = RK_MPI_MMZ_Handle2PhysAddr(g_hv_blk);
  g_dst_h.au64VirAddr[0] = (RK_U64)(uintptr_t)g_hv_vir;
  g_dst_v = g_dst_h;
  g_dst_v.au64PhyAddr[0] += g_plane_bytes;
  g_dst_v.au64VirAddr[0] += g_plane_bytes;

  MB_POOL_CONFIG_S pool_cfg;
  memset(&pool_cfg, 0, sizeof(pool_cfg));
  pool_cfg.u64MBSize = (RK_U64)width * height * 3 / 2;
  pool_cfg.u32MBCnt = 4;
  pool_cfg.enAllocType = MB_ALLOC_TYPE_DMA;
  pool_cfg.bPreAlloc = RK_TRUE;
  g_out_pool = RK_MPI_MB_CreatePool(&pool_cfg);
  if (g_out_pool == MB_INVALID_POOLID) {
    LOG_ERROR("rve edge: create output pool failed\n");
    RK_MPI_MMZ_Free(g_hv_blk);
    g_hv_blk = NULL;
    g_hv_vir = NULL;
    RK_MPI_IVE_Deinit();
    return -1;
  }

  g_frame_count = 0;
  g_inited = 1;
  LOG_INFO("rve edge: ready %dx%d (stride %d)\n", width, height, g_stride);
  return 0;
}

int uvc_rve_edge_run(const VIDEO_FRAME_INFO_S *src,
                     VIDEO_FRAME_INFO_S *dst) {
  if (!g_inited) {
    LOG_ERROR("rve edge: not initialized\n");
    return -1;
  }
  if (!src || !dst || !src->stVFrame.pMbBlk || !src->stVFrame.u32Width ||
      !src->stVFrame.u32Height) {
    LOG_ERROR("rve edge: invalid source frame\n");
    return -1;
  }
  if ((int)src->stVFrame.u32Width != g_width ||
      (int)src->stVFrame.u32Height != g_height) {
    LOG_WARN("rve edge: unexpected frame %ux%u, expect %dx%d\n",
             src->stVFrame.u32Width, src->stVFrame.u32Height, g_width,
             g_height);
    return -1;
  }

  uint64_t t0 = now_ms();
  MB_BLK src_blk = src->stVFrame.pMbBlk;
  RK_MPI_SYS_MmzFlushCache(src_blk, RK_TRUE);

  IVE_SRC_IMAGE_S src_img;
  memset(&src_img, 0, sizeof(src_img));
  src_img.enType = IVE_IMAGE_TYPE_U8C1;
  src_img.u32Width = g_width;
  src_img.u32Height = g_height;
  src_img.au32Stride[0] = src->stVFrame.u32VirWidth
                              ? src->stVFrame.u32VirWidth
                              : (RK_U32)g_width;
  src_img.au64PhyAddr[0] = RK_MPI_MB_Handle2PhysAddr(src_blk);
  src_img.au64VirAddr[0] =
      (RK_U64)(uintptr_t)RK_MPI_MB_Handle2VirAddr(src_blk);

  static const RK_S8 sobel_3x3[25] = {
      0,  0, 0, 0, 0,
      0, -1, 0, 1, 0,
      0, -2, 0, 2, 0,
      0, -1, 0, 1, 0,
      0,  0, 0, 0, 0,
  };
  IVE_SOBEL_CTRL_S sobel_ctrl;
  memset(&sobel_ctrl, 0, sizeof(sobel_ctrl));
  sobel_ctrl.u8OutCtrl = IVE_SOBEL_OUT_CTRL_BOTH;
  sobel_ctrl.u8Norm = 0;
  sobel_ctrl.u8OutMode = 3; // S16
  memcpy(sobel_ctrl.as8Mask, sobel_3x3, sizeof(sobel_3x3));

  IVE_HANDLE handle = NULL;
  RK_S32 ret = RK_MPI_IVE_Sobel(&handle, &src_img, &g_dst_h, &g_dst_v,
                                &sobel_ctrl, RK_TRUE);
  if (ret != RK_SUCCESS) {
    LOG_ERROR("rve edge: Sobel failed %#x\n", ret);
    return -1;
  }

  bool finish = false;
  do {
    ret = RK_MPI_IVE_Query(handle, &finish, true);
  } while (ret == ERR_IVE_QUERY_TIMEOUT);
  if (ret != RK_SUCCESS || !finish) {
    LOG_ERROR("rve edge: Sobel query failed ret=%#x finish=%d\n", ret, finish);
    return -1;
  }

  MB_BLK out_blk = RK_MPI_MB_GetMB(g_out_pool, (RK_U64)g_width * g_height * 3 / 2,
                                   RK_TRUE);
  if (!out_blk) {
    LOG_ERROR("rve edge: get output MB failed\n");
    return -1;
  }
  uint8_t *out_y = (uint8_t *)RK_MPI_MB_Handle2VirAddr(out_blk);
  if (!out_y) {
    LOG_ERROR("rve edge: output MB vir addr is null\n");
    RK_MPI_MB_ReleaseMB(out_blk);
    return -1;
  }

  int16_t *src_h = (int16_t *)g_hv_vir;
  int16_t *src_v = (int16_t *)((uint8_t *)g_hv_vir + g_plane_bytes);
  for (int y = 0; y < g_height; y++) {
    const int16_t *hrow = src_h + (size_t)y * g_stride;
    const int16_t *vrow = src_v + (size_t)y * g_stride;
    uint8_t *orow = out_y + (size_t)y * g_width;
    for (int x = 0; x < g_width; x++) {
      int val = abs((int)hrow[x]) + abs((int)vrow[x]);
      orow[x] = (uint8_t)(val > 255 ? 255 : val);
    }
  }
  memset(out_y + (size_t)g_width * g_height, 128,
         (size_t)g_width * g_height / 2);
  RK_MPI_SYS_MmzFlushCache(out_blk, RK_FALSE);

  memset(dst, 0, sizeof(*dst));
  dst->stVFrame.pMbBlk = out_blk;
  dst->stVFrame.u32Width = g_width;
  dst->stVFrame.u32Height = g_height;
  dst->stVFrame.u32VirWidth = g_width;
  dst->stVFrame.u32VirHeight = g_height;
  dst->stVFrame.enPixelFormat = RK_FMT_YUV420SP;
  dst->stVFrame.enCompressMode = COMPRESS_MODE_NONE;
  dst->stVFrame.u64PTS = src->stVFrame.u64PTS;
  dst->stVFrame.u32TimeRef = src->stVFrame.u32TimeRef;

  g_frame_count++;
  if (g_frame_count <= 3 || (g_frame_count % 100) == 0) {
    LOG_INFO("rve edge: frame %u done in %llu ms\n", g_frame_count,
             (unsigned long long)(now_ms() - t0));
  }
  return 0;
}

int uvc_rve_edge_release(VIDEO_FRAME_INFO_S *frame) {
  if (!frame || !frame->stVFrame.pMbBlk)
    return -1;
  RK_MPI_MB_ReleaseMB(frame->stVFrame.pMbBlk);
  frame->stVFrame.pMbBlk = NULL;
  return 0;
}

void uvc_rve_edge_deinit(void) {
  if (!g_inited)
    return;
  g_inited = 0;
  if (g_out_pool != MB_INVALID_POOLID) {
    RK_MPI_MB_DestroyPool(g_out_pool);
    g_out_pool = MB_INVALID_POOLID;
  }
  if (g_hv_blk) {
    RK_MPI_MMZ_Free(g_hv_blk);
    g_hv_blk = NULL;
  }
  g_hv_vir = NULL;
  RK_MPI_IVE_Deinit();
  LOG_INFO("rve edge: stopped after %u frames\n", g_frame_count);
}
