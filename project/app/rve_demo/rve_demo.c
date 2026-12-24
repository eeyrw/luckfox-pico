/*
 * Standalone RKIVE/RVE operator demo and smoke test for RV1106.
 *
 * Runs deterministic 320x180 images through RVE operators beyond the UVC
 * HIST/Sobel/STCorner/NCC paths, validates output on CPU where practical and
 * prints PASS/FAIL plus latency.  It uses CMA/MMZ buffers directly and keeps
 * CPU cache in sync with RK_MPI_SYS_MmzFlushCache() around every access.
 *
 * Build/deploy as an independent app (not part of the default firmware):
 *   BOARD_PASSWORD=luckfox RK_APP_TYPE=RVE_DEMO \
 *     ./project/scripts/debug/app.sh rve_demo build deploy
 *   ssh root@172.32.0.93 /oem/usr/bin/rve_demo
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "rk_mpi_mmz.h"
#include "rk_mpi_sys.h"
#include "rockive/rk_mpi_ive.h"

#define W 320
#define H 180
#define ALIGN16(x) (((x) + 15u) & ~15u)

typedef struct {
    MB_BLK blk;
    IVE_IMAGE_S img;
    size_t bytes;
} DImage;

typedef struct {
    MB_BLK blk;
    IVE_MEM_INFO_S mem;
} DMem;

static int g_fail = 0;

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static void img_flush_to_dev(DImage *d) {
    if (d->blk) RK_MPI_SYS_MmzFlushCache(d->blk, RK_FALSE);
}
static void img_sync_from_dev(DImage *d) {
    if (d->blk) RK_MPI_SYS_MmzFlushCache(d->blk, RK_TRUE);
}
static void mem_flush_to_dev(DMem *m) {
    if (m->blk) RK_MPI_SYS_MmzFlushCache(m->blk, RK_FALSE);
}
static void mem_sync_from_dev(DMem *m) {
    if (m->blk) RK_MPI_SYS_MmzFlushCache(m->blk, RK_TRUE);
}

static size_t elem_size(IVE_IMAGE_TYPE_E t) {
    switch (t) {
    case IVE_IMAGE_TYPE_U8C1:
    case IVE_IMAGE_TYPE_S8C1:
        return 1;
    case IVE_IMAGE_TYPE_U8C3_PACKAGE:
    case IVE_IMAGE_TYPE_U8C3_PLANAR:
        return 3;
    case IVE_IMAGE_TYPE_S16C1:
    case IVE_IMAGE_TYPE_U16C1:
        return 2;
    case IVE_IMAGE_TYPE_S32C1:
    case IVE_IMAGE_TYPE_U32C1:
        return 4;
    case IVE_IMAGE_TYPE_S64C1:
    case IVE_IMAGE_TYPE_U64C1:
        return 8;
    default:
        return 0;
    }
}

static int img_alloc(DImage *d, IVE_IMAGE_TYPE_E type, uint32_t w, uint32_t h) {
    memset(d, 0, sizeof(*d));
    d->img.enType = type;
    d->img.u32Width = w;
    d->img.u32Height = h;
    uint32_t stride = ALIGN16(w);
    if (type == IVE_IMAGE_TYPE_YUV420SP) {
        d->img.au32Stride[0] = stride;
        d->img.au32Stride[1] = stride;
        d->bytes = (size_t)stride * h * 3 / 2;
    } else {
        size_t es = elem_size(type);
        if (es == 0)
            return -1;
        d->img.au32Stride[0] = stride;
        d->bytes = (size_t)stride * h * es;
    }
    RK_S32 ret = RK_MPI_MMZ_Alloc(&d->blk, (RK_U32)d->bytes,
                                  RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE);
    if (ret != RK_SUCCESS || !d->blk) {
        printf("  alloc %u bytes failed ret=%#x\n", (unsigned)d->bytes, ret);
        return -1;
    }
    uint8_t *vir = (uint8_t *)RK_MPI_MMZ_Handle2VirAddr(d->blk);
    uint64_t phy = RK_MPI_MMZ_Handle2PhysAddr(d->blk);
    d->img.au64VirAddr[0] = (RK_U64)(uintptr_t)vir;
    d->img.au64PhyAddr[0] = phy;
    if (type == IVE_IMAGE_TYPE_YUV420SP) {
        size_t ysz = (size_t)stride * h;
        d->img.au64VirAddr[1] = (RK_U64)(uintptr_t)(vir + ysz);
        d->img.au64PhyAddr[1] = phy + ysz;
    } else if (type == IVE_IMAGE_TYPE_U8C3_PACKAGE) {
        d->img.au64VirAddr[1] = (RK_U64)(uintptr_t)(vir + 1);
        d->img.au64VirAddr[2] = (RK_U64)(uintptr_t)(vir + 2);
        d->img.au64PhyAddr[1] = phy + 1;
        d->img.au64PhyAddr[2] = phy + 2;
        d->img.au32Stride[1] = stride;
        d->img.au32Stride[2] = stride;
    }
    memset(vir, 0, d->bytes);
    img_flush_to_dev(d);
    return 0;
}

static void img_free(DImage *d) {
    if (d->blk) {
        RK_MPI_MMZ_Free(d->blk);
        d->blk = NULL;
    }
}

static int mem_alloc(DMem *m, uint32_t bytes) {
    memset(m, 0, sizeof(*m));
    RK_S32 ret = RK_MPI_MMZ_Alloc(&m->blk, bytes,
                                  RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE);
    if (ret != RK_SUCCESS || !m->blk) {
        printf("  mem alloc %u failed ret=%#x\n", bytes, ret);
        return -1;
    }
    m->mem.u64VirAddr = (RK_U64)(uintptr_t)RK_MPI_MMZ_Handle2VirAddr(m->blk);
    m->mem.u64PhyAddr = RK_MPI_MMZ_Handle2PhysAddr(m->blk);
    m->mem.u32Size = bytes;
    memset((void *)(uintptr_t)m->mem.u64VirAddr, 0, bytes);
    mem_flush_to_dev(m);
    return 0;
}

static void mem_free(DMem *m) {
    if (m->blk) {
        RK_MPI_MMZ_Free(m->blk);
        m->blk = NULL;
    }
}

static uint8_t *row_ptr(DImage *d, int y) {
    return (uint8_t *)(uintptr_t)d->img.au64VirAddr[0] +
           (size_t)y * d->img.au32Stride[0];
}

static uint8_t src_px(int x, int y) {
    int v = (x * 3 + y * 5) & 0xff;
    if (x >= 60 && x < 120 && y >= 40 && y < 100)
        v = 220; /* bright block */
    if (x >= 180 && x < 240 && y >= 80 && y < 140)
        v = (x + y) & 1 ? 20 : 180; /* checker noise block */
    return (uint8_t)v;
}

