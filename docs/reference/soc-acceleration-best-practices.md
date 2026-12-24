# SoC 加速器选型与最佳实践（RV1106 / Luckfox Pico Pro Max）

> **这篇讲什么**：RV1106 上 ISP/RKAIQ、VI/VPSS、MPP/VENC、RGA、RVE/IVE、
> NPU/RockIVA、RGN/OSD 与 CPU/NEON 各自适合什么、怎样串成低拷贝低延迟链路，
> 以及内存、缓存、线程和验证方面的实践经验。**§10 按单元详细列出源码入口、
> API 调用顺序、关键参数、常见坑和验证边界**，改代码时可直接对照。先了解
> 摄像头数据流可看
> [摄像头链路、ISP、MPP 与 SC3336](../topics/camera-isp-mpp.md)，内存限制看
> [内存布局与 CMA 预留](memory-layout.md)，RVE 接口与历史排查看
> [RKIVE / RVE 调研与实测](../topics/ive-rve.md)。

本文面向当前仓库的默认硬件与固件：RV1106G3 单核 Cortex-A7、256 MiB DRAM
（Pro Max 可用 `MemTotal` 约 180 MiB，其中 66 MiB 是 `rk_dma_heap_cma` 预留）、
SC3336 摄像头、SPI NAND、Buildroot、非 RT 5.10.160 内核、UVC solution。

## 1. 先记住这几条

1. **能硬件绑定就不要 CPU 搬帧**：主视频链路优先
   `ISP -> VI -> VPSS -> VENC` 内核零拷贝绑定；只有确实需要逐像素处理时才让
   CPU 取帧。
2. **让加速器吃小图或 ROI**：统计、检测、光流、边缘等先降分辨率或裁剪 ROI，
   不要把 1080p 整帧送进 CPU 逐像素循环。640×480 和 1920×1080 的实测代价可能
   相差近一个数量级。
3. **按任务选专用单元**：画质/3A 用 ISP/RKAIQ；缩放/裁剪/格式/合成用
   VPSS/RGA；编码用 MPP/VENC；固定 CV 算子用 RVE；AI 模型用 NPU/RNP；
   叠加显示用 RGN/OSD；CPU/NEON 做控制、轻量后处理和小数据统计。
4. **内存和缓存是很多“算子不工作”的真凶**：CMA 只有几十 MiB；DMA/RVE/NPU
   看到的物理地址与 CPU 虚拟地址语义不同；stride、对齐、cache flush 和
   `MB_BLK` 生命周期必须成对管理。
5. **单核 A7 的预算是 33.3 ms/帧（30 fps）**：包括 ISP/VI/VPSS/VENC、RVE/NPU、
   CPU 后处理、OSD、USB/UVC 拷贝和系统其他任务；先测出每段耗时，再决定
   分辨率、帧率和是否值得启用。
6. **一个摄像头链路只由一个进程拥有**：不要同时运行两个 `rk_mpi_uvc`、反复
   `kill -9` 或同时打开 camera/ISP；调试用 `/etc/init.d/S99uvc` 和
   `project/scripts/debug/app.sh`。

## 2. SoC 加速单元职责表

| 单元 | 内核/用户态入口 | 最适合 | 不适合 / 注意事项 | 本仓当前状态 |
| --- | --- | --- | --- | --- |
| **ISP3.2 + RKAIQ** | `video_rkisp.ko` / `librkaiq` / IQ JSON / `isp.c` | Raw Bayer 处理、3A（AE/AWB）、LSC、CCM、Gamma、2D/3D 降噪、锐化、HDR/WDR、LDCH 等画质链路 | 不是通用滤镜 API；`rkuvc.ini` 部分 adjustment 参数尚未全部下发到 ISP，改参数要确认实际控制路径 | UVC/SC3336 链路已验证；当前 IQ 文件 `sc3336_CMK-OT2119-PC1_30IRC-F16.json` |
| **VI（RKCIF/MPP VI）** | `video_rkcif.ko` / `rk_mpi_vi.h` | 采集 ISP 输出；按通道输出不同分辨率/格式；向 UVC、NN、统计线程分发 | 每个通道都要 buffer 和线程消费；多通道会增加内存/带宽；不是任意“免费金字塔”；通道 0=MP、1=SP、2=BP，3=MPDS 需要主路径运行 | UVC 主通道、NN 640×360 通道、统计 320×180 小通道均已验证 |
| **VPSS** | `rockit` / `rk_mpi_vpss.h` | 主链路缩放、裁剪、帧率转换、分组输出；与 VENC 直接绑定 | 绑定给 VENC 时 `u32Depth=0`，应用再 `GetChnFrame` 会拿不到帧；用户态取帧时不要同时绑定下游 | UVC 主路径 `VI -> VPSS -> VENC` 绑定已验证 |
| **MPP/VENC** | `mpp_vcodec.ko` / `rk_mpi_venc.h` | H.264/H.265/MJPEG 硬件编码、码率控制、GOP、QP/ROI、镜像/旋转、输出码流 MB | 不是滤镜/图像处理库；不要重复编码或把大帧反复 memcpy | 1080p30 MJPEG/H264/H265 UVC 已验证 |
| **RGA** | `rga3.ko`（`CONFIG_ROCKCHIP_MULTI_RGA=m`）/ `librga` | 2D 缩放、裁剪、旋转/翻转、YUV/RGB 格式转换、alpha 混合、图层合成、矩形填充、小图后处理 | 不适合复杂卷积/风格化滤镜；RGA 与 VPSS/RGN 职责有重叠，主链路上优先不增加额外拷贝 | 当前 UVC 主链路未直接接入 RGA；库/驱动已随固件提供 |
| **RVE / RKIVE** | `rve.ko` / `librve` / `rk_mpi_ive.h` | 固定功能 CV 算子：直方图、Sobel/Canny/纹理、ST 角点、NCC、SAD、光流、GMM、CCL、阈值/滤波等；适合小分辨率灰度图 | 多数算子只接 `U8C1` 或特定格式；输出常是 S16/U16/binary，接回 NV12 仍需 CPU/RGA 转换；不是 1080p 通用滤镜；CPU/MMZ 访问必须做 cache 同步 | HIST/Sobel/STCandiCorner/STCorner/NCC 已实测；DMA/Filter/Thresh/Morph/Map/OrdStat/LBP/Integral/EqualizeHist/CSC/Canny/MagAndAng/SAD/Logic/Add/Sub/8BitTo8Bit/CCL 已由 `project/app/rve_demo` 小图逐项验证；UVC 实时相机效果 `uvc_rve_effect.cpp`（sketch/neon/comic/thermal/dream）640×480 30fps、720p 约 30fps 已验证；GMM/光流等仍待验证 |
| **NPU / RKNPU + RockIVA** | `rknpu.ko` / `librknnmrt` / `librockiva` | 人脸/目标检测、分类、分割等模型推理；RockIVA PFP 模型在 640×360 上约 10 fps | 不要把 1080p 每帧都送推理；模型、runtime、驱动版本要匹配；推理是异步回调，结果通过快照共享 | RockIVA 640×360 人脸推理 + OSD 已验证；自定义 RKNN 模型未在本文验证 |
| **RGN / OSD** | `rk_mpi_rgn.h` / `osd.c` | 在 VENC 输出上叠加 RGBA 图层：文字、logo、边框、简单统计图形、报警区域 | 不是图像算法加速器；RV1106 大画布 RGN 有 vendor 限制，本仓采用小 tile 分块（720p 4×640×368，1080p 4×960×544）；`u32Layer` 仅 0..7，不要生成 9 个 tile；更新 canvas 要由单线程负责 | 人脸框分块 OSD + 1080p 4-tile 统计面板已验证 |
| **CPU / NEON** | Cortex-A7 / GCC/OpenCV/自研 | 控制面、小图/ROI 逐像素处理、统计汇总、协议/UI、音频 NEON 算法 | 单核 A7 上 1080p 全帧逐像素循环会吃掉实时预算；不要把 DSP/编码任务塞到 CPU | 音频 BF/合成器已有 NEON 实践；UVC 端到端 CPU 预算需自测 |

