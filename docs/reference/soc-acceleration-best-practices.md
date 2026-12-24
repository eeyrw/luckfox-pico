# SoC 加速器选型与最佳实践（RV1106 / Luckfox Pico Pro Max）

> **这篇讲什么**：RV1106 上 ISP/RKAIQ、VI/VPSS、MPP/VENC、RGA、RVE/IVE、
> NPU/RockIVA、RGN/OSD 与 CPU/NEON 各自适合什么、怎样串成低拷贝低延迟链路，
> 以及内存、缓存、线程和验证方面的实践经验。先了解摄像头数据流可看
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

---

**相关文档**：

- [摄像头链路、ISP、MPP 与 SC3336](../topics/camera-isp-mpp.md)
- [RKIVE / RVE 调研与实测](../topics/ive-rve.md)
- [UVC 应用试跑指南](../topics/uvc-app.md)
- [内存布局与 CMA 预留](memory-layout.md)
- [常见问题与排错](troubleshooting.md)

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