static void fill_src(DImage *d) {
    for (int y = 0; y < H; y++) {
        uint8_t *row = row_ptr(d, y);
        for (int x = 0; x < W; x++)
            row[x] = src_px(x, y);
    }
    img_flush_to_dev(d);
}

static RK_S32 wait_job(IVE_HANDLE h) {
    bool finish = false;
    RK_S32 ret;
    for (int i = 0; i < 1000; i++) {
        ret = RK_MPI_IVE_Query(h, &finish, true);
        if (ret != ERR_IVE_QUERY_TIMEOUT)
            break;
        usleep(100);
    }
    return (ret == RK_SUCCESS && finish) ? RK_SUCCESS : (ret ? ret : RK_FAILURE);
}

static void summarize(const char *name, const uint8_t *p, int stride, int w, int h,
                      int verified, double ms) {
    uint32_t min = 255, max = 0;
    uint64_t sum = 0;
    for (int y = 0; y < h; y++) {
        const uint8_t *row = p + (size_t)y * stride;
        for (int x = 0; x < w; x++) {
            uint8_t v = row[x];
            if (v < min) min = v;
            if (v > max) max = v;
            sum += v;
        }
    }
    printf("%-22s %s  %6.2f ms  min=%3u max=%3u mean=%6.2f\n", name,
           verified ? "PASS" : "FAIL", ms, min, max,
           (double)sum / ((double)w * h));
    if (!verified)
        g_fail++;
}