> 每个单元的源码入口、API 调用顺序、参数/结构体、cache 与排错要点见
> [§10 各加速单元编程要点详解](#10-各加速单元编程要点详解)。

补充：

- **RVE 的“图像金字塔”**有两条路：一是用 VI/VPSS/RGA 先给出小分辨率图再交给 RVE；
  二是 RVE 自己的 `RK_MPI_IVE_Pyramid_GetSize/Pyramid_Create` + `LKOpticalFlowPyr`
  做图像金字塔光流。前者实现简单、内存/延迟可控，适合统计/检测类预处理；
  后者只有在明确需要 LK 金字塔光流时再用，当前尚未在本板单独验证。
- MPP 示例中的 TDE 等模块是通用样例路径，不等于本板 UVC 已验证链路；RV1106 上
  优先使用 `VI/VPSS/VENC/RGA/RGN` 组合。
- 音频波束形成/AI 降噪/合成器是 CPU NEON 软件算法链路，不是 RVE/NPU 的通用
  加速器，详见 [音频栈文档](../topics/audio.md) 和 [FluidSynth RT 文档](../topics/fluidsynth-rt.md)。

## 3. 典型任务怎么选

| 需求 | 首选方案 | 备选/说明 |
| --- | --- | --- |
| 画面亮度、对比度、饱和度、白平衡、曝光、降噪、锐化、HDR/WDR | ISP/RKAIQ（优先通过 IQ JSON/3A，或补全 `isp.c` 控制接口） | 不要在 CPU/RVE 对编码后视频做全帧滤镜；需要运行时控制时先确认 `rkuvc.ini`/PU 实际到达 ISP |
| 缩放、裁剪、旋转、镜像、YUV/RGB 转换、水印/画中画合成 | 主链路用 VPSS/VENC；后处理/非标合成用 RGA；显示叠加用 RGN | 主链路里尽量让 VPSS 完成缩放，RGA 用于旁路/小图，避免额外整帧拷贝 |
| H.264/H.265/MJPEG 编码、码率、GOP、ROI/QP | MPP/VENC | 直接 `VPSS -> VENC` 绑定；UVC 用 MPP 输出的 MB 描述符，避免把 YUV 取回用户态再送编码 |
| 人脸/目标检测、分类、分割等 AI 推理 | NPU/RKNPU + RockIVA/RKNN，输入 640×360 或更小，5–15 fps | 推理与 UVC/OSD 用独立线程 + 最新结果快照；模型文件放 `/oem/usr/share/...` 并确认 runtime/驱动匹配 |
| 边缘、角点、NCC、SAD、光流、LBP、GMM、CCL、直方图、阈值 | RVE/IVE 处理小分辨率灰度图（通常取 NV12 的 Y 平面） | 输出若不为 NV12，CPU/NEON 只处理小图/结果统计；不要把 1080p 逐像素后处理放在 CPU |
| 实时统计 + 画面显示（例如直方图/亮度分布/统计面板） | 小分辨率 VI 通道（或 RGA/VPSS 降采样）→ RVE Hist → 小快照 → OSD 线程画在 RGBA tile 上 | 推荐 320×180/640×360、10–15 fps 统计、20–25 fps 刷新 OSD；详见第 6 节 |
| 复杂逐像素滤镜/风格化/强卷积 | 先降分辨率/ROI，再用 CPU NEON/OpenCV 或 NPU 模型 | 不要期待 MPP/VENC/RVE 直接提供通用滤镜；单核 A7 上 1080p30 全帧 CPU 滤镜通常不达标 |
| 实时音频处理/合成 | CPU NEON + ALSA，独立线程/实时优先级按场景设置 | 与视频 RVE/NPU 不同域；RT 内核必须配套重建所有内核模块 |

## 4. 数据流与绑定原则

### 4.1 推荐的主链路

```text
SC3336 -> MIPI D-PHY -> CSI2 -> RKCIF -> ISP/RKAIQ -> MPP VI
                                      │
                                      ├─ VI UVC 通道（主分辨率） -> VPSS -> VENC -> UVC
                                      ├─ VI NN 通道（小分辨率） -> RockIVA -> 结果快照
                                      └─ （可选）VI/VPSS/RGA 小图 -> RVE -> 统计/结果快照
                                                                   │
                                                                   ▼
                                                          RGN/OSD tile -> VENC
```

- 主画面（UVC/VENC）只走**硬件绑定**：`RK_MPI_SYS_Bind(VI->VPSS)`、
  `RK_MPI_SYS_Bind(VPSS->VENC)`。绑定后没有 CPU YUV 拷贝，延迟最低。
- 旁路分析（NN/RVE/OSD）尽量使用**独立小分辨率通道或降采样缓冲**，把结果做成
  小而固定的结构（快照），不要在主 UVC 线程里做重推理/重循环。
- 当前 UVC solution 已实际配置两个 VI 通道（UVC 主通道与 NN 640×360）；如果要
  再加“统计专用小通道”，先验证 VI 驱动/硬件通道数和 buffer 预算。若新通道不被
  接受，再考虑在 VPSS 增加输出或 RGA 降采样旁路，注意不要破坏主链路零拷贝绑定。

### 4.2 绑定模式 vs 用户态取帧

| 模式 | 配置/调用 | 特点 | 适用场景 |
| --- | --- | --- | --- |
| 硬件绑定 | `RK_MPI_SYS_Bind`，下游通道 `u32Depth=0` | 零拷贝、低延迟、无需 CPU 参与 | VI→VPSS、VPSS→VENC 主画面 |
| 用户态取帧 | 通道 `u32Depth>0`（建议 1–3），`GetChnFrame` + `ReleaseChnFrame` | 应用拿到 MB 描述符，可交给 RVE/NPU/CPU；增加线程/缓冲管理 | NN、RVE 边缘/统计、自定义合成 |

规则：

1. **同一通道不要既绑定下游又用 `GetChnFrame` 抢帧**；如果看到 `GetChnFrame`
   超时，先检查 `u32Depth` 是否被设成 0 或下游已经绑定。
2. 每一帧 `GetChnFrame` 后都必须 `ReleaseChnFrame`，即使处理失败/超时分支也不能漏；
   `RK_MPI_VENC_SendFrame` 成功后按 sample 约定释放输入 MB 引用，输出码流由
   `GetStream`/`ReleaseStream` 配对管理。
3. `mBuff`/UVC buffer 数量不要盲目加大。当前主链路 `VI/VPSS/VENC buf_cnt=1` 是
   为低延迟；用户态处理后处理链路可设 `u32Depth>=3` 降低丢帧，但会增加延迟和 CMA
   占用，需按分辨率压测。
4. `RVE`/`NPU` 处理前不要把整帧复制到新 CPU 缓冲；尽量直接使用其物理地址/dfd
   （RVE 需要 `au64PhyAddr`，NPU/RockIVA 可用 MB/fd），确实需要 CPU 读写时再做
   cache 同步。

## 5. 内存、缓存与缓冲区

### 5.1 CMA 与普通内存

- Pro Max 配置：`rk_dma_heap_cma=66M`，内核 `CONFIG_CMA_INACTIVE=y`。
  `MemTotal` 约 180 MiB；`CmaTotal` 66 MiB 不被普通 buddy 借用，`CmaAllocated`
  随摄像头/编码/NPU/用户态 MMZ 占用变化。
- 排查：`grep -E '^(MemTotal|MemAvailable|CmaTotal|CmaAllocated|CmaReleased|CmaFree):' /proc/meminfo`，
  `tr ' ' '\n' < /proc/cmdline | grep rk_dma_heap_cma`。
- 不要为了 `htop` 显示变大多就随意减小 CMA：高分辨率 UVC、多通道、NPU 模型、
  RVE 输出缓冲和 OSD tile 都要连续物理内存。要调整只能改
  `project/boards/<soc>/<board>/board.mk` 的 `RK_BOOTARGS_CMA_SIZE` 后整包验证。
- 估算每个功能新增的 buffer：例如 1080p NV12 一帧约 3 MiB；4 个输出缓冲 +
  RVE H/V S16 输出（1080p 约 8 MiB）很容易吃掉几十 MiB；小分辨率 640×480
  NV12 仅约 0.46 MiB。

### 5.2 分配、stride 与格式

- 视频帧/设备 DMA 缓冲使用 MPP `MB`/`MB_POOL`（DMA/CMA）或
  `RK_MPI_MMZ_Alloc`；使用 `RK_MPI_MB_Handle2PhysAddr` 给硬件、`Handle2VirAddr`
  给 CPU，不要假设 `VirAddr` 与物理地址有任何固定关系。
- **不要假设 stride == width**：从 `VIDEO_FRAME_S.u32VirWidth`（或实际
  `au32Stride`）取行 stride。NV12 的 UV 平面偏移按 Y 平面大小计算；packed/compressed
  （FBC）帧不能直接按普通 NV12 访问。
- RVE 的 `IVE_IMAGE_S` stride 单位是**元素个数**（如 U8C1 是字节/像素，S16C1 是
  S16 元素），不是字节；输出缓冲按 `stride * height * sizeof(type)` 分配，并注意
  16 像素对齐。RVE 输入多数是 `U8C1`，NV12 帧做统计/边缘通常只取 Y 平面。
- 小图 RVE/NPU 输出可用 `RK_MMZ_ALLOC_UNCACHEABLE` 或显式同步，避免 CPU 读写
  看见旧 cache；大帧输入若是 cached 缓冲，CPU 写后喂 DMA 前要 clean，DMA 写后
  CPU 读前要 invalidate。当前板端实测必须先调用
  `RK_MPI_SYS_MmzFlushCache(blk, RK_FALSE)`（CPU 写后、设备读前）和
  `RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE)`（设备写后、CPU 读前），否则会出现“只更新
  前几行、其余行为旧 0”的假失败；`project/app/rve_demo` 可作为最小参考。
- 错误路径要逆序释放：后处理线程 `join` → 解绑 → 停止通道 → 释放 MMZ/MB/pool →
  销毁 RGN。VENC 清理时注意示例里的 `RK_MPI_SYS_WaitFreeMB()`；反复推流/停流后
  对比 `CmaAllocated` 和 `MemAvailable`，确认没有泄漏。

## 6. 推荐模式：小分辨率 RVE 统计 + 实时 OSD

这是“VI/小图给 RVE，统计结果实时显示到画面”的推荐做法，主视频保持原分辨率和
零拷贝绑定，只增加一个小图分析与一个 RGBA 叠加层：

- **采集**：新增小分辨率 VI 通道（例如 320×180/320×240，NV12，2 个 buffer），
  或对已有小图通道做明确仲裁/用 RGA/VPSS 降采样。不要在主 1080p 帧上跑 CPU
  统计，也不要把同一 VI 通道同时给两个 `GetChnFrame` 线程抢帧。
- **RVE**：取 Y 平面做 `RK_MPI_IVE_Hist`（输出 256 个 `U32`，仅 1 KiB），或做
  `Sobel`/`Thresh` 等得到小图特征；以 10–15 fps 运行即可。RVE 输出是小内存数据，
  复制到应用内快照后立即释放 VI 帧。
- **结果快照**：统计线程只保留最新结果（例如 32/64 个直方图桶 + 均值/阈值），
  用互斥锁或原子版本号发布；不要在 OSD 线程里重新计算大帧，也不要把整个 256-bin
  数组反复大范围拷贝。
- **OSD 显示**：复用 `face_detect.c + osd.c` 的“最新快照 + 分块 RGN tile”模式，
  OSD 线程约 20–25 fps 刷新；在 RGBA canvas 上画柱状图/亮度条/报警区域/数字。
  RV1106 大画布 RGN 不稳定：720p 用 4 个 `640×368` tile，1080p 用 4 个
  `960×544` tile（9 个 tile 会超过 layer 0..7/实际 region 限制导致整组 overlay
  不生效）；用单一线程更新所有 tile，避免多线程同时写同一 RGN。
- **避免分块撕裂**：RGN 多 region 更新不是跨 region 原子的。不要每 40ms 全量
  清空/更新所有 tile；应比较内容、只更新 dirty tile；先准备好所有 canvas，再
  连续 `UpdateCanvas` 提交；固定小面板（如直方图）用独立小 region，不要画在
  大 tile 里跟着全屏刷新。当前仓库已按此实现，1080p 静态测试框/直方图无撕裂。
- **帧率/预算**：统计 10–15 fps 足够界面可见；RVE `Hist` 对 320×180/640×360 开销
  很小，耗时主要花在取帧、互斥拷贝和 OSD 刷新上，需实测确认不拖慢主 VENC/UVC。

当前仓库已按上述模式实现并验证（`uvc/uvc_rve_stats.cpp` + `osd.c`）：
`rve_stats_enable` 默认 `on`；自动在 VI 通道 0..3 选择空闲通道输出 320×180 NV12，
RVE Hist 约 12 fps（单次约 0–5 ms），统计快照给 OSD 左上角画 32 桶直方图；
640×480/1280×720/1920×1080 MJPEG 主码流并发推流时叠加均可见，`pd_ref=0`、
无 RVE timeout。之前的 RVE Sobel 边缘模式仅用于实验，已不接入 UVC。

示意伪代码（复用现有 UVC 线程模型）：

```c
/* stats thread: 10~15 fps */
while (running) {
    RK_MPI_VI_GetChnFrame(pipe, stats_chn, &frame, 100);
    /* src is IVE_IMAGE_TYPE_U8C1: Y plane, stride = frame.u32VirWidth */
    RK_MPI_IVE_Hist(&handle, &src_img, &hist_mem, RK_TRUE);
    RK_MPI_IVE_Query(handle, &finish, RK_TRUE);
    pthread_mutex_lock(&stats_lock);
    copy_summary_locked(hist_mem.u64VirAddr);  /* 32/64 bins + mean */
    pthread_mutex_unlock(&stats_lock);
    RK_MPI_VI_ReleaseChnFrame(pipe, stats_chn, &frame);
    usleep(...); /* 10~15 fps */
}

/* OSD thread: 20~25 fps */
rve_stats_get_latest(&snap);
/* draw histogram bars/panel onto RGBA tiles with fill_rect_clipped() */
RK_MPI_RGN_UpdateCanvas(tile_handle);
```

说明：当前仓库已经验证了 RVE HIST 和 `face_detect -> snapshot -> OSD` 两条路径；
**“VI 统计通道 + RVE HIST + OSD 直方图”** 这一整组合现已接入
`uvc/uvc_rve_stats.cpp`，建议按上面的边界做 1080p 主码流并发压测；如果只需要
小图统计，不必为全帧创建 RVE 金字塔。
如果要显示动态“图像金字塔”光流，可考虑 RVE `LKOpticalFlowPyr` + 小图金字塔，但
先把分辨率降到 320×240 级别并验证 Pyramid 内存/耗时。

## 7. 其他推荐模式

### 7.1 AI 检测（RockIVA/RKNN）

- 输入 640×360 NV12，采样约 10 fps；模型/Runtime/驱动都放 `/oem/usr/share` 或
  `/usr/share`，启动前检查文件存在。
- 推理在独立线程调用 `ROCKIVA_PushFrame`，用回调/最新结果快照给 OSD；不要让
  `uvcProcessThread` 或 USB 线程等待模型完成。
- 模型与 NPU 驱动 version 要匹配；改模型时同时验证 `rknpu.ko`、`librknnmrt.so`、
  `RockIVA` 和 IQ 文件。
- 不要对 1080p 每帧都推理；可以降分辨率、抽帧、只对 ROI/报警区域推理。

### 7.2 边缘/轮廓/目标框

- 用 RVE Sobel/Canny/Thresh 在 **640×480 或更小** 的 Y 平面上处理；Canny/CCL
  等算子的输出多为 U8/binary，确认像素格式、栈内存和 `IVE_MEM_INFO_S` 大小后再接
  CPU 统计/画框。
- 需要把边缘结果重新编码成 NV12 时，CPU 只合并小图（或使用 RGA 做格式/合成），
  避免 1080p 逐像素循环。实验基准（RVE Sobel 加 CPU 合成，当前未接入 UVC）：
  640×480 约 6–10 ms/帧，720p 约 17–25 ms/帧，1080p 约 50–70 ms/帧，1080p
  瓶颈主要在 CPU 合成而不是 RVE。
- 如果目标只是“检测到大边缘/统计边缘密度”，对边缘结果计算少量统计量再叠加
  到主画面，通常比把整帧边缘视频送编码更省资源。

### 7.2.1 实时相机风格化效果（RVE + RGN overlay）

- 已落地 `uvc_rve_effect.cpp`：空闲 VI 通道取 Y 平面 -> RVE 算子链 -> CPU 调色板
  -> 不透明 RGBA RGN tile 覆盖 VENC 输出；主链路仍保持 ISP→VI→VPSS→VENC 零拷贝。
- 优化后 640×480 约 30fps（每帧约 5–9ms，其中 RVE 约 1.9–5.0ms、RGBA 渲染
  约 3.0–4.3ms，2 个 `640×368` tile）；1280×720 约 29.8fps/20.9ms（4 tile）；
  1920×1080 约 14fps/55.8ms（4 个 `960×544` tile）。开启效果时自动跳过 NN VI
  通道/RockIVA 人脸线程、face/stats OSD；关闭即恢复。
- 效果配方可复用：Canny+Dilate 描边、OrdStat 中值去噪、Filter 5×5 模糊/光晕、
  Add 混合、EqualizeHist 对比度增强；彩色只是 CPU 把最终 8bit 灰度按 256 项调色板
  映射为 RGBA。反色/海报化/提亮等纯灰度 LUT 直接合并进调色板，省掉全图 RVE Map
  pass；VI Y 平面直送 RVE，中间结果 MMZ 直写，无额外 CPU/DMA 拷贝。RVE DMA 只能
  copy/fill，不能做 8→32bit 调色板扩展，所以最后一步由 CPU 渲染是当前最优选。
- 彩色 RGN canvas 注意 `RK_FMT_RGBA8888` little-endian 字节序为 R,G,B,A
  （`uint32 = 0xFF000000 | (B<<16) | (G<<8) | R`），灰度 OSD 不暴露该问题。

### 7.3 1080p 画质/编码主链路

- 保持 `ISP/RKAIQ -> VI -> VPSS -> VENC` 内核绑定；不要把 YUV 取回用户态做滤镜后
  再送 VENC，除非你明确需要该效果并接受延迟/CPU。
- 优先使用 ISP IQ 参数处理画质和 3A；确认 `rkuvc.ini`/`isp.c` 的调整项确实下发到
  RKAIQ，不要只在应用里改参数但不生效。
- 编码参数（码率、QP/ROI、GOP、镜像/旋转）优先用 VENC 硬件属性；MJPEG/H264/H265
  都保持 `fps 30:30` 和合理的 GOP/buffer 数，避免突发大码流。
- 水印/框/统计面板用 RGN 叠加在 VENC 输出，避免为了显示 UI 重编码或整帧读写。

### 7.4 多尺度金字塔

- 如果只需要不同尺度做统计/检测：在 VI/VPSS/RGA 阶段生成小图，分别处理，
  比在 RVE 内为大图创建金字塔更省内存。
- 如果要做光流：先在小图上准备多级 U8C1 金字塔（`Pyramid_GetSize`/
  `Pyramid_Create`），再做 `LKOpticalFlowPyr`；这是待逐项验证的 RVE 路径，需
  检查 320×240 级别输入、stride 对齐和 Pyramid 输出缓冲大小。

## 8. 常见反模式与排坑

| 反模式 | 现象 | 正确做法 |
| --- | --- | --- |
| 1080p 整帧 CPU 逐像素循环/拷贝/滤镜 | CPU 占用打满、帧率掉到十几 fps、UVC 延迟增大 | 先降分辨率/ROI；用 RVE/NPU/ISP/RGA；只处理统计量或小图 |
| 绑定 VPSS->VENC 后又 `GetChnFrame` | 取帧超时、返回空/旧帧 | 绑定模式 `u32Depth=0`；用户态路径不要绑定下游，并设置 `u32Depth>=1` |
| 忘记 `ReleaseChnFrame`/`ReleaseStream`/释放 MB | CMA 逐渐耗尽、后续分配失败、推流卡顿 | 所有错误分支都释放；流停后对比 `CmaAllocated`/`MemAvailable` |
| 用 `u32Width` 当 stride 或把 S16 输出当 U8 | 图像扭曲、RVE 输出被截断、结果全是 0/花屏 | 使用 `u32VirWidth`/`au32Stride`；按 RVE 元素类型计算缓冲大小 |
| 忘记 cache flush | CPU 看到旧图/花屏；DMA 读取到旧数据 | 明确缓冲可缓存性；DMA/RVE/NPU 前后做 `MmzFlushCache` 或使用 uncacheable |
| 多个进程同时用相机/ISP | ISP 超时、`params stream on event timeout`、画面发暗 | 只保留一个 UVC 进程；用 `S99uvc`/`app.sh` 启停 |
| 循环 `kill -9`/频繁 STREAMON-OFF | DWC3 gadget 卡死、SPI NAND SFC 超时/UBIFS 只读 | 优雅 stop，先同步停 VI/VENC 再重置 ISP；避免强杀 |
| 直接用 RGN 大画布（1280×720）或 1080p 9 个 tile | overlay 不生效/花屏 | 720p 按 `640×368` 分块；1080p 用 2x2 `960×544`（4 tile），不要超过 layer 0..7/实际 region 限制（当前 `osd.c` 已实现） |
| 盲写 RVE/CRU 寄存器或启用 `/proc/rve/debug` 不恢复 | RVE timeout、板子状态异常 | 只在确认含义后操作；调试开关是 toggle，结束后确认全部 `DIS`；异常先重上电/重刷 |
| 把 API 存在当成已验证 | 某些算子/路径可能配置或版本不匹配 | 先在最小程序/小图验证，再接入主链路并更新文档 |
| 彩色 RGN overlay 按 `AARRGGBB` 填 `RK_FMT_RGBA8888` | 红蓝通道互换；灰度 OSD 不易发现 | 该路径 little-endian 字节序是 R,G,B,A：`uint32 = 0xFF000000 | (B<<16) | (G<<8) | R` |
| 高分辨率仍期待 30fps 实时风格化 | 720p/1080p 效果线程降到约 15/10fps，主码流仍 30fps 但效果画面卡 | 演示/实时优先 640×480；需要更高分辨率时按预算减算子或接受降帧 |

## 9. 验证与诊断清单

### 9.1 构建/部署

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all
./build.sh --board BoardConfig-pro-max-nand-uvc.mk firmware
BOARD_PASSWORD=luckfox ./project/scripts/debug/app.sh uvc_tiny status
```

不要用 `make -n clean` 做 dry-run（可能实际执行清理），不要随便清整个 `output/`。

### 9.2 板端健康检查

```bash
cat /proc/cmdline                       # 确认 rk_dma_heap_cma / rootfs 参数
grep -E '^(MemTotal|MemAvailable|CmaTotal|CmaAllocated|CmaFree):' /proc/meminfo
cat /proc/rve/driver_version
cat /proc/rve/scheduler_status           # pd_ref 应为 0；total_int_cnt 随任务递增
cat /proc/rve/debug                      # 调试结束后应全部 DIS
cat /proc/interrupts | grep -i rve
dmesg | grep -iE 'rve|rkisp|rknpu|mpp|timeout|error|fail'
cat /proc/rkisp-vir0 | grep -E 'AWBGAIN|CCM|LSC|GAMMA_OUT|BAY3D'
```

诊断原则：

- `dmesg` 中 `rve_job_wait timeout`、`soft reset timeout` 不能忽略；先看是否同时
  混用了绑定/用户取帧、缓存/stride 错误、RVE 调试状态或异常启动状态。
- 统计/推理线程应有明确帧率和丢帧策略；日志按 1–2 秒限频，避免大量打印拖慢
  单核 CPU 和 USB。
- 长时间运行/多次热切换后检查 `CmaAllocated` 是否持续增长、`pd_ref` 是否回到 0。

### 9.3 性能验收

1. 分辨率矩阵：640×480、1280×720、1920×1080（以及目标小分辨率统计图）。
2. 记录每段耗时：VI/VPSS/VENC 绑定链路、RVE 调用、CPU 后处理/合成、OSD 更新、
   USB 传输/主机帧率。
3. 至少连续 10 分钟推流，并重复 5–6 次 `S99uvc restart`/STREAMON-OFF，确认：
   - 目标帧率稳定，无持续掉帧；
   - `dmesg` 无 timeout/error；
   - `pd_ref = 0`；
   - `CmaAllocated`/`MemAvailable` 无单调泄漏；
   - UVC + CDC-NCM + ADB 同时可用，主机端无断流/重连异常。

### 9.4 已验证与待验证边界

当前本板已验证：

- ISP/RKAIQ + SC3336 摄像头链路，UVC MJPEG/H264/H265 到 1080p30；
- VI→VPSS→VENC 硬件绑定零拷贝；
- RockIVA 640×360 人脸检测 + 分块 RGN OSD；
- RVE HIST、Sobel、STCandiCorner、STCorner、NCC；以及 `project/app/rve_demo`
  （320×180）验证的 DMA/Filter/Thresh/Dilate/Erode/Map/OrdStat/LBP/Integral/
  EqualizeHist/CSC/Canny/MagAndAng/SAD/Logic/Add/Sub/8BitTo8Bit/CCL 共 25 项；
  注意 `OrdStatFilter` raw `enMode` 在本板实测为 `0=min,1=median,2=max`（与头文件
  枚举命名不一致），CSC `U8C3_PACKAGE` 需显式设置 plane2/plane3 指针；
- VI 小分辨率统计通道 + RVE HIST + OSD 直方图叠加（320×180、约 12 fps，640/720/1080p 主码流并发已验证）；
- 实时相机 RVE 效果 `rve_effect`（sketch/neon/comic/thermal/dream/cycle）：优化后 640×480 约 30fps、单帧约 5–9ms（RVE 约 1.9–5.0 + render 约 3.0–4.3ms）；1280×720 约 29.8fps/20.9ms；1920×1080 约 14fps/55.8ms；输入零拷贝、LUT 合并进调色板，开启时自动关闭 NN/人脸与 face/stats OSD，`pd_ref=0`、无 RVE timeout/error；
- 旧 RVE Sobel+CPU 合成实验基准（未接入 UVC）：640×480 约 6–10 ms/帧，1280×720 约
  17–25 ms/帧，1920×1080 约 50–70 ms/帧（瓶颈在 CPU 合成）。

API/驱动存在但**尚未在本板逐项验证**：RVE GMM/GMM2、MatchBgModel/UpdateBgModel、
LK 光流/Pyramid、NormGrad、16BitTo8Bit、DMA 间隔拷贝等，RGA 在本 UVC 链路中的具体
集成，以及自定义 RKNN 模型。使用前按本文建议先做小规模单算子/单通道验证，再接入
UVC 主链路并补充实测文档。


## 10. 各加速单元编程要点详解

> **怎么用这一节**：前面 §1–§9 讲“怎么选、怎么串、怎么排错”；这一节按单元列出
> **源码入口、API 调用顺序、关键结构体/参数、常见坑和当前验证状态**，方便改代码时
> 直接对照。示例均来自当前仓库的 `project/solutions/uvc/app` 与 `project/app/rve_demo`；
> 其他板型/内核版本复用前先按 §10.11 做最小验证。

### 10.1 所有单元共用的编程模型

#### 10.1.1 初始化与释放顺序

当前 UVC 应用（`uvc/uvc_process.cpp`）的典型生命周期：

```text
启动：RK_MPI_SYS_Init
  └─ camera_control_init() / RKAIQ（rk_isp_init）
  └─ VI 配置/使能（uvc_vi_config -> uvc_vi_start）
  └─ VPSS 配置/使能（uvc_vpss_config -> uvc_vpss_start）
  └─ VENC 配置/启动（uvc_venc_config -> uvc_venc_start）
  └─ RK_MPI_SYS_Bind(VI->VPSS, VPSS->VENC)
  └─ 业务线程：uvcProcessThread / faceDetect / osd / rve_stats / rve_effect
运行：UVC STREAMON <-> STREAMOFF、UVC 控制、统计/效果/RGN 更新
停止：置停止标志并 join 线程
  └─ 停 RVE effect/stats、停 face_detect、停 OSD（detach/destroy RGN）
  └─ 解绑 VPSS->VENC、VI->VPSS
  └─ StopRecvFrame / ResetChn / DestroyChn（VENC）
  └─ StopGrp / DisableChn / DestroyGrp（VPSS）
  └─ DisableChn / DisableDev（VI）
  └─ camera_control_stop()：先停 VI/VENC，再 deinit+init 3A/ISP
  └─ RK_MPI_SYS_Exit()
```

规则：

1. **先获取资源，再绑定/启动下游**；错误路径逆序释放，绝不能只释放一半。
2. **`RK_MPI_SYS_Bind` 的两个通道不要同时被用户态 `GetChnFrame` 抢帧**。绑定链路把
   上游输出直接送给下游，下游通道 `u32Depth` 设为 0；需要用户态取帧时不要绑定。
3. 每个 `*_GetChnFrame`/`RK_MPI_VENC_GetStream` 必须有配对的 `ReleaseChnFrame`/
   `ReleaseStream`；播放 `RK_MPI_VENC_SendFrame` 模式还要按 sample 约定持有/释放输入 MB。
4. `RK_MPI_SYS_Bind`/`UnBind`、`GetChnFrame`/`GetStream`、`RK_MPI_IVE_*` 等返回值统一按
   `RK_SUCCESS == 0` 判断；**librga 的 `IM_STATUS_SUCCESS` 是 `1` 不是 0**，见 §10.6。
5. 所有日志/错误码建议带通道号、分辨率、`addr/len/PTS` 和调用阶段；单核 A7 上不要把
   每帧耗时日志直接刷到串口/控制台，按秒或每 100 帧限频（见 `uvc_rve_effect.cpp`）。

#### 10.1.2 缓冲区、stride、字节序速查

| 对象/接口 | 常用类型/字段 | stride 单位/对齐 | 归属与释放 |
| --- | --- | --- | --- |
| MPP 帧 `VIDEO_FRAME_INFO_S` | `stVFrame.pMbBlk`、`u32Width/Height`、`u32VirWidth/VirHeight`、`enPixelFormat`、`u64PTS` | `u32VirWidth` 是行宽（像素），可能大于可见宽度；NV12 UV 平面偏移按 MPP 实际布局，不要用 `width*height` 硬算，FBC 帧不能当普通 NV12 | `GetChnFrame`/`GetStream` 获得；必须配对 `Release*`；送编码/跨模块前确认引用计数 |
| RVE `IVE_IMAGE_S` | `au64PhyAddr[0]`、`au64VirAddr[0]`、`au32Stride[0]`、`enType` | `au32Stride[0]` 是**元素个数**（U8C1=字节/行，U16C1=U16元素/行），通常按 16 对齐；Canny 要求 64 像素对齐 | 用户 `RK_MPI_MMZ_Alloc` 或借用 VI/MB 帧地址；输出缓冲按 `stride*height*sizeof(type)` 分配 |
| RVE `IVE_MEM_INFO_S`/`IVE_DATA_S` | `u64PhyAddr/u64VirAddr/u32Size`；`u32Stride/u32Width/u32Height` | 暂存区/表/LUT 按 API 要求，常见 `256*4`、`w*h*6` | 随任务释放；不要用栈/普通 malloc 地址交给硬件 |
| RGN canvas `RGN_CANVAS_INFO_S` | `u64VirAddr`、`u32VirWidth`、`u32VirHeight`、`enPixelFmt` | 当前 `RK_FMT_RGBA8888` 按 `uint32_t` 像素计，行步长用 `u32VirWidth`（不是字节数） | `RK_MPI_RGN_GetCanvasInfo` 映射；写完 `RK_MPI_RGN_UpdateCanvas`；region 最后 detach/destroy |
| RGA `rga_buffer_t` | `width/height/wstride/hstride/format` | 宽高与 stride 分开设置；图像/DMA 缓冲应支持物理/DMA 访问或正确 import；格式常量来自 `im2d_type.h` | `importbuffer_*` 配 `releasebuffer_handle`，`wrapbuffer_*` 轻量包装；同步/异步 fence 要等到完成 |
| NPU/RockIVA | `RockIvaImage.info`（width/height/format）、`dataFd` 或地址 | 当前模型输入 640×360 NV12，要求偶数对齐；具体格式/stride 由 `RockIvaInitParam.imageInfo` 决定 | frame 的 fd/MB 生命周期要覆盖异步推理，必须等 release callback 后再释放/归还 |
| 音频/普通 DMA | ALSA hw params、MMZ/MB、dma-buf | 按 ALSA period/buffer/sample format；MMZ 对齐按硬件要求 | RT 线程、ALSA `snd_pcm_*` 成对；DMA-BUF 用 `DMA_BUF_IOCTL_SYNC` 或 `RK_MPI_SYS_MmzFlushCache` |

**cache 同步口诀（当前板端实测必需）**：

```c
/* CPU 写 -> 设备读之前：把脏缓存刷到内存 */
RK_MPI_SYS_MmzFlushCache(blk, RK_FALSE);

/* 设备写 -> CPU 读之前：丢弃 CPU 可能持有的旧 cache 行 */
RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE);
```

即使 `RK_MPI_MMZ_Alloc(..., RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE)`
在当前用户态库/内核映射下也不能省略；漏掉常见表现是“只更新前几行，后面全 0/
花屏/旧帧”。具体排查见 §17 与 `docs/topics/ive-rve.md` §3.6。

### 10.2 ISP / RKAIQ（画质、3A、曝光/增益、HDR 边界）

**代码入口**

- `project/solutions/uvc/app/uvc_app/isp/isp.c/.h`：RKAIQ 初始化、3A 运行、各类
  `rk_isp_*` 调整接口；
- `uvc/camera_control.c`：`camera_control_init/start/stop/deinit`，`STREAMOFF`
  重置 3A/ISP 的真正入口；
- `uvc/camera_pu_control.c`：UVC Processing Unit 控制映射；
- `param/param.c` + `rkuvc.ini`：参数读取；IQ 目录 `/oem/usr/share/iqfiles/`。

**推荐流程（伪代码）**

```c
/* app 启动：加载 RKAIQ 与 IQ 文件 */
camera_control_init();                 /* 内部 rk_isp_init(0, iq_dir) */
rk_isp_set_frame_rate(0, 30);          /* 30fps 源；值来自 isp.0.adjustment:fps */