static void test_dma(void) {
    DImage src, dst;
    if (img_alloc(&src, IVE_IMAGE_TYPE_U8C1, W, H) ||
        img_alloc(&dst, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    fill_src(&src);
    IVE_DATA_S sdata = {0}, ddata = {0};
    sdata.u64PhyAddr = src.img.au64PhyAddr[0];
    sdata.u64VirAddr = src.img.au64VirAddr[0];
    sdata.u32Stride = src.img.au32Stride[0];
    sdata.u32Width = W;
    sdata.u32Height = H;
    ddata.u64PhyAddr = dst.img.au64PhyAddr[0];
    ddata.u64VirAddr = dst.img.au64VirAddr[0];
    ddata.u32Stride = dst.img.au32Stride[0];
    ddata.u32Width = W;
    ddata.u32Height = H;
    IVE_DMA_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_DMA_MODE_DIRECT_COPY;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_DMA(&h, &sdata, &ddata, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&dst);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            ok = memcmp(row_ptr(&src, y), row_ptr(&dst, y), W) == 0;
    }
    summarize("DMA direct copy", (uint8_t *)(uintptr_t)dst.img.au64VirAddr[0],
              dst.img.au32Stride[0], W, H, ok, dt);

    /* memset 8-byte mode: operate on dst in-place */
    memset(row_ptr(&dst, 0), 0xAA, (size_t)dst.img.au32Stride[0] * H);
    img_flush_to_dev(&dst);
    ctrl.enMode = IVE_DMA_MODE_SET_8BYTE;
    ctrl.u64Val = 0x1122334455667788ULL;
    h = 0;
    t0 = now_ms();
    ret = RK_MPI_IVE_DMA(&h, &ddata, NULL, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0;
    ok = ret == RK_SUCCESS;
    img_sync_from_dev(&dst);
    if (ok) {
        const uint8_t pat[8] = {0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11};
        for (int y = 0; y < H && ok; y++) {
            const uint8_t *row = row_ptr(&dst, y);
            for (int x = 0; x < W; x++) {
                if (row[x] != pat[x & 7]) { ok = 0; break; }
            }
        }
    }
    summarize("DMA set-8byte", (uint8_t *)(uintptr_t)dst.img.au64VirAddr[0],
              dst.img.au32Stride[0], W, H, ok, dt);
    img_free(&src);
    img_free(&dst);
}

static DImage g_src;

static void test_filter(void) {
    DImage out;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    IVE_FILTER_CTRL_S ctrl = {0};
    static const RK_S8 mask[25] = {1, 2, 3, 2, 1, 2, 5, 6, 5, 2,
                                   3, 6, 8, 6, 3, 2, 5, 6, 5, 2,
                                   1, 2, 3, 2, 1};
    memcpy(ctrl.as8Mask, mask, sizeof(mask));
    ctrl.u8Norm = 7;
    ctrl.u8OutMode = 0;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_Filter(&h, &g_src.img, &out.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        uint8_t *o = (uint8_t *)(uintptr_t)out.img.au64VirAddr[0];
        uint8_t *s = (uint8_t *)(uintptr_t)g_src.img.au64VirAddr[0];
        ok = memcmp(o, s, W * H) != 0;
    }
    summarize("Filter 5x5 blur", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&out);
}

static void test_thresh_morph(DImage *bin, DImage *dil, DImage *ero) {
    if (img_alloc(bin, IVE_IMAGE_TYPE_U8C1, W, H) ||
        img_alloc(dil, IVE_IMAGE_TYPE_U8C1, W, H) ||
        img_alloc(ero, IVE_IMAGE_TYPE_U8C1, W, H))
        return;

    IVE_THRESH_U8_CTRL_S tc = {0};
    tc.enMode = IVE_THRESH_MODE_BINARY;
    tc.u8LowThr = 100;
    tc.u8MinVal = 0;
    tc.u8MaxVal = 255;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_Thresh(&h, &g_src.img, &bin->img, &tc, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(bin);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                uint8_t expect = src_px(x, y) <= 100 ? 0 : 255;
                if (row_ptr(bin, y)[x] != expect) { ok = 0; break; }
            }
    }
    summarize("Thresh binary", (uint8_t *)(uintptr_t)bin->img.au64VirAddr[0],
              bin->img.au32Stride[0], W, H, ok, dt);

    static const RK_U8 mask[25] = {0, 0, 255, 0, 0, 0, 0, 255, 0, 0,
                                   255, 255, 255, 255, 255,
                                   0, 0, 255, 0, 0, 0, 0, 255, 0, 0};
    IVE_DILATE_CTRL_S dc;
    IVE_ERODE_CTRL_S ec;
    memset(&dc, 0, sizeof(dc));
    memset(&ec, 0, sizeof(ec));
    memcpy(dc.au8Mask, mask, sizeof(mask));
    memcpy(ec.au8Mask, mask, sizeof(mask));

    h = 0;
    t0 = now_ms();
    ret = RK_MPI_IVE_Dilate(&h, &bin->img, &dil->img, &dc, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0;
    ok = ret == RK_SUCCESS;
    img_sync_from_dev(dil);
    if (ok) {
        uint32_t white = 0, white_in = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) {
                uint8_t v = row_ptr(dil, y)[x];
                if (v != 0 && v != 255) ok = 0;
                if (v == 255) white++;
                if (row_ptr(bin, y)[x] == 255) white_in++;
            }
        ok = ok && white >= white_in;
    }
    summarize("Dilate 5x5 cross", (uint8_t *)(uintptr_t)dil->img.au64VirAddr[0],
              dil->img.au32Stride[0], W, H, ok, dt);

    h = 0;
    t0 = now_ms();
    ret = RK_MPI_IVE_Erode(&h, &bin->img, &ero->img, &ec, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0;
    ok = ret == RK_SUCCESS;
    img_sync_from_dev(ero);
    if (ok) {
        uint32_t white = 0, white_in = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) {
                uint8_t v = row_ptr(ero, y)[x];
                if (v != 0 && v != 255) ok = 0;
                if (v == 255) white++;
                if (row_ptr(bin, y)[x] == 255) white_in++;
            }
        ok = ok && white <= white_in;
    }
    summarize("Erode 5x5 cross", (uint8_t *)(uintptr_t)ero->img.au64VirAddr[0],
              ero->img.au32Stride[0], W, H, ok, dt);
}

static void test_map(void) {
    DImage out;
    DMem lut;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H) || mem_alloc(&lut, 256))
        return;
    uint8_t *tbl = (uint8_t *)(uintptr_t)lut.mem.u64VirAddr;
    for (int i = 0; i < 256; i++)
        tbl[i] = (uint8_t)(255 - i);
    mem_flush_to_dev(&lut);
    IVE_MAP_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_MAP_MODE_U8;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_Map(&h, &g_src.img, &lut.mem, &out.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                if ((int)row_ptr(&out, y)[x] != 255 - (int)src_px(x, y)) {
                    ok = 0; break;
                }
            }
    }
    summarize("Map invert LUT", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&out);
    mem_free(&lut);
}

static void test_ordstat(void) {
    DImage mn, med, mx;
    if (img_alloc(&mn, IVE_IMAGE_TYPE_U8C1, W, H) ||
        img_alloc(&med, IVE_IMAGE_TYPE_U8C1, W, H) ||
        img_alloc(&mx, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    /* Empirically on current librve: raw enMode 0=MIN, 1=MEDIAN, 2=MAX
     * (3x3 window), although the vendor header names enum 1=MAX, 2=MIN.
     * Use raw values and verify against an independent 3x3 CPU reference. */
    const char *names[3] = {"OrdStat 3x3 min", "OrdStat 3x3 median",
                            "OrdStat 3x3 max"};
    DImage *outs[3] = {&mn, &med, &mx};
    for (int i = 0; i < 3; i++) {
        IVE_ORD_STAT_FILTER_CTRL_S ctrl = {0};
        ctrl.enMode = (IVE_ORD_STAT_FILTER_MODE_E)i;
        IVE_HANDLE h = 0;
        double t0 = now_ms();
        RK_S32 ret = RK_MPI_IVE_OrdStatFilter(&h, &g_src.img, &outs[i]->img,
                                              &ctrl, RK_TRUE);
        if (ret == RK_SUCCESS) ret = wait_job(h);
        double dt = now_ms() - t0;
        int ok = ret == RK_SUCCESS;
        img_sync_from_dev(outs[i]);
        if (ok) {
            for (int y = 1; y < H - 1 && ok; y++) {
                for (int x = 1; x < W - 1; x++) {
                    uint8_t win[9];
                    int n = 0;
                    for (int dy = -1; dy <= 1; dy++)
                        for (int dx = -1; dx <= 1; dx++)
                            win[n++] = src_px(x + dx, y + dy);
                    for (int a = 0; a < 9; a++)
                        for (int b = a + 1; b < 9; b++)
                            if (win[b] < win[a]) { uint8_t t = win[a]; win[a] = win[b]; win[b] = t; }
                    uint8_t expect = i == 0 ? win[0] : (i == 1 ? win[4] : win[8]);
                    if (row_ptr(outs[i], y)[x] != expect) { ok = 0; break; }
                }
            }
        }
        summarize(names[i], (uint8_t *)(uintptr_t)outs[i]->img.au64VirAddr[0],
                  outs[i]->img.au32Stride[0], W, H, ok, dt);
    }
    img_free(&mn);
    img_free(&med);
    img_free(&mx);
}

static void test_lbp(void) {
    DImage out;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    IVE_LBP_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_LBP_CMP_MODE_NORMAL;
    ctrl.un8BitThr.s8Val = 8;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_LBP(&h, &g_src.img, &out.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        uint64_t diff = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (row_ptr(&out, y)[x] != src_px(x, y)) diff++;
        ok = diff > 100;
    }
    summarize("LBP normal", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&out);
}

static void test_integ(void) {
    DImage out;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U32C1, W, H))
        return;
    DMem stg;
    if (mem_alloc(&stg, W * H * 6)) {
        img_free(&out);
        return;
    }
    IVE_INTEG_CTRL_S ctrl = {0};
    ctrl.enOutCtrl = IVE_INTEG_OUT_CTRL_SUM;
    ctrl.stMem = stg.mem;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_Integ(&h, &g_src.img, &out.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        /* Verify bottom-right total equals sum of all source pixels. */
        uint64_t expect = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) expect += src_px(x, y);
        const uint32_t *u32 = (const uint32_t *)(uintptr_t)out.img.au64VirAddr[0];
        uint32_t got = u32[(size_t)(H - 1) * out.img.au32Stride[0] + (W - 1)];
        ok = got == (uint32_t)expect;
        printf("%-22s %s  %6.2f ms  total=%u (expect=%llu)\n",
               "Integral sum U32", ok ? "PASS" : "FAIL", dt, got,
               (unsigned long long)expect);
        if (!ok) g_fail++;
    } else {
        summarize("Integral sum U32", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
                  out.img.au32Stride[0], W, H, 0, dt);
    }
    img_free(&out);
    mem_free(&stg);
}