/* UVC 协商分辨率并启动 VI 前 */
camera_control_start(id, width, height, fps, fcc, eptz);

/* 需要运行期调整时调用封装接口（内部走 rk_aiq_user_api2_*） */
rk_isp_set_contrast(0, 50);
rk_isp_set_exposure_time(0, "1/30");   /* 字符串秒值，注意最大值受 VTS 限制 */
rk_isp_set_blc_region(0, "open");      /* 参数格式按 isp.c */

/* STREAMOFF：必须已经同步停 VI/VENC，再重置 3A/ISP */
camera_control_stop(id);               /* rk_isp_deinit + rk_isp_init */
```

**编程要点**

1. **3A/ISP 与 VI 的先后顺序**：`camera_control_stop()` 会同时 `rk_isp_deinit` 和
   `rk_isp_init`；必须在 VI/VENC 停干净后同步执行，否则下次 STREAMON 会看到
   `waiting on params stream on event timeout`、`GAMMA_OUT/CCM/LSC/AWBGAIN/BAY3D`
   变 OFF、画面发暗/噪点大。当前 UVC 代码专门保留了这个重置，不要为“省时”删掉。
2. **IQ JSON 必须匹配 sensor 名和模式**：`rk_aiq_uapi2_sysctl_preInit_scene` 会按
   `aiq_static_info.sensor_info.sensor_name` 找配置；当前 SC3336 使用
   `sc3336_CMK-OT2119-PC1_30IRC-F16.json`。换 sensor/切换 HDR 时同步换驱动、IQ
   文件、`/oem/usr/share/iqfiles` 实际文件名并在板端核对日志。
3. **`rkuvc.ini` 不等于全部已下发**：`isp.c` 暴露的 contrast/brightness/saturation/
   hue/sharpness、2D/3D 降噪、dehaze、gray_scale、distortion/ldch、白平衡、曝光/
   增益、镜像/翻转等很多接口目前只完成部分 UVC PU 映射；改 `rkuvc.ini` 后要确认
   是否真的调用 `rk_isp_set_*`，不要只看配置文件。
4. **曝光/增益参数单位与范围**：曝光时间是秒值字符串（`1/30`、`1/100` 等），30fps
   下不能超过一帧；`rkuvc.ini` 模板里的 `1/6` 只是遗留示例。当前板端手动曝光/固定
   ISO 尚未暴露完整 UVC 控制，新增控制时先查 `VTS` 上限并做回读。
5. **HDR/WDR 能力边界**：RV1106 ISP 支持 2F HDR，但当前 SC3336 线性 sensor 模式和
   IQ 文件未启用 DOL/Staggered；要在 `sample_common_isp_init` 指定
   `RK_AIQ_WORKING_MODE_*` 前确认 sensor 驱动与 IQ 都支持，否则先做普通模式。
6. **只有一个进程拥有 camera/ISP**：重复启动 `rk_mpi_uvc` 或另一进程打开 camera
   device 会导致 ISP 超时/设备忙；用 `S99uvc`/`app.sh` 启停。

**本仓验证**：SC3336 + RKAIQ 非 RT `5.10.160`，640×480/1280×720/1920×1080 MJPEG/
H264/H265 30fps；连续启停 6 次后 ISP 模块保持 ON、画面正常（详见
[uvc-app.md](../topics/uvc-app.md) 与 [camera-isp-mpp.md](../topics/camera-isp-mpp.md)）。

### 10.3 VI（采集、分通道、绑定/取帧）

**代码入口**：`uvc/uvc_mpi_vi.cpp/.h`、`uvc/uvc_mpi_config.c/.h`、
`uvc_mpi_cfg.conf` 的 `vi_cfg.uvc`/`vi_cfg.nn`。

当前板级分工（`RV1106`，`pipe0`）：

| 通道 | 用途 | 输出 | `u32Depth` | 消费者 |
| --- | --- | --- | --- | --- |
| VI chn 0 | 统计 / 实时效果 | 统计 320×180 NV12（默认）；效果按 UVC 分辨率（推荐 640×480） | 1 | `uvc_rve_stats.cpp` 或 `uvc_rve_effect.cpp` |
| VI chn 1 | UVC 主画面 | 协商分辨率 NV12 | 0（绑定 VPSS） | `VPSS -> VENC` |
| VI chn 2 | NN/RockIVA | 640×360 NV12，`buf_cnt=2` | 1 | `face_detect.c` |
| VI chn 3 | MPDS/其他 | 实测 `RK_MPI_VI_EnableChn(0,3)` 失败 | 不分配 | 不要默认依赖 |

**推荐调用流程**

```c
/* 1. 配置设备 */
RK_MPI_VI_GetDevAttr(dev, &devAttr);
if (ret == RK_ERR_VI_NOT_CONFIG)
    RK_MPI_VI_SetDevAttr(dev, &devAttr);