static void test_eqhist(void) {
    DImage out;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    DMem hist;
    if (mem_alloc(&hist, 256 * sizeof(RK_U32))) {
        img_free(&out);
        return;
    }
    IVE_EQHIST_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_EQUALIZE_MODE_EQHIST;
    ctrl.u32HistMem.u64VirAddr = hist.mem.u64VirAddr;
    ctrl.u32HistMem.u64PhyAddr = hist.mem.u64PhyAddr;
    ctrl.u32HistMem.u32Size = hist.mem.u32Size;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_EqualizeHist(&h, &g_src.img, &out.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    mem_sync_from_dev(&hist);
    if (ok) {
        uint32_t mn = 255, mx = 0;
        uint8_t *o = (uint8_t *)(uintptr_t)out.img.au64VirAddr[0];
        int changed = 0;
        for (int y = 0; y < H; y++) {
            uint8_t *row = o + (size_t)y * out.img.au32Stride[0];
            for (int x = 0; x < W; x++) {
                if (row[x] < mn) mn = row[x];
                if (row[x] > mx) mx = row[x];
                if (row[x] != src_px(x, y)) changed++;
            }
        }
        ok = changed > W * H / 2 && mx - mn > 200;
    }
    summarize("EqualizeHist", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&out);
    mem_free(&hist);
}

static void test_csc(void) {
    DImage src, dst;
    if (img_alloc(&src, IVE_IMAGE_TYPE_YUV420SP, W, H) ||
        img_alloc(&dst, IVE_IMAGE_TYPE_U8C3_PACKAGE, W, H))
        return;
    /* Y pattern + neutral chroma (U=V=128). Fixed RGB range is [16,235];
     * FULL_BT601 mode expands limited-range video Y to full RGB [0,255]. */
    for (int y = 0; y < H; y++) {
        uint8_t *yr = row_ptr(&src, y);
        for (int x = 0; x < W; x++)
            yr[x] = src_px(x, y);
        if ((y & 1) == 0) {
            uint8_t *uv = (uint8_t *)(uintptr_t)src.img.au64VirAddr[1] +
                          (size_t)(y / 2) * src.img.au32Stride[1];
            for (int x = 0; x < W; x++) uv[x] = 128;
        }
    }
    img_flush_to_dev(&src);
    IVE_CSC_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_CSC_MODE_FULL_BT601_YUV2RGB;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_CSC(&h, &src.img, &dst.img, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&dst);
    if (ok) {
        uint64_t bad = 0;
        for (int y = 0; y < H; y++) {
            const uint8_t *rgb = (const uint8_t *)(uintptr_t)dst.img.au64VirAddr[0] +
                                 (size_t)y * dst.img.au32Stride[0] * 3;
            for (int x = 0; x < W; x++) {
                int yv = src_px(x, y);
                int e = ((yv - 16) * 255 + 109) / 219;
                e = e < 0 ? 0 : (e > 255 ? 255 : e);
                if (abs((int)rgb[x * 3] - e) > 2 ||
                    abs((int)rgb[x * 3 + 1] - e) > 2 ||
                    abs((int)rgb[x * 3 + 2] - e) > 2)
                    bad++;
            }
        }
        ok = bad == 0;
        printf("  csc_limited_expected mismatches=%llu\n",
               (unsigned long long)bad);
    }
    summarize("CSC NV12->RGB601", (uint8_t *)(uintptr_t)dst.img.au64VirAddr[0],
              dst.img.au32Stride[0] * 3, W, H, ok, dt);
    img_free(&src);
    img_free(&dst);
}

static void test_canny(void) {
    DImage edge;
    DMem mem;
    if (img_alloc(&edge, IVE_IMAGE_TYPE_U8C1, W, H) ||
        mem_alloc(&mem, W * H))
        return;
    IVE_CANNY_EDGE_CTRL_S ctrl = {0};
    static const RK_S8 mask[25] = {0, 0, 0, 0, 0, 0, -1, 0, 1, 0,
                                   0, -2, 0, 2, 0, 0, -1, 0, 1, 0,
                                   0, 0, 0, 0, 0};
    memcpy(ctrl.as8Mask, mask, sizeof(mask));
    ctrl.u16LowThr = 50;
    ctrl.u16HighThr = 150;
    ctrl.stMem = mem.mem;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_CannyEdge(&h, &g_src.img, &edge.img, NULL, &ctrl,
                                      RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&edge);
    uint32_t edge_px = 0;
    if (ok) {
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (row_ptr(&edge, y)[x]) edge_px++;
        printf("  canny edge pixels=%u\n", edge_px);
        ok = edge_px > 100;
    }
    summarize("Canny edge 3x3", (uint8_t *)(uintptr_t)edge.img.au64VirAddr[0],
              edge.img.au32Stride[0], W, H, ok, dt);
    img_free(&edge);
    mem_free(&mem);
}

static void test_mag_ang(void) {
    DImage mag, ang;
    DMem mem;
    if (img_alloc(&mag, IVE_IMAGE_TYPE_U16C1, W, H) ||
        img_alloc(&ang, IVE_IMAGE_TYPE_U8C1, W, H) ||
        mem_alloc(&mem, W * H * 4))
        return;
    IVE_MAG_AND_ANG_CTRL_S ctrl = {0};
    static const RK_S8 mask[25] = {-1, -2, 0, 2, 1, -4, -8, 0, 8, 4,
                                   -6, -12, 0, 12, 6, -4, -8, 0, 8, 4,
                                   -1, -2, 0, 2, 1};
    memcpy(ctrl.as8Mask, mask, sizeof(mask));
    ctrl.u16Thr = 0;
    ctrl.stMem = mem.mem;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_MagAndAng(&h, &g_src.img, &mag.img, &ang.img,
                                      &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&mag);
    img_sync_from_dev(&ang);
    uint32_t mag_px = 0, ang_px = 0;
    uint32_t mag_max = 0;
    if (ok) {
        const uint16_t *mp = (const uint16_t *)(uintptr_t)mag.img.au64VirAddr[0];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) {
                uint16_t v = mp[(size_t)y * mag.img.au32Stride[0] + x];
                if (v) mag_px++;
                if (v > mag_max) mag_max = v;
            }
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (row_ptr(&ang, y)[x]) ang_px++;
        printf("  mag nonzero=%u max=%u ang nonzero=%u\n", mag_px, mag_max,
               ang_px);
        ok = mag_px > 100 && ang_px > 100;
    }
    if (ok) {
        printf("%-22s PASS  %6.2f ms  mag_max=%u nonzero=%u\n",
               "MagAndAng 5x5", dt, mag_max, mag_px);
    } else {
        printf("%-22s FAIL  %6.2f ms\n", "MagAndAng 5x5", dt);
        g_fail++;
    }
    img_free(&mag);
    img_free(&ang);
    mem_free(&mem);
}

static void test_sad(void) {
    enum { SW = W, SH = 176, BW = SW / 8, BH = SH / 8 };
    DImage s1, s2, dst;
    if (img_alloc(&s1, IVE_IMAGE_TYPE_U8C1, SW, SH) ||
        img_alloc(&s2, IVE_IMAGE_TYPE_U8C1, SW, SH) ||
        img_alloc(&dst, IVE_IMAGE_TYPE_U8C1, BW, BH))
        return;
    uint8_t *p1 = (uint8_t *)(uintptr_t)s1.img.au64VirAddr[0];
    uint8_t *p2 = (uint8_t *)(uintptr_t)s2.img.au64VirAddr[0];
    for (int y = 0; y < SH; y++)
        for (int x = 0; x < SW; x++) {
            uint8_t v = src_px(x, y);
            p1[(size_t)y * s1.img.au32Stride[0] + x] = v;
            p2[(size_t)y * s2.img.au32Stride[0] + x] = (uint8_t)(255 - v);
        }
    img_flush_to_dev(&s1);
    img_flush_to_dev(&s2);
    IVE_SAD_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_SAD_MODE_MB_8X8;
    ctrl.enOutMode = IVE_SAD_OUT_MODE_SAD;
    ctrl.enOutBits = IVE_SAD_OUT_8_BITS;
    ctrl.u16Thr = 128;
    ctrl.u8MinVal = 16;
    ctrl.u8MaxVal = 236;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_SAD(&h, &s1.img, &s2.img, &dst.img, NULL, &ctrl,
                                RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&dst);
    uint32_t nonzero = 0, maxv = 0;
    if (ok) {
        for (int y = 0; y < BH; y++)
            for (int x = 0; x < BW; x++) {
                uint8_t v = row_ptr(&dst, y)[x];
                if (v) nonzero++;
                if (v > maxv) maxv = v;
            }
        printf("  sad 8x8 %dx%d nonzero=%u max=%u\n", BW, BH, nonzero, maxv);
        ok = nonzero > 0 && maxv > 0;
    }
    summarize("SAD 8x8 8bit", (uint8_t *)(uintptr_t)dst.img.au64VirAddr[0],
              dst.img.au32Stride[0], BW, BH, ok, dt);
    img_free(&s1);
    img_free(&s2);
    img_free(&dst);
}