if (RK_MPI_VI_GetDevIsEnable(dev) != RK_SUCCESS) {
    RK_MPI_VI_EnableDev(dev);
    VI_DEV_BIND_PIPE_S bind = { .u32Num = 1, .PipeId = { pipe } };
    RK_MPI_VI_SetDevBindPipe(dev, &bind);
}

/* 2. 每个通道独立配置、使能 */
RK_MPI_VI_SetChnAttr(pipe, chn, &chnAttr);
RK_MPI_VI_EnableChn(pipe, chn);

/* 3. 用户态通道取帧 -> 用 -> 放；绑定通道不用 Get */
RK_MPI_VI_GetChnFrame(pipe, chn, &frame, 100);
/* frame.stVFrame.pMbBlk / u32VirWidth / u64PTS / enPixelFormat */
RK_MPI_VI_ReleaseChnFrame(pipe, chn, &frame);

/* 4. 停止 */
RK_MPI_VI_DisableChn(pipe, chn);
RK_MPI_VI_DisableDev(dev);
```

**关键字段与编程要点**

- `VI_CHN_ATTR_S.stSize` 是输出尺寸；`enPixelFormat` 当前主链路用
  `RK_FMT_YUV420SP`；`enCompressMode=NONE`（FBC 帧不能直接握手为普通 NV12）；
  `stIspOpt.bNoUseLibV4L2=RK_FALSE`；`stIspOpt.u32BufCount` 控制通道内部 buffer；
  `stIspOpt.enMemoryType=VI_V4L2_MEMORY_TYPE_DMABUF` 当前 UVC/统计通道使用。
- `u32Depth`：**绑定给下游时必须 0**；用户态取帧时 `>=1`，建议 1–3。当前统计/效果
  通道 `u32Depth=1, u32BufCount=2` 足够；主链路上游使用 `VPSS` 绑定所以 vi cfg
  里写的 `buf_cnt=1` 是下游总 buffer 预算的一部分，不要随意加大。
- **一通道一个消费者**：同一个 VI 通道不能同时被绑定下游和 `GetChnFrame`；需要多路
  消费者就多开 VI 通道/VPS 输出，或用明确的输出分发/仲裁。统计/效果模块通过
  `choose_free_chn()` 自动避开 UVC(1)/NN(2) 使用通道 0。
- `VIDEO_FRAME_INFO_S` 里 **`u32Width/Height` 是可见尺寸，`u32VirWidth/VirHeight`
  是缓冲行宽/高**；所有 RVE/RGA/CPU 读写都应按 `u32VirWidth` 取 stride，不要用
  `u32Width` 当行步长（除非宽度恰好对齐且不是 FBC）。
- 取帧后可直接把 Y 平面物理/虚拟地址交给 RVE（`uvc_rve_stats.cpp` /
  `uvc_rve_effect.cpp`），无需 CPU 拷贝；交给 CPU/RVE 读取前按 §10.1.2 做 cache
  同步；RVE 只用 Y 平面时用 `au64PhyAddr[0]/au64VirAddr[0]` 和 frame stride。
- 任一错误分支、超时分支、线程退出分支都要 `ReleaseChnFrame`，否则 buffer 泄漏会
  导致后续取帧超时。停止时先 join 消费线程，再 `DisableChn`。

**已验证**：ch0 统计 320×180 / 效果 640×480~1920×1080、ch1 UVC 主链路、
ch2 RockIVA 640×360，均能与 UVC 并发；ch3 MPDS 当前失败已记录。

### 10.4 VPSS（缩放、裁剪、帧率转换、绑定到 VENC）

**代码入口**：`uvc/uvc_mpi_vpss.cpp/.h`、`uvc_mpi_cfg.conf` 的 `vpss_cfg.uvc`。

**推荐调用流程**

```c
/* 创建组 + 配置通道 */
RK_MPI_VPSS_CreateGrp(grp, &grpAttr);              /* maxW/H, 输出格式, 帧率 */
RK_MPI_VPSS_SetChnAttr(grp, chn, &chnAttr);        /* 输出宽高, 格式, u32Depth */
RK_MPI_VPSS_SetChnCrop(grp, chn, &cropInfo);       /* 需要裁剪时 */
RK_MPI_VPSS_EnableChn(grp, chn);
RK_MPI_VPSS_StartGrp(grp);
RK_MPI_SYS_Bind(&vi_chn, &vpss_chn);               /* 主链路绑定，chnAttr.u32Depth=0 */
RK_MPI_SYS_Bind(&vpss_chn, &venc_chn);