static void test_logic(DImage *bin, DImage *dil) {
    DImage out;
    if (!bin || !dil || img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H))
        return;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_And(&h, &bin->img, &dil->img, &out.img, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                uint8_t a = row_ptr(bin, y)[x], b = row_ptr(dil, y)[x];
                if (row_ptr(&out, y)[x] != (uint8_t)(a & b)) { ok = 0; break; }
            }
    }
    summarize("Logic And (bin&dil)", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);

    h = 0; t0 = now_ms();
    ret = RK_MPI_IVE_Or(&h, &bin->img, &dil->img, &out.img, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0; ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                if (row_ptr(&out, y)[x] != (uint8_t)(row_ptr(bin, y)[x] | row_ptr(dil, y)[x])) { ok = 0; break; }
            }
    }
    summarize("Logic Or (bin|dil)", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);

    h = 0; t0 = now_ms();
    ret = RK_MPI_IVE_Xor(&h, &bin->img, &dil->img, &out.img, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0; ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                if (row_ptr(&out, y)[x] != (uint8_t)(row_ptr(bin, y)[x] ^ row_ptr(dil, y)[x])) { ok = 0; break; }
            }
    }
    summarize("Logic Xor (bin^dil)", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);

    /* Sub ABS: |src1 - src2| where src2 = 255 - src1. */
    DImage inv;
    if (img_alloc(&inv, IVE_IMAGE_TYPE_U8C1, W, H)) { img_free(&out); return; }
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            row_ptr(&inv, y)[x] = (uint8_t)(255 - src_px(x, y));
    img_flush_to_dev(&inv);
    IVE_SUB_CTRL_S sc = {0};
    sc.enMode = IVE_SUB_MODE_ABS;
    h = 0; t0 = now_ms();
    ret = RK_MPI_IVE_Sub(&h, &g_src.img, &inv.img, &out.img, &sc, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0; ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W; x++) {
                int e = abs(src_px(x, y) - (255 - src_px(x, y)));
                if ((int)row_ptr(&out, y)[x] != e) { ok = 0; break; }
            }
    }
    summarize("Sub ABS image", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&inv);
    img_free(&out);
}

static void test_add_cast(void) {
    DImage out;
    if (img_alloc(&out, IVE_IMAGE_TYPE_U8C1, W, H))
        return;

    /* ADD with 0.5*A + 0.5*A should reproduce A. */
    IVE_ADD_CTRL_S ac = {0};
    ac.u0q16X = 0x8000;
    ac.u0q16Y = 0x8000;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_Add(&h, &g_src.img, &g_src.img, &out.img, &ac,
                                RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    int maxdiff = 0;
    if (ok) {
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) {
                int d = abs((int)row_ptr(&out, y)[x] - (int)src_px(x, y));
                if (d > maxdiff) maxdiff = d;
            }
        ok = maxdiff <= 1;
        printf("  add_maxdiff=%d\n", maxdiff);
    }
    summarize("Add 0.5A+0.5A", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);

    /* 8BitTo8Bit linear cast: out = (in * numerator / denominator) + bias. */
    IVE_8BIT_TO_8BIT_CTRL_S cc = {0};
    cc.enMode = IVE_8BIT_TO_8BIT_MODE_U8_TO_U8;
    cc.u8Numerator = 128;
    cc.u8Denominator = 255;
    cc.s8Bias = 0;
    h = 0;
    t0 = now_ms();
    ret = RK_MPI_IVE_8BitTo8Bit(&h, &g_src.img, &out.img, &cc, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    dt = now_ms() - t0;
    ok = ret == RK_SUCCESS;
    img_sync_from_dev(&out);
    if (ok) {
        maxdiff = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++) {
                int expect = (src_px(x, y) * 128 + 127) / 255;
                int d = abs((int)row_ptr(&out, y)[x] - expect);
                if (d > maxdiff) maxdiff = d;
            }
        ok = maxdiff <= 2;
        printf("  cast_maxdiff=%d\n", maxdiff);
    }
    summarize("8BitTo8Bit scale", (uint8_t *)(uintptr_t)out.img.au64VirAddr[0],
              out.img.au32Stride[0], W, H, ok, dt);
    img_free(&out);
}