/* 用户态取帧模式（不要绑定下游） */
RK_MPI_VPSS_GetChnFrame(grp, chn, &frame, 100);
RK_MPI_VPSS_ReleaseChnFrame(grp, chn, &frame);

/* 停止：先解绑，再 StopGrp/DisableChn/DestroyGrp */
RK_MPI_SYS_UnBind(&vpss_chn, &venc_chn);
RK_MPI_SYS_UnBind(&vi_chn, &vpss_chn);
RK_MPI_VPSS_StopGrp(grp);
RK_MPI_VPSS_DisableChn(grp, chn);
RK_MPI_VPSS_DestroyGrp(grp);
```

**编程要点**

- 当前 UVC 主链路配置：`vpss_cfg.uvc` group 0 / chn 0，输出协商分辨率
  `v4l2 fcc` 对应 `NV12`；VENC 模式 `u32Depth=0` 绑定到 VENC，MJPEG/H264/H265 都是
  ISP→VI→VPSS→VENC 全硬件绑定，零 CPU YUV 拷贝。
- **`u32Depth=0` 是绑定下游的硬要求**；`u32Decode` 不要误以为 VPSS 还会缓存给你取。
  用户态 `GetChnFrame` 必须把 `u32Depth` 设 >=1（建议 1–3）且不要同时绑定下游，
  否则表现为 `GetChnFrame` 超时/返回空帧/花屏旧帧。
- `VPSS_CHN_ATTR_S.enChnMode=VPSS_CHN_MODE_USER`、`u32Width/u32Height` 是最终输出；
  `enPixelFormat=NV12` 与 VENC 输入格式对齐；`enCompressMode=NONE`。主链路缩放/
  裁剪优先在 VPSS 完成，避免为了缩放再引入 RGA/CPU 整帧拷贝。
- crop 坐标 `VPSS_CROP_INFO_S` 当前按 `VPSS_CROP_ABS_COOR` 绝对像素传入
  （`uvc_vpss_config_crop`）；改分辨率/裁剪时检查 crop 是否越界；UVC 配置里
  `crop` 与输出尺寸不一致会由驱动裁/缩，先小图验证。
- 停止顺序与启动严格逆序；`stopProcess` 先 `unBindViVpss`/`unBindVpssVenc`，再
  `stopVenc`/`stopVpss`/`stopVi`。不要先 `DestroyGrp` 再解绑。
- 主链路 `buf_cnt=1` 是当前低延迟调优结果；增大可减少偶发卡顿但增加延迟和 CMA，
  改后要测 `CmaAllocated` 和端到端延迟。

**已验证**：UVC `VI->VPSS->VENC` 绑定，480p/720p/1080p MJPEG/H264/H265 30fps；
默认配置满足低延迟；VPSS 在本仓库不承担 AI/RVE 消费（NN 走 VI 直取）。

### 10.5 MPP / VENC（编码、码流、生命周期）

**代码入口**：`uvc/uvc_mpi_venc.cpp/.h`、`uvc/uvc_process.cpp` 的
`uvc_out_venc_process()`/`dequeue_uvc_buf()`、`uvc_mpi_cfg.conf` 的 `venc_cfg`。

**推荐调用流程**

```c
/* 1. 创建通道并配置属性：MJPEG / H264 / H265 */
RK_MPI_VENC_CreateChn(chn, &vencAttr);             /* 含 enType, pixelFormat, W/H, bufSize */
RK_MPI_VENC_SetChnAttr(chn, &vencAttr);            /* 修改参数时 */
RK_MPI_VENC_SetRcParam(chn, &rcParam);             /* 码率/QP/GOP/ROI */
RK_MPI_VENC_StartRecvFrame(chn, &recvParam);       /* s32RecvPicNum=-1 */