static void test_ncc(void) {
    DMem dst;
    if (mem_alloc(&dst, sizeof(IVE_NCC_DST_MEM_S)))
        return;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_NCC(&h, &g_src.img, &g_src.img, &dst.mem, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    mem_sync_from_dev(&dst);
    const IVE_NCC_DST_MEM_S *r = (const IVE_NCC_DST_MEM_S *)(uintptr_t)dst.mem.u64VirAddr;
    double denom = sqrt((double)r->u64QuadSum1) * sqrt((double)r->u64QuadSum2);
    double ncc = denom > 0 ? (double)r->u64Numerator / denom : 0;
    if (ok) ok = ncc > 0.99;
    printf("%-22s %s  %6.2f ms  ncc=%f\n", "NCC self", ok ? "PASS" : "FAIL",
           dt, ncc);
    if (!ok) g_fail++;
    mem_free(&dst);
}

static void test_ccl(void) {
    enum { CW = 160, CH = 96 };
    DImage img;
    DMem blob, stg;
    if (img_alloc(&img, IVE_IMAGE_TYPE_U8C1, CW, CH) ||
        mem_alloc(&blob, sizeof(IVE_CCBLOB_S)) ||
        mem_alloc(&stg, CW * CH))
        return;
    memset((void *)(uintptr_t)img.img.au64VirAddr[0], 0, img.bytes);
    for (int y = 16; y < 46; y++)
        memset((uint8_t *)(uintptr_t)img.img.au64VirAddr[0] +
                   (size_t)y * img.img.au32Stride[0] + 16, 255, 40);
    for (int y = 56; y < 76; y++)
        memset((uint8_t *)(uintptr_t)img.img.au64VirAddr[0] +
                   (size_t)y * img.img.au32Stride[0] + 104, 255, 24);
    img_flush_to_dev(&img);

    IVE_CCL_CTRL_S ctrl = {0};
    ctrl.enMode = IVE_CCL_MODE_8C;
    ctrl.u16InitAreaThr = 4;
    ctrl.u16Step = 2;
    ctrl.stMem = stg.mem;
    IVE_HANDLE h = 0;
    double t0 = now_ms();
    RK_S32 ret = RK_MPI_IVE_CCL(&h, &img.img, &blob.mem, &ctrl, RK_TRUE);
    if (ret == RK_SUCCESS) ret = wait_job(h);
    double dt = now_ms() - t0;
    int ok = ret == RK_SUCCESS;
    mem_sync_from_dev(&blob);
    const IVE_CCBLOB_S *b = (const IVE_CCBLOB_S *)(uintptr_t)blob.mem.u64VirAddr;
    uint32_t regions = b->u8RegionNum;
    int saw1 = 0, saw2 = 0;
    for (int i = 0; i < IVE_MAX_REGION_NUM && ok; i++) {
        const IVE_REGION_S *r = &b->astRegion[i];
        if (r->u32Area == 0) continue;
        if (r->u32Area == 40 * 30 && r->u16Left == 16 && r->u16Right == 55 &&
            r->u16Top == 16 && r->u16Bottom == 45) saw1++;
        if (r->u32Area == 24 * 20 && r->u16Left == 104 && r->u16Right == 127 &&
            r->u16Top == 56 && r->u16Bottom == 75) saw2++;
    }
    if (ok)
        ok = regions == 2 && saw1 == 1 && saw2 == 1 && b->s8LabelStatus == 0;
    printf("%-22s %s  %6.2f ms  regions=%u status=%d areas=%u,%u\n",
           "CCL 8-connected", ok ? "PASS" : "FAIL", dt, regions,
           b->s8LabelStatus, saw1, saw2);
    if (!ok) g_fail++;
    img_free(&img);
    mem_free(&blob);
    mem_free(&stg);
}

int main(void) {
    printf("RVE demo start / board %dx%d\n", W, H);
    RK_S32 ret = RK_MPI_SYS_Init();
    if (ret != RK_SUCCESS) {
        printf("RK_MPI_SYS_Init failed %#x\n", ret);
        return 1;
    }
    ret = RK_MPI_IVE_Init();
    if (ret != RK_SUCCESS) {
        printf("RK_MPI_IVE_Init failed %#x\n", ret);
        RK_MPI_SYS_Exit();
        return 1;
    }
    if (img_alloc(&g_src, IVE_IMAGE_TYPE_U8C1, W, H)) {
        RK_MPI_IVE_Deinit();
        RK_MPI_SYS_Exit();
        return 1;
    }
    fill_src(&g_src);

    test_dma();
    test_filter();
    DImage bin = {0}, dil = {0}, ero = {0};
    test_thresh_morph(&bin, &dil, &ero);
    test_map();
    test_ordstat();
    test_lbp();
    test_integ();
    test_eqhist();
    test_csc();
    test_canny();
    test_mag_ang();
    test_sad();
    test_logic(&bin, &dil);
    test_add_cast();
    test_ncc();
    test_ccl();

    img_free(&bin);
    img_free(&dil);
    img_free(&ero);
    img_free(&g_src);

    RK_MPI_IVE_Deinit();
    RK_MPI_SYS_Exit();
    printf("RVE demo done: %s\n", g_fail ? "FAILURES" : "ALL PASS");
    return g_fail ? 1 : 0;
}