/* 2a. 绑定模式：VI/VPSS 直接送入，不需要 SendFrame */
RK_MPI_SYS_Bind(&vpss_chn, &venc_chn);

/* 2b. 用户态送帧模式：自行分配/保持 VIDEO_FRAME_INFO_S 的 MB，SendFrame 后按约定释放 */
RK_MPI_VENC_SendFrame(chn, &frame, timeout);

/* 3. 取压缩码流 */
RK_MPI_VENC_GetStream(chn, &stream, 33);           /* VENC_STREAM_S *stream */
/* stream.pstPack->pMbBlk / u32Len / u32Offset / u64PTS / u32Seq */
RK_MPI_VENC_ReleaseStream(chn, &stream);

/* 4. 停止 */
RK_MPI_VENC_StopRecvFrame(chn);
RK_MPI_VENC_ResetChn(chn);
RK_MPI_VENC_DestroyChn(chn);
```

**关键字段与编程要点**

- `VENC_CHN_ATTR_S.stVencAttr`：`enType` 用 `RK_VIDEO_ID_MJPEG/AVC/HEVC`，
  `enPixelFormat=RK_FMT_YUV420SP`，`u32PicWidth/u32PicHeight` 与
  `u32VirWidth/u32VirHeight` 对齐，`u32BufSize` 当前 `W*H*2`，
  `u32StreamBufCnt` 当前 1；`stRcAttr` 设置码率模式（CBR/VBR/AVBR/FIXQP）、
  码率、fps（当前 `30:30`）、GOP/QP；`stGopAttr` / `stVencAttr.enMirror` /
  `RK_MPI_VENC_SetChnRotation` 控制 GOP/镜像/旋转。
- 当前 UVC 配置：MJPEG/H264/H265 暴露 640×480/1280×720/1920×1080@30fps，
  VENC `buf_cnt=1` 降低在途帧；GOP/码率/QP 在 `venc_cfg` 中按分辨率差异化配置
  （见 `uvc_mpi_cfg.conf`）。
- **YUV 路径零拷贝**：主链路 `VPSS -> VENC` 绑定，VENC 从图像 buffer MB 读取；
  `RK_MPI_VENC_GetStream` 返回的是 **压缩码流 MB**，不是 YUV 帧。不要把大 YUV 帧
  再 `memcpy` 到用户态再 `SendFrame`，除非确实需要用户态处理并且接受延迟/copy。
- `VENC_STREAM_S` 中 `pstPack` 可能是多包（尤其 H264/H265），访问前判空；
  `u32Offset/u32Len` 决定码流切片；`GetStream` 后必须 `ReleaseStream`，否则码流
  缓冲耗尽；UVC gadget 队列释放回调最终归还 MB。
- 需要 `RK_MPI_VENC_SetRoiAttr`/QpMap 时按分辨率/坐标对齐配置；ROI 是编码画质
  优化，不是图像滤镜；需要改变像素内容用 ISP/RVE/RGA/RGN。
- 停止前先 `StopRecvFrame` 再 `ResetChn`/`DestroyChn`；VENC 清理如需等待在途 MB
  释放，参考示例调用 `RK_MPI_SYS_WaitFreeMB()`（当前 UVC 路径通过 UVC buffer 回调
  归还，不要重复释放）。

**已验证**：480p/720p/1080p MJPEG/H264/H265 30fps 稳定编码与 UVC 出流；H264 1080p
热重启/异常停止后 USB/ADB 恢复验证见 troubleshooting 第 15 节。

### 10.5.1 VENC 的另一种消费方式：本地 WebRTC tap

`project/solutions/uvc/app/uvc_app/uvc/uvc_share.cpp` 给出在运行中的 UVC 应用内
并发消费 VENC 的示例：UVC 主码流使用 VI ch1 -> VPSS grp0 -> VENC ch0，WebRTC
共享码流使用独立 VI ch0 直连 VENC ch1（`RK_MPI_SYS_Bind` 零拷贝链路），
`rk_mpi_uvc` 启动时即创建 `webrtc share` 线程监听 Unix socket。编码线程用
`RK_MPI_VENC_GetStream` 取 `VENC_STREAM_S`/`VENC_PACK_S`，读取前对每个 pack 的
`pMbBlk` 调用 `RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE)`，再对
`RK_MPI_MB_Handle2VirAddr` 返回的基址直接 `memcpy`（此路径 `u32Offset` 不是 CPU
读取偏移），最后 `RK_MPI_VENC_ReleaseStream`；输出 Baseline H.264、支持通过控制
socket 动态改分辨率/码率，经 Unix socket 交给 Go/Pion `rk_webrtc` 打包 RTP。

资源边界：RV1106 VI 实际只有 ch0/1/2 可用（头文件写 6，但 `EnableChn` 3 及以上
失败）；ch1=UVC、ch2=NN 人脸、ch0=WebRTC 共享码流，因此 WebRTC 活跃时 UVC 的 RVE
统计/风格化线程会跳过。VENC 每路输出只能绑定一种下游消费者；UVC STREAMOFF 时若
共享码流活跃，不能禁用整个 VI device 或同时销毁通道。配置变更时只改码率应原地
`RK_MPI_VENC_SetChnAttr`；必须停/启最后一个 VI 通道时，要在其后复位 ISP/3A
（`camera_control_stop/start`），否则 AWB/CCM/LSC 会掉到 OFF 导致画面发黄。完整部署/实测见
[WebRTC 浏览器实时摄像头](../topics/webrtc-camera.md)。

### 10.6 RGA（2D 缩放/裁剪/格式转换/合成）

**代码/库入口**：`media/rga/release_rga_rv1106_arm-rockchip830-linux-uclibcgnueabihf/include/rga/im2d.h`
及 `librga`；内核 `rga3.ko`（由模块加载脚本按顺序加载）。示例：
`media/rga/.../rga_samples/{resize_demo,copy_demo,cvtcolor_demo,fill_demo,transform_demo,im2d_api_demo}`。
当前 UVC solution 主链路**未使用** RGA，但库/驱动已在固件中。

**典型调用（im2d 单次接口）**

```c
#include <rga/im2d.h>
#include <rga/im2d_buffer.h>

/* 1. 导入/包装 DMA/MMZ 缓冲（零拷贝的关键） */
rga_buffer_t src = wrapbuffer_handle(src_blk_handle, src_w, src_h,
                                     src_fmt, src_stride_w, src_stride_h);
rga_buffer_t dst = wrapbuffer_handle(dst_blk_handle, dst_w, dst_h,
                                     dst_fmt, dst_stride_w, dst_stride_h);

/* 2. 单次操作；同步模式等结果，异步模式保留 fence/task 并在完成后释放 buffer */
/* 默认 fx=fy=0、INTER_LINEAR、sync=1；也可显式传第 3~6 个参数 */
IM_STATUS st = imresize(src, dst);
if (st != IM_STATUS_SUCCESS)
    LOG_ERROR("rga imresize failed: %s (%d)\n", imStrError(st), st);

/* 3. 如果使用 importbuffer_* 导入的 handle，不再使用时 releasebuffer_handle(handle) */
```

常用 API：`imresize`、`imcrop`、`imcvtcolor`、`imrotate`、`imflip`、`imtranslate`、
`imfill`、`imrectangle`、`imblend`、`imcomposite`、`imosaic`、`imosd`、`improcess`
（具体参数/格式枚举以本板 `im2d*.h` 为准）。

**编程要点**

- **成功返回值是 `IM_STATUS_SUCCESS == 1`**，失败为 0 或负值；不要写 `if (ret)` 判定
  成功。打印 `imStrError(ret)`。
- 输入/输出 buffer 优先使用可被 DMA 访问的 MB/MMZ/dma-buf；`wrapbuffer_*` 要正确传入
  `width/height/wstride/hstride/format`。`width` 与 `wstride` 不同、格式/stride
  不匹配是 `IM_STATUS_INVALID_PARAM`/花屏的主要原因；`nv12` 的 UV 平面地址/stride
  要按 RGA 该格式要求传入，不要只给 Y 地址就期望全彩转换。
- 异步/任务接口要注意 fence 和 buffer 生命周期：在 RGA 完成前不要 `RK_MPI_MMZ_Free`/
  释放 MB；需要和 VENC/VPSS 共享帧时处理引用计数。简单场景先用同步接口验证，再到
  主链路做异步流水。
- RGA 强项是固定功能 2D：缩放/裁剪/旋转/镜像/格式转换/alpha 合成/矩形填充；**不是**
  通用卷积/风格化滤镜，也没有 RVE 的 256 项任意 LUT 艺术滤镜能力；复杂算法用
  RVE（小图）+ CPU 后处理或 NPU 模型。
- 与 VPSS 职责重叠：主 UVC 链路缩放/裁剪已由 VPSS 在绑定链路完成，不要为了 RGA
  再增加一次整帧拷贝。RGA 更适合旁路：例如取小图做格式转换/旋转/合成，或把
  RVE 输出的灰度小图转成 RGB/叠加层；先算清楚“减少的 CPU/带宽”是否大于新增
  RGA 任务/UYV 拷贝成本。
- 当前未把 RGA 接入 UVC 主链路；要接入先在独立 app 或关 UVC 的测试中验证
  `rga3.ko`、格式、stride、HDMI?/显示分辨率和错误日志；并发 UVC 时再测 VENC/UVC
  帧率和 `CmaAllocated`。

### 10.7 RVE / RKIVE（直方图、边缘、形态学、统计与风格化）

**代码入口**

- SDK：`media/ive/ive/include/rk_mpi_ive.h`、`rk_ive.h`、`rk_comm_ive.h`；
  `librve.so` + `librockit.so`；`rve.ko`；示例 `media/ive/ive/sample/`。
- 本仓：
  - `project/solutions/uvc/app/uvc_app/uvc/uvc_rve_stats.cpp`：VI 小通道 ->
    RVE Hist -> 32 桶快照；
  - `project/solutions/uvc/app/uvc_app/uvc/uvc_rve_effect.cpp`：VI Y 平面 ->
    多算子风格化 -> CPU 调色板 -> RGN overlay；
  - `project/app/rve_demo/`：独立 25 项算子 smoke test（DMA/Filter/Thresh/
    Morph/Map/LBP/Integral/EqualizeHist/CSC/Canny/MagAndAng/SAD/Logic/Add/Sub/
    8BitTo8Bit/NCC/CCL 等）；
  - 实测与细节：[ive-rve.md](../topics/ive-rve.md) §3.6–3.7。

**最小 RVE 调用骨架**

```c
RK_MPI_IVE_Init();                     /* 进程级初始化一次（或按模块/流启停配对） */

/* 准备输入/输出描述符：enType=U8C1 等，stride 单位是元素；按 16 对齐 */
IVE_IMAGE_S src = {0}, dst = {0};
src.enType = IVE_IMAGE_TYPE_U8C1;
src.u32Width = width; src.u32Height = height;
src.au32Stride[0] = stride;             /* >= width, 通常 16/64 对齐 */
src.au64PhyAddr[0] = phy; src.au64VirAddr[0] = vir;
/* dst 同理，用 RK_MPI_MMZ_Alloc 分配；大小 = stride * height * sizeof(type) */

IVE_HANDLE h = 0;
RK_S32 ret = RK_MPI_IVE_Hist(&h, &src, &hist_mem, RK_TRUE);
if (ret == RK_SUCCESS) {
    bool finish = false;
    do {
        ret = RK_MPI_IVE_Query(h, &finish, true);
    } while (ret == ERR_IVE_QUERY_TIMEOUT);
    if (ret == RK_SUCCESS && finish) {
        /* 读取输出：设备写 -> CPU 读前先 invalidate 对应 MMZ */
        RK_MPI_SYS_MmzFlushCache(out_blk, RK_TRUE);
        /* consume output; copy to small snapshot before releasing input */
    }
}
RK_MPI_IVE_Deinit();
```

**算子/格式/内存要点**

- `IVE_IMAGE_S` 常用类型：`U8C1`（Y 平面、灰度）、`S8C1`、`U16C1/S16C1`
  （MagAndAng 幅值等）、`U32C1`（Integral SUM）、`U64C1`（Integral 合并）、
  `YUV420SP`/`U8C3_PACKAGE`（CSC 输入/输出）；多数统计/二值算子只支持 `U8C1`。
- `IVE_MEM_INFO_S` 是独立暂存/输出内存：`Hist` 输出 256×`U32`；`Integral` 必须提供
  `ctrl.stMem` 至少 `w*h*6` 字节；`EqualizeHist` 的 `u32HistMem` 256×`U32` 是工作区
  （不应依赖它回写直方图）；`Canny` 的 `ctrl.stMem` 至少 `w*h`，输入 stride 需
  64 像素对齐；`MagAndAng` `stMem` 为 `w*h*4` 字节。
- **数据复用**：按分辨率/模式预分配输入输出和中间 MMZ 缓冲，循环内不要每帧
  malloc/MMZ；输入来自 VI 帧时可直接用 `RK_MPI_MB_Handle2PhysAddr(blk)` 作为
  `au64PhyAddr[0]`，RVE 只读 Y 平面，避免 CPU 拷贝。中间结果由 RVE 直写 MMZ，
  最后一步再由 CPU 写回 canvas/调色板。
- **CPU/RVE cache**：§10.1.2 的 `RK_FALSE` clean / `RK_TRUE` invalidate 必须成对做；
  否则会出现半张图旧 0 的假失败。RVE 输出缓冲用
  `RK_MPI_MMZ_Alloc(..., RK_MMZ_ALLOC_TYPE_CMA | RK_MMZ_ALLOC_UNCACHEABLE)`。
- **DMA 的限制**：`RK_MPI_IVE_DMA` 支持 direct copy / interval copy / set-3byte /
  set-8byte（8 字节值按 little-endian 写入）；只能做等宽/固定模式复制或填充，不能做
  `8bit -> RGBA32` 的调色板扩展。输入/中间链路已经零拷贝，RVE DMA 适合做明确的
  copy/fill/间隔采样，不是每像素 LUT 工具。
- **当前 librve 实测/踩坑**（接入前实测确认，不能只看 `rk_ive.h` 注释）：
  - `OrdStatFilter` raw `enMode`：本板 `0/1/2` 实际为 **3×3 min/median/max**
    （与 CPU 逐像素核对通过）；头文件枚举名顺序是 `MEDIAN=0, MAX=1, MIN=2`，
    两者不一致；当前效果代码用 raw `1` 作 median。换 SDK/库版本要重新校准。
  - `CSC`：`U8C3_PACKAGE` 输出需设置 `au64VirAddr[1/2]`、`au64PhyAddr[1/2]` 和
    `au32Stride[1/2]`（参考 `sample_comm_rve.c`）；实测 `LIMIT` 模式输出 RGB
    限幅 `[16,235]`，`FULL` 模式按 `(Y-16)*255/219` 展开到 `[0,255]`（中性
    U=V=128，BT.601）。
  - `CCL`：`IVE_CCBLOB_S.s8LabelStatus=-1` 表示区域可能有分裂/合并标记，但外接
    矩形仍可用；干净的两个矩形输入可得到 `status=0, regions=2`。
  - `Hist`/Sobel/STCandiCorner/STCorner/NCC 已在当前固件复测；`GMM/GMM2`、
    `MatchBgModel/UpdateBgModel`、`LKOpticalFlow/Pyramid`、`NormGrad`、
    `16BitTo8Bit`、DMA interval copy 尚未逐项验证，接入前先小图验证。
- **实时效果优化经验**：纯灰度/二值风格的 invert/posterize/brighten 可合并进 CPU
  256 项调色板，省掉一次全图 `RK_MPI_IVE_Map` pass；中间的 RVE 算子数越少，
  640×480 每帧越接近 5–9ms 预算。当前实时效果 640×480 约 30fps、720p 约 29.8fps、
  1080p 约 14fps（见 §7.2.1），瓶颈已从 RVE 转向 RGBA 画布渲染/带宽。
- **调试/排错**：`/proc/rve/scheduler_status`（看 `pd_ref` 应回到 0、`total_int_cnt`
  随任务增长）、`/proc/interrupts | grep rve`、`dmesg | grep -i rve`；`/proc/rve/debug`
  开关是 toggle，调试完必须确认全部 `DIS`；不要在未确认寄存器语义时手写
  `SWCFG*`/CRU 复位（历史风险见 [ive-rve.md](../topics/ive-rve.md) §4–5）。

### 10.8 NPU / RockIVA / RKNN（AI 推理）

**代码入口**：`uvc/face_detect.c/.h`；模型 `rockiva/object_detection_pfp.data` 安装到
`/oem/usr/share/rockiva/`；驱动/库 `rknpu.ko`、`librknnmrt.so`、`librockiva.so`。

**推荐流程（当前人脸检测实现）**

```c
/* 1. 初始化 RockIVA：模型目录、输入 640x360 NV12、coreMask=0x04 */
RockIvaInitParam p = {0};
p.logLevel = ROCKIVA_LOG_ERROR;
snprintf(p.modelPath, sizeof(p.modelPath), "%s", model_dir);
p.coreMask = 0x04;
p.detModel = ROCKIVA_DET_MODEL_PFP;
p.imageInfo.width = 640; p.imageInfo.height = 360;
p.imageInfo.format = ROCKIVA_IMAGE_FORMAT_YUV420SP_NV12;
ROCKIVA_Init(&g_iva, ROCKIVA_MODE_VIDEO, &p, NULL);
ROCKIVA_SetFrameReleaseCallback(g_iva, release_cb);

RockIvaDetTaskParams det = {0};
det.detObjectType = ROCKIVA_OBJECT_TYPE_BITMASK(ROCKIVA_OBJECT_TYPE_FACE);
det.scores[0] = 50; det.min_det_count = 1;
ROCKIVA_DETECT_Init(g_iva, &det, detect_cb);

/* 2. 推理线程：约 10fps 从 VI NN 通道取 NV12 frame */
RK_MPI_VI_GetChnFrame(pipe, nn_chn, &frame, 100);
RockIvaImage img = {0};
img.frameId = frame_id++;
img.info.width = width; img.info.height = height;
img.info.format = ROCKIVA_IMAGE_FORMAT_YUV420SP_NV12;
img.dataFd = RK_MPI_MB_Handle2Fd(frame.stVFrame.pMbBlk);
ROCKIVA_PushFrame(g_iva, &img, NULL);
/* 等待 release callback 确认本帧可释放，再加超时保护 */
rockiva_wait_release(expect_id, 300ms);
RK_MPI_VI_ReleaseChnFrame(pipe, nn_chn, &frame);

/* 3. 回调里只做结果转换/快照，不阻塞推理线程和 USB 线程 */
/* result->objInfo[i].rect -> 0..9999 归一化框，写入 snapshot + seq */

/* 4. 停止：先停线程，再 WaitFinish/Detect_Release/ROCKIVA_Release */
ROCKIVA_WaitFinish(g_iva, -1, 1000);
ROCKIVA_DETECT_Release(g_iva);
ROCKIVA_Release(g_iva);
```

**编程要点**

- **模型/运行时/驱动三者版本匹配**：当前模型 `object_detection_pfp.data` 与
  `rknpu.ko`、`librknnmrt.so`、`librockiva.so` 随固件配套；替换模型或升级内核后
  要重新验证初始化日志、`RockIVA` 版本和推理耗时。模型文件权限/路径失败会直接
  `face detect: model not found`。
- **frame 生命周期**：`ROCKIVA_PushFrame` 是异步的；当前用 `release callback` +
  条件变量等待释放，超时 300ms 防止卡死。**禁止在回调完成前 `ReleaseChnFrame`
  或释放 MB**；失败/超时分支也要释放 VI frame，不能泄漏。
- **输入格式/分辨率**：当前 `vi_cfg.nn` 640×360 NV12、`buf_cnt=2`、`u32Depth=1`；
  RockIVA `imageInfo` 必须与模型/VI 通道一致。要缩放到更小输入时同时改模型/通道/
  参数，不要只改一个地方。
- **推理与视频解耦**：推理线程约 10fps（`FACE_DETECT_PERIOD_MS=100`），结果只写
  最新 snapshot（mutex+seq）；OSD 线程按 20–25fps 取最新框画，不在 USB 线程、
  VENC 线程或回调里做重活。检测框坐标是 0..9999 归一化值，OSD/画面按当前分辨率
  换算，不要按固定像素写死。
- **效果/普通相机模式切换**：实时 RVE effects 开启时当前实现会跳过 NN VI 通道配置和
  `face_detect_start()`，避免无谓的 NPU/CPU/ISP 通道消耗；关闭效果即恢复。若需
  “效果 + 人脸框同时显示”，要另外设计半透明/画中画 OSD 和调度策略，不要默认
  两个全屏覆盖互相打架。
- **自定义 RKNN 未在本仓验证**：板端 SDK 具备 RKNPU/RKNN 运行时，但当前 UVC
  只接入 RockIVA PFP 检测；换自定义模型需单独做模型转换、输入输出 layout、
  MPP 零拷贝/NHWC、NPU 内存/NPU core 和帧率/延迟压测。

### 10.9 RGN / OSD / VENC 叠加（文字、框、面板、像素画布）

**代码入口**：`uvc/osd.c`（人脸框 + 统计小面板）、`uvc/uvc_rve_effect.cpp`
（全屏实时效果）、SDK `rk_mpi_rgn.h`/`rk_comm_rgn.h`、`/dev/mpi/vrgn`。

**推荐调用流程**

```c
RGN_ATTR_S attr = {0};
attr.enType = OVERLAY_RGN;
attr.unAttr.stOverlay.enPixelFmt = RK_FMT_RGBA8888;
attr.unAttr.stOverlay.stSize.u32Width = w;
attr.unAttr.stOverlay.stSize.u32Height = h;
RK_MPI_RGN_Create(handle, &attr);

RGN_CHN_ATTR_S chn = {0};
chn.bShow = RK_TRUE;
chn.enType = OVERLAY_RGN;
chn.unChnAttr.stOverlayChn.stPoint.s32X = x;
chn.unChnAttr.stOverlayChn.stPoint.s32Y = y;
chn.unChnAttr.stOverlayChn.u32BgAlpha = 0;
chn.unChnAttr.stOverlayChn.u32FgAlpha = 255;
chn.unChnAttr.stOverlayChn.u32Layer = layer; /* 0..7 */
RK_MPI_RGN_AttachToChn(handle, &venc_chn, &chn);

RGN_CANVAS_INFO_S info;
RK_MPI_RGN_GetCanvasInfo(handle, &info);
/* info.u64VirAddr 作为 uint32_t*；行 stride 用 info.u32VirWidth（像素） */
/* 写入/绘制 canvas（透明像素写 0） */
RK_MPI_RGN_UpdateCanvas(handle);

/* 清理：先 DetachFromChn，再 Destroy；发生在 VENC 销毁前 */
RK_MPI_RGN_DetachFromChn(handle, &venc_chn);
RK_MPI_RGN_Destroy(handle);
```

**编程要点**

- **尺寸/图层限制**：`OVERLAY_ATTR_S` 尺寸需 16 对齐；`u32Layer` 只有 0..7。
  实测 1280×720 单块大画布不生效；720p 要拆成 2×2 个 `640×368` tile，1080p 必须
  用 2×2 个 `960×544` tile（旧 3×3=9 个 `640×368` 会因 region/layer 限制整组
  不显示）；640×480 默认 2 个 tile（`640×368` + `640×112`）。`osd.c` 与
  `uvc_rve_effect.cpp` 都使用分块逻辑。
- **像素格式/字节序**：当前 `RK_FMT_RGBA8888` 的 little-endian 内存字节序是
  **R,G,B,A**，C 里 32-bit 字写成
  `0xFF000000 | ((uint32_t)B << 16) | ((uint32_t)G << 8) | R`
  （可记作 `AABBGGRR`）；如果按 `AARRGGBB` 填，红蓝互换，灰度面板看不出来。
  透明像素写 `0x00000000`，背景 alpha 与 `u32BgAlpha/u32FgAlpha` 按要求设置；
  `u32ClutNum/u32Clut` 仅用于特定 CLUT/BGRA 场景，不随意启用。
- **防撕裂**：每个 tile 的 `GetCanvasInfo -> 写 canvas -> UpdateCanvas` 不是跨 tile
  原子的。更新线程应：
  1. 维护内容快照/脏标记，只重绘有变化的 tile（face 框按旧框/新框相交 tile 标脏）；
  2. 先把所有脏 tile 的 canvas 写完（或准备好）；
  3. 再连续调用 `RK_MPI_RGN_UpdateCanvas()` 提交，尽量落在同一 VENC 帧；
  4. 固定小面板/统计面板用独立小 region（如 `432×144`/`288×96`），不要画在大 tile
     里随全屏刷新。单线程负责同一 RGN/同一 VENC 通道的更新，避免多线程竞争写 canvas。
- **内容策略**：人脸框只在框变化时更新；统计面板只用快照并限制频率（约 12fps）；
  全屏效果时不要同时开全屏不透明效果 + 全屏其他 overlay 抢图层/带宽，必要时让效果
  模式取代 face/stats OSD（当前 `uvc_process.cpp` 即如此）。
- **释放/顺序**：停止时先 join 绘制线程，再 `DetachFromChn`/`Destroy`，最后才
  `stopVenc`；反过来容易报 `RK_ERR_RGN_BUSY`/attach 失败或残留 overlay。
- **画布拷贝成本**：CPU 写 RGBA 画布本身就是 4 字节/像素带宽；640×480 2 tile 约
  1.2 MiB/帧，实测渲染 3–4ms；不要把 canvas 每帧先清零整屏再只画几个小框（用
  dirty tile 或直接覆写），大分辨率下效果更新降帧属正常。

### 10.10 CPU / NEON / 线程与音频边界

**编译/运行环境**：Cortex-A7 单核（RV1106G3），32-bit ARMv7，硬浮点，
`arm-rockchip830-linux-uclibcgnueabihf-gcc`（GCC 8.3）+ uClibc；常用编译选项
`-O2/-O3 -march=armv7-a -mfpu=neon -mfloat-abi=hard`。`project/mk/toolchain.mk`
统一维护工具链映射，不要为应用换 glibc/musl。

**编程要点**

1. **先算预算再写循环**：30fps 时每帧 33.3ms，且主链路其他工作也在同一核。对
   1920×1080 逐像素 CPU 滤镜/拷贝通常直接超预算；优先降分辨率、ROI、抽帧或交给
   ISP/RVE/RGN/NPU，实测数据见 §7.2.1 / §9.3。
2. **NEON 用法**：优先让编译器向量化简单连续内存循环（`-O3`、限制别名/分支），
   需要手写时用 `<arm_neon.h>`，按 16 字节 load/store 处理 4×float/8×int16/16×uint8；
   uClibc 工具链已带 NEON 头。音频 BF/合成器已有 NEON 实践（参见
   [音频栈](../topics/audio.md)/[FluidSynth RT](../topics/fluidsynth-rt.md)）；视频小图调色板 LUT
   （256 项 32-bit 表查表）不是 NEON 强项，保持标量查表/展开即可，当前 640×480
   渲染约 3–4ms 已可接受。
3. **线程模型**：UVC 主流程线程负责取码流/送 USB，独立线程做 face/stats/effect/OSD；
   线程名用 `prctl(PR_SET_NAME, "...")` 便于排查；共享数据用互斥锁/条件变量或最新
   快照，回调只做短工作，不在回调/中断式路径里等 I/O、打印大日志或做推理。
4. **停止与实时性**：所有线程用 `volatile`/同步变量 + join 优雅退出；不要在
   `signal` handler 里做复杂清理；音频 RT 线程用 `SCHED_FIFO`/`mlockall`，视频
   worker 不要随意拉满实时优先级与 RT 冲突。单核上重复的高频 `usleep`/poll 会抢
   CPU，取帧/查询 API 本身有 timeout 时可利用阻塞接口。
5. **日志限频**：串口/控制台输出在单核上很贵；统计/效果日志按 5s/100 帧输出一次，
   调试完去掉每帧 INFO；保留 failure 的限频告警（`errors % 50`）。
6. **音频是 CPU 软件链路**：BF/AINR/合成器不经过 RVE/NPU；与视频 RVE/ISP 共用
   CPU 预算，RT 内核必须成套重建并在同一固件加载匹配的 vendor 模块（详见
   [preempt-rt.md](../topics/preempt-rt.md)、[audio.md](../topics/audio.md)、[fluidsynth-rt.md](../topics/fluidsynth-rt.md)）。

### 10.11 源码/示例索引与按需验证顺序

| 能力 | 首选源码/示例 | 备注 |
| --- | --- | --- |
| UVC 主链路/线程/停止顺序 | `project/solutions/uvc/app/uvc_app/uvc/uvc_process.cpp` | STREAMON/OFF、线程、缓冲计数、ISP reset 总入口 |
| ISP/RKAIQ 参数 | `uvc/isp/isp.c/.h`、`camera_control.c`、`camera_pu_control.c` | `rkuvc.ini` 参数读取；IQ 文件在 `/oem/usr/share/iqfiles` |
| VI/VPSS/VENC | `uvc/uvc_mpi_vi.cpp`、`uvc_mpi_vpss.cpp`、`uvc_mpi_venc.cpp` | 分别封装 dev/pipe/chn、grp/chn、编码 chn |
| RVE 小图统计 | `uvc/uvc_rve_stats.cpp` | 320×180 -> Hist -> 32 桶快照 -> OSD 小面板 |
| RVE 实时效果 | `uvc/uvc_rve_effect.cpp` | 640×480 30fps；720p ~30fps；1080p ~14fps；自动跳过 NN/OSD |
| RVE 25 项算子验证 | `project/app/rve_demo/` | 独立 app，`rve_demo.c` + README；接入新算子先跑它或新增用例 |
| RGN/OSD | `uvc/osd.c`、`uvc/uvc_rve_effect.cpp` | 分块 tile、防撕裂、RGBA byte order |
| RockIVA/RKNN | `uvc/face_detect.c` | 640×360 NV12，异步回调 + 快照；自定义 RKNN 未验证 |
| RGA | `media/rga/.../include/rga/im2d.h`、`rga_samples/` | 当前未接入 UVC；先单测再评估是否旁路 |
| 内存/cache | `project/app/rve_demo/rve_demo.c`、`memory-layout.md` | `RK_MPI_SYS_MmzFlushCache` 最小示例 |

**接入一个新单元的推荐验证顺序**：

1. 读对应驱动/头文件确认本板支持、模块加载和 `/dev` 节点；
2. 独立 app/小图（≤320×240/640×480）验证 API 返回值、输出像素/数值与 CPU 参考；
3. 在板端与 `S99uvc` 并发/停机切换测试，检查 `CmaAllocated`、`pd_ref`、dmesg、
   帧率、延迟和错误日志；
4. 接入 UVC/OSD/NPU 线程前先确定输入格式/stride/cache/生命周期，不要直接改主
   零拷贝绑定；
5. 更新本文件、对应专题文档和 `docs/reference/troubleshooting.md`，再提交。

---

**相关文档**：

- [摄像头链路、ISP、MPP 与 SC3336](../topics/camera-isp-mpp.md)
- [RKIVE / RVE 调研与实测](../topics/ive-rve.md)
- [UVC 应用试跑指南](../topics/uvc-app.md)
- [内存布局与 CMA 预留](memory-layout.md)
- [常见问题与排错](troubleshooting.md)

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
