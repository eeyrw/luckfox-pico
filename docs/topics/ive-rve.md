# RKIVE / RVE 调研与实测记录

> **这篇讲什么**：RV1106 RKIVE/RVE 硬件与驱动接口、当前固件上的实测结果，以及
> 2026-12-22 早期超时排查的历史记录。需要摄像头/图像处理背景时先看
> [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)。

本文记录 RV1106G3（Luckfox Pico Pro Max）上 **RKIVE / RVE**
（Rockchip Intelligent Video Engine，硬件节点 `rve@ffad0000`）的接口整理和两次实测：

- **2026-12-24 当前结论：RVE 可用。** 在当前 UVC solution 固件上，
  `rk_rve_sample_test` 的 HIST 样例连续通过，object tracking 路径中的
  `STCandiCorner`、`STCorner`、`NCC` 也连续运行成功。
- **追加实测（2026-12-24）**：独立 demo `project/app/rve_demo` 在板端 UVC 并发运行下
  验证了 DMA、Filter、Thresh、Dilate/Erode、Map、OrdStat、LBP、Integral、
  EqualizeHist、CSC、Canny、MagAndAng、SAD、逻辑运算、Add/Sub、8BitTo8Bit、NCC、
  CCL 共 25 项（320×180 每项约 0.2–0.8 ms）全部通过，详见 §3.6。
- **实时相机效果（2026-12-24）**：UVC solution 新增 `rve_effect`（`uvc_rve_effect.cpp`），
  用 Canny/Dilate/Filter/Add/OrdStat/EqualizeHist/Map 等算子链在 640×480 实时相机流上
  实现 sketch/neon/comic/thermal/dream 五种效果并轮播，30fps 稳定运行，详见 §3.7。
- **2026-12-22 的历史记录**：当时同一块板子的旧固件/旧启动状态下，所有有效算子都在
  约 34ms 后报 timeout，且 `pd_ref` 泄漏。该现象在后续构建并重新烧写、重新上电的
  固件上没有复现；旧的“本板 RVE 永久不可用”结论已作废，仅作为排查历史保留在本文
  后半部分。

相关文档：

- [摄像头链路 / ISP / MPP / SC3336 调研记录](camera-isp-mpp.md)
- [uvc_app_tiny 试跑指南](uvc-app.md)
- [踩坑记录](../reference/troubleshooting.md)

## 1. 官方名称、文档与 SDK 组成

- 官方名称：**RKIVE**（Rockchip Intelligent Video Engine），RV1106/RV1103 上
  带独立硬件加速器，Linux 内核节点为 `rve@ffad0000`，中断为
  `GIC_SPI 111`（TRM 中断表里叫 `sw_ive_irq`，编号 143）。
- 官方开发指南为《RKIVE 开发指南》（中文约 138 页），覆盖：
  - API：`RK_MPI_IVE_*`，共 22 个左右算子；
  - 图像/数据内存与 stride/对齐限制；
  - `/proc/rve` 调试接口和错误码。
- 本仓库/本地 SDK 中相关路径：
  - `media/ive/ive/include/rk_mpi_ive.h`
  - `media/ive/ive/include/rk_ive.h`
  - `media/ive/ive/include/rk_comm_ive.h`
  - `media/ive/ive/lib/librve.so`
  - `media/ive/ive/lib/librve.a`
  - `media/ive/ive/sample/`（`sample_rve_hist.c`、
    `sample_comm_rve.c`/`sample_comm_rve.h`、`sample_rve_object_tracking.c`
    等，构建产物为 `rk_rve_sample_test`）
  - 内核驱动：`sysdrv/source/kernel/drivers/video/rockchip/rve/`
- 本地 SDK 的 `librve.so`/`librve.a` 与 4reel、LubanCat、Luckfox 等公开 SDK
  中的同名库 SHA256 一致，说明用户态库是同一套厂商二进制。
- 4reel/rkos 的旧代码里确实有 `rve_sad.c`/`rve_memory.c` 自测逻辑，
  但当前版本 `depth.c` 已经改用 CPU NEON SAD；没有找到公开证据能证明
  其 RVE 路径在 RV1103/RV1106 上实际跑通过。

## 2. 内核驱动与硬件寄存器

### 2.1 设备树与驱动

`sysdrv/source/kernel/arch/arm/boot/dts/rv1106.dtsi`：

```dts
rve: rve@ffad0000 {
    compatible = "rockchip,rve";
    reg = <0xffad0000 0x1000>;
    interrupts = <GIC_SPI 111 IRQ_TYPE_LEVEL_HIGH>;
    clocks = <&cru ACLK_IVE>, <&cru HCLK_IVE>;
    clock-names = "aclk_rve", "hclk_rve";
    status = "disabled";
};
```

板级公共 `rv1106-evb.dtsi` 里有 `&rve { status = "okay"; };`，Pro Max 的
`rv1106g-luckfox-pico-pro-max.dts` 会包含该文件。当前节点没有 `resets` 属性，
驱动 probe 里也没有做 reset 控制，只有时钟、IRQ、MMIO 映射和 runtime PM。

驱动文件：

- `rve_drv.c`：`/dev/rve` 的 ioctl、IRQ handler、probe 和时钟控制；
- `rve_job.c`：job 排队/提交、同步等待超时、`rve_job_done()`；
- `rve_reg.c`：寄存器写入、软复位、版本读取、monitor 信息；
- `include/rve_reg.h`：寄存器偏移定义。

所有 `rve` 相关源码、基础内核 defconfig 中的 `CONFIG_ROCKCHIP_RVE=m`/
`CONFIG_ROCKCHIP_RVE_PROC_FS=y`，以及预编译的 `librve.so` 从 2026-12-22
历史文档写入到 2026-12-24 复测之间都没有改动；旧超时不是靠修改 RVE 驱动或
用户态库修复的。

### 2.2 寄存器分区

`rve_reg.h` 中定义：

| 区域 | 基址偏移 | 说明 |
| --- | --- | --- |
| SYS REG | `0x000` | 版本、IRQ、idle、work status、swap |
| LTB REG | `0x100` | LLp/linked-list 模式寄存器 |
| CFG REG | `0x200` | 算子控制/超时/DDR/pic/src/dst/monitor |
| MMU REG | `0x300` | 驱动 dump 会读取，但当前从未写入 |

常用寄存器：

| 偏移 | 名称 | 备注 |
| --- | --- | --- |
| `0x000` | `SWREG0_IVE_VERSION` | 本板读出 `0x2021581a` → `[2021]58.1a`，与 Luckfox Core1106 正常日志一致 |
| `0x004` | `SWREG1_IVE_IRQ` | 清中断写 `0x30000` |
| `0x008` | `SWREG2_IRQ_CTRL` | 写全 1 后回读 `0x3` |
| `0x00c` | `SWREG3_IVE_IDLE_PRC_STA` | 写全 1 后回读 `0x2`；软复位会看 bit1 |
| `0x018` | `SWREG6_IVE_WORK_STA` | bit1 bus error，bit2 timeout error；正常清写 `0xff0000` |
| `0x01c` | `SWREG7_IVE_SWAP` | 数据 swap 控制 |
| `0x200` | `SWCFG0_EN` | 启动；实测只有 bit0 有效 |
| `0x210` | `SWCFG4_OPERATOR` | 算子类型，写入后只保留低 5 位（`0x1f`） |
| `0x214` | `SWCFG5_CTRL` | bit17 与 timeout 使能有关；写 `0x30000` 是驱动默认 |
| `0x218` | `SWCFG6_TIMEOUT_THRESH` | 默认写 `0xcb7355`；增大后仍超时 |
| `0x21c` | `SWCFG7_DDR_CTRL` | 复位默认 `0x011f0000`；驱动运行时写 `0x001f0001` |
| `0x224` | `SWCFG9_PIC_INFO` | 图像宽高 |
| `0x228/0x22c` | `SWCFG10/11_HOR_STRIDE` | 行 stride |
| `0x230..0x23c` | `SWCFG12..15_SRC*_BASE` | 源地址 |
| `0x240..0x248` | `SWCFG16..18_DST*_BASE` | 目标地址 |
| `0x250..0x274` | `SWCFG20..29_OP_CTRL*` | 算子参数 |
| `0x280` | `SWCFG32_MONITOR_CTRL0` | 驱动写 1 使能，清写 2 |
| `0x294/0x298/0x29c` | monitor rd/wr bandwidth、cycle | 默认 `MONITOR` 关闭时驱动不读这些寄存器，`/proc/rve/scheduler_status` 中带宽显示 0 不代表没有访存 |
| `0x278` | 未命名 | 复位默认 `0x00030000`；运行后变为 `0x10001`/`0x10002`，用途未明 |

### 2.3 ioctl 与用户态库调用链

反汇编 `librve.so` 确认的 ioctl：

- `RVE_IOC_START_CONFIG = 0x80047205`
- `RVE_IOC_CMD_CONFIG = 0xc0a87207`
- `RVE_IOC_END_CONFIG = 0xc0a87206`
- 另有 `GET_VER` / `GET_HW_VER` / `CANCEL_CONFIG`

典型流程：

1. `open("/dev/rve")`；
2. `START_CONFIG` 分配一个 context id；
3. `CMD_CONFIG` 传入 `struct rve_user_ctx_t` 和 58 个 `u32` 寄存器命令；
4. `END_CONFIG` 提交，驱动 `rve_job_commit_by_user_ctx()` 排队并同步等待；
5. 驱动 `rve_set_reg()` 把 58 个寄存器写入 SYS/LTB/CFG 区，写
   `SWCFG5_CTRL=0x30000`、`SWCFG6_TIMEOUT_THRESH=0xcb7355`、
   `SWCFG7_DDR_CTRL=0x1f0001`，最后写 `SWCFG0_EN=1`；
6. 等待 IRQ；IRQ 处理里检查 `SWREG6_WORK_STA`，再清中断、记录 monitor、
   调用 `rve_job_done()`。

内存分配：

- `librve.so` 的 `rve_drm_init` 会打开 `/dev/mpi/valloc`；
- `RVE_DRM_MmzAlloc` 使用 ioctl `0xc01c6101..6105`；
- 动态库通过 GOT 调用 `librockit` 的 `RK_MPI_MMZ_*`；
- `rve_hal_run` 按算子 type 查表分发到不同的配置函数。

## 3. 当前固件实测（2026-12-24）

### 3.1 测试环境

- 板子：Luckfox Pico Pro Max（RV1106G3），SPI NAND，UVC solution 固件
  （`BoardConfig-pro-max-nand-uvc.mk`，`update.img` sha256
  `a224eac4f56c2b9ed6b69608f98b1a4f5ccdc92222023cf1f1ff26e9b1fb897b`）。
- 内核：`Linux luckfox 5.10.160 #13 Wed Dec 23 21:58:05 CST 2026 armv7l`；
  非 PREEMPT_RT，`CONFIG_ROCKCHIP_RVE=m`、`CONFIG_ROCKCHIP_RVE_PROC_FS=y`。
- 驱动：`rve.ko` 由同一内核源码构建，`/proc/rve/driver_version` 为
  `RVE Device Driver: v1.0.6`；dmesg 显示
  `rve: Driver loaded successfully rve[2] ver:[2021]58.1a`、
  `rve: probe successfully`、`rve: Module initialized. v1.0.6`。
- 设备/中断：`/dev/rve`（misc `10:121`），`/proc/interrupts` 为
  `54: ... GIC-0 143 Level rve`。
- 测试期间 `rk_mpi_uvc` 仍在运行，`/etc/init.d/S99uvc status` 为
  `uvc: running`；不需要停止 UVC 或 USB gadget。

### 3.2 运行前提：库路径

`rk_rve_sample_test` 链接了 `librockit.so` 和 `librve.so`，二者位于
`/oem/usr/lib`。板端非登录 shell 或手工执行时应显式设置：

```sh
export LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib
```

也可以先 `source /etc/profile.d/RkEnv.sh`（它会把 `/oem/usr/lib`、`/oem/lib`
加入 `LD_LIBRARY_PATH`）。不设置库路径直接运行会报：

```text
can't load library 'librockit.so'
```

这是环境变量问题，不是 RVE 驱动或硬件问题。

### 3.3 HIST 样例

```sh
LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib \
    /oem/usr/bin/rk_rve_sample_test 0
# 不带参数等价于默认 HIST 样例
```

实测连续 3 次均成功，典型输出：

```text
stSrc, vir: a6f68000, phy: c312000
[SAMPLE_IVE_TestHistProc]-104: Test HIST, pu32Hist[0] = 256
[SAMPLE_IVE_TestHist]-127: Process success!
```

每次任务完成后：

- `/proc/interrupts` 中 `rve`（GIC 143）计数递增；
- `/proc/rve/scheduler_status` 中 `total_int_cnt` 随任务递增，`pd_ref = 0`；
- `dmesg` 没有 `rve_job_wait timeout`、`soft reset timeout.` 或
  `irq thread work_status`；
- `/proc/rve/debug` 全部为 `DIS`。

### 3.4 object tracking 样例（STCandiCorner/STCorner/NCC）

`rk_rve_sample_test 1` 需要输入文件 `/root/data/stream/rocker_640x360_f300.yuv`
和输出目录 `/root/output`，样例文件不在固件中。临时生成 300 帧 640×360
零填充 YUV 数据（约 66 MiB，rootfs 需留足空间），运行 6 秒后发 `SIGINT`：

```sh
mkdir -p /root/data/stream /root/output
dd if=/dev/zero of=/root/data/stream/rocker_640x360_f300.yuv \
    bs=640 count=108000
LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib \
    /oem/usr/bin/rk_rve_sample_test 1
```

6 秒内样例持续输出 `tracking obj corner num`、`search times`、
`motion vector`，没有 `Read file fail`，运行路径覆盖：

- `RK_MPI_IVE_STCandiCorner`
- `RK_MPI_IVE_STCorner`
- `RK_MPI_IVE_NCC`

期间 `/proc/rve/scheduler_status` 的 `total_int_cnt` 从 4557 增至 5553
（本次新增 996 次完成中断），`/proc/interrupts` 的 `rve` 计数同步增长，
`pd_ref = 0`，dmesg 无 timeout/error。这说明 RVE 不只是 HIST
单独可用，多算子串行调用和连续中断也正常。

测试完成后清理临时文件：

```sh
rm -f /root/data/stream/rocker_640x360_f300.yuv \
      /root/output/ot_out_640x360_f300.yuv
```

### 3.5 当前可用结论

- **RVE 在当前固件上可用**，可优先用于直方图、ST corner、NCC 等固定功能算子；
  UVC 应用已接入小分辨率 VI 通道 + RVE Hist 统计 + OSD 直方图叠加（默认开启，
  320×180 统计约 0–5 ms/次，约 12 fps 刷新快照），详见
  [UVC 应用试跑指南的 RVE 统计叠加一节](uvc-app.md)。
  其他固定功能算子（DMA/Filter/Thresh/Morph/Map/OrdStat/LBP/Integral/
  EqualizeHist/CSC/Canny/MagAndAng/SAD/逻辑运算/Add/Sub/Cast/NCC/CCL）已由
  `project/app/rve_demo` 在小图上逐项实测通过，见 §3.6。
  更复杂的实时链路是否值得放到 RVE，仍需按场景测延迟、DDR 带宽与 CPU 占用；
  与其他 SoC 加速器的分工与性能/内存规范见
  [SoC 加速器选型与最佳实践](../reference/soc-acceleration-best-practices.md)。
- 不要因为 `/proc/rve/scheduler_status` 里 `rd_bandwidth`/`wr_bandwidth` 显示 0
  就误判“没有 AXI 事务”：`MONITOR` 调试开关默认关闭，这些统计通常不更新；
  以任务是否完成、`pu32Hist`/角点结果、`total_int_cnt` 和 dmesg 为准。
- 如果运行时报 `can't load library 'librockit.so'`，先修正 `LD_LIBRARY_PATH`。
- 仍不建议在未确认寄存器含义前手工写 `SWCFG7_DDR_CTRL`、`SWCFG5_CTRL`、
  SGRF/firewall 或 CRU 复位寄存器；详见下面的历史记录和安全备注。

### 3.6 其他算子 demo 与逐项实测（`project/app/rve_demo`，2026-12-24）

在 `rk_rve_sample_test` 之外新增独立 app `project/app/rve_demo/`（不随默认固件打包），
用 320×180 确定性灰度图（渐变 + 亮块 + 棋盘噪块）和 `RK_MPI_MMZ_Alloc` CMA 缓冲，
在 `S99uvc` 和 RVE Hist 统计线程继续运行时执行 25 项算子测试。测试前填写 CPU 输入或
测试后读取 RVE 输出都显式做 `RK_MPI_SYS_MmzFlushCache()`，并与 CPU 参考结果/属性核对：

| 测试项 | 验证方式 | 实测结果（单次，温启动） |
| --- | --- | --- |
| DMA direct copy | 逐字节等于源图 | PASS，约 0.35 ms |
| DMA set-8byte | `u64Val=0x1122334455667788` 写出小端 `88 77 66 55 44 33 22 11` 重复模式 | PASS，约 0.22 ms |
| Filter 5×5 blur | mask 归一化滤波，输出有效且非原图 | PASS，约 0.36 ms |
| Thresh binary | 阈值 100，逐像素等于 CPU 二值结果 | PASS，约 0.36 ms |
| Dilate 5×5 cross | 二值膨胀，白点计数只增不减、输出仅 0/255 | PASS，约 0.34 ms |
| Erode 5×5 cross | 二值腐蚀，白点计数只减不增、输出仅 0/255 | PASS，约 0.35 ms |
| Map invert LUT | 256 项反色 LUT，逐像素等于 `255-v` | PASS，约 0.31 ms |
| OrdStat 3×3 min/median/max | 与 CPU 3×3 逐像素参考核对（内部区域） | 3 项 PASS，约 0.33–0.35 ms |
| LBP normal | 输出非原图且存在有效 LBP 值 | PASS，约 0.36 ms |
| Integral sum U32 | 右下角累积和 = CPU 总和 `7594240` | PASS，约 0.38 ms |
| EqualizeHist | 输出改变且灰度覆盖 0..255 | PASS，约 0.77 ms |
| CSC NV12→RGB601 | `YUV420SP → U8C3_PACKAGE`，U=V=128 时逐像素核对 RGB 转换值（±2） | PASS，约 0.36 ms |
| Canny 3×3 | mask 3×3、阈值 50/150，输出 1557 个边缘点 | PASS，约 0.73 ms |
| MagAndAng 5×5 | U16 幅值 + U8 角度；幅值非零 51328 像素，max=16976 | PASS，约 0.72 ms |
| SAD 8×8 8-bit | 320×176 反相图，输出 40×22 块 SAD 全非零（max=58） | PASS，约 0.36 ms |
| Logic And/Or/Xor | 二值图与膨胀图逐像素按位核对 | 3 项 PASS，约 0.25–0.28 ms |
| Add 0.5A+0.5A | `u0q16X=u0q16Y=0x8000`，与输入最大差 0 | PASS，约 0.26 ms |
| Sub ABS | `abs(v-(255-v))` 逐像素核对 | PASS，约 0.28 ms |
| 8BitTo8Bit scale | `128/255` 线性缩放，与 CPU 四舍五入最大差 0 | PASS，约 0.45 ms |
| NCC self | 同图 NCC，`r=1.000000` | PASS，约 0.35 ms |
| CCL 8-connected | 两个干净矩形（40×30、24×20），`regions=2,status=0`，外接矩形/面积精确 | PASS，约 0.29 ms |

构建/部署/运行命令：

```bash
export BOARD_PASSWORD=luckfox
RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo build
RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo deploy
ssh root@172.32.0.93 /oem/usr/bin/rve_demo
```

关键注意事项（demo 中已处理，接入 UVC/NPU 旁路时同样适用）：

1. **CPU/RVE cache 同步是必须的**：即使 `RK_MPI_MMZ_Alloc` 带
   `RK_MMZ_ALLOC_UNCACHEABLE`，当前用户态库映射下 CPU 写缓存与 RVE DMA 仍可能不一致。
   CPU 填写输入后、RVE 读取前调用 `RK_MPI_SYS_MmzFlushCache(blk, RK_FALSE)`；
   RVE 写完输出后、CPU 读取前调用 `RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE)`。
   漏掉时曾看到首行更新而后续行为旧 0 的“半张图”，会误判 DMA/Thresh/Map/Integral
   等失败。
2. **`OrdStatFilter` 的 raw `enMode` 与头文件枚举命名不一致**：当前 `librve.so`
   实测 raw `0/1/2` 分别为 3×3 **min / median / max**（与 CPU 3×3 逐像素核对通过）；
   而 `rk_ive.h` 中枚举写的是 `MEDIAN=0, MAX=1, MIN=2`。使用该算子时必须以本板
   实测/CPU 参考校准，必要时直接按 raw 值调用并注释原因。
3. **`CSC` 的 packed RGB 输出格式需要完整平面字段**：
   `IVE_IMAGE_TYPE_U8C3_PACKAGE` 需像 `sample_comm_rve.c` 那样设置
   `au64VirAddr[1]=base+1`、`au64VirAddr[2]=base+2`（及对应物理地址）和
   `au32Stride[1/2]=stride`，否则输出错误/缺行。模式语义实测：
   `IVE_CSC_MODE_LIMIT_BT601_YUV2RGB(0)` 输出 RGB 限幅 `[16,235]`（Y=0→16、255→235）；
   `IVE_CSC_MODE_FULL_BT601_YUV2RGB(2)` 按视频转全范围 `(Y-16)*255/219` 展开
   （Y=0→0、16→0、100→98、235→255），与 YUV2RGB 标准公式一致。
4. **`Integral` 必须提供 `ctrl.stMem` 暂存区**：至少 `w*h*6` 字节，否则库报
   `at least (w * h * 6) bytes of staging memory needed for integral` 且输出为 0。
5. **`Canny` 输入 stride 要求 64 像素对齐**：320 宽满足；`ctrl.stMem` 至少 `w*h` 字节
   （SDK 样例传 `pstStack=NULL` 也可工作）。MagAndAng 需要 `w*h*4` 字节 `stMem`。
6. **`EqualizeHist` 的 `u32HistMem` 更像内部工作区**：调用后该 256×U32 缓冲仍为 0
   属于正常现象，不要拿它当直方图结果；需要直方图请单独调用 `RK_MPI_IVE_Hist`，
   均衡化结果看输出图像。
7. **CCL 的 `s8LabelStatus=-1` 语义**：规范中 `-1` 表示个别区域可能被分裂/合并成多个
   连通标记，但外接矩形信息仍可用；干净的两个矩形输入在本板得到
   `status=0, regions=2`，矩形边框/面积与输入完全一致。

### 3.7 实时相机效果 demo（`uvc/uvc_rve_effect.cpp`，2026-12-24）

在 UVC solution 中新增实时 RVE 效果路径，**不是独立离线 demo，而是直接作用于 UVC
实时摄像头画面**：空闲 VI 通道 0 按当前 UVC 分辨率输出 NV12，取 Y 平面（物理地址）
送入 RVE 算子链，结果在 CPU 侧用 256 项调色板转成 RGBA，写入 attach 到 VENC 的
RGBA RGN tile 铺满画面。效果开启时跳过 NN VI 通道/人脸检测线程、`osd.c` 人脸框和
`rve_stats` 直方图，主 `ISP -> VI -> VPSS -> VENC` 链路保持原有零拷贝 30fps 编码；
关闭效果（配置 `"rve_effect": "off"`）即恢复原相机、人脸框和直方图叠加。

| 模式 | RVE 算子链 | 视觉结果 |
| --- | --- | --- |
| `sketch` | Canny 3×3 -> Dilate 5×5 -> 反色调色板（省掉 Map 反色） | 米白纸面 + 墨色线稿 |
| `neon` | Canny -> Dilate -> Filter 5×5 高斯模糊 -> Add(0.55/0.45) | 黑底青色霓虹描边 + 光晕 |
| `comic` | Canny -> Dilate 描边；OrdStat(raw=1 中值) -> 6 级海报调色板（省掉 Map） | 美式卡通色块 + 粗黑轮廓 |
| `thermal` | OrdStat(raw=1 中值) -> EqualizeHist | 铁红/热成像伪彩色 |
| `dream` | Filter 5×5 方框模糊 -> Add(0.45 原图/0.55 模糊) -> 提亮/粉彩调色板（省掉 Map） | 柔和粉彩梦幻效果 |
| `cycle` | 每 5 s 循环上面 5 种效果 | 实时轮播演示 |

配置与运行：

```bash
# 板端 /oem/usr/share/uvc_mpi_cfg.conf
#   "rve_effect": "cycle"    # 或 sketch/neon/comic/thermal/dream/off
/etc/init.d/S99uvc restart
# 主机用 640x480 打开 UVC 流（ffmpeg/guvcview/ffplay）
ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 30 \
  -i /dev/video0 -t 5 -f null -
# 日志确认
grep 'rve effect' /tmp/app.log | tail -20
```

实测（板端 `S99uvc` 运行，主机 640×480 MJPEG 30fps 抓流，`errors=0`）：

- 640×480（2 个 RGN tile）：效果线程约 30.0fps（源帧率上限），优化后单帧平均
  sketch 约 7ms（RVE 4.0 + render 3.2）/ neon 约 8ms（5.0+3.3）/ comic 约 9ms
  （4.7+4.3）/ thermal 约 6ms（2.7+3.3）/ dream 约 5ms（1.9+3.0）；
  `/proc/rve/scheduler_status` `pd_ref=0`，dmesg 无 RVE timeout/error。
- 1280×720（4 tile）：sketch 29.8fps、平均 20.9ms（RVE 10.9 + render 10.0），
  优化前约 14.4fps/36ms；1920×1080（4×`960×544` tile）：sketch 14.0fps、
  平均 55.8ms（RVE 24.6 + render 31.3），优化前约 10fps。建议 640×480/720p 演示。
- 优化点：VI Y 平面以物理/虚拟地址直送 RVE，无 CPU 拷贝；中间结果全在 MMZ 设备
  直写；把反色/海报化/提亮 `Map` 合并进 CPU 调色板，sketch/comic/dream 各少一次
  全图 RVE pass；RGBA 渲染内循环去掉逐像素边界分支。RVE DMA 不能做 8→32bit
  调色板扩展，最后 3–4ms 的 RGBA 写出仍是合理 CPU 成本；输入/中间链路已无拷贝可减。
- 自动关闭 NN/人脸路径（不配置/启动 NN VI 通道、不启动 RockIVA face 线程、不创建
  face/stats OSD）对 640×480 没有额外帧率收益（已 30fps 封顶），但释放单核 CPU/NPU
  并减少一个 VI 通道；720p/1080p 配合算子裁剪与渲染优化后明显更快。
- 注意 `RK_FMT_RGBA8888` 在此路径的 little-endian 内存字节序为 R,G,B,A，C 里
  `uint32` 应写成 `0xFF000000 | (B<<16) | (G<<8) | R`（`AABBGGRR`），不能直接按
  `AARRGGBB` 填彩色调色板，否则红蓝互换；纯灰度 OSD 看不出来。细节见
  [UVC 试跑指南 §4.3](uvc-app.md) 和 [排错 §17](../reference/troubleshooting.md)。

## 4. 历史记录：2026-12-22 的超时排查

> **注意**：以下内容只记录 2026-12-22 当时旧固件/旧启动状态下的现象。
> 2026-12-24 已在 `5.10.160 #13` 固件上复测 HIST 和 object tracking 均成功，
> 因此不能把下面的“全部超时/不可用”当作当前结论。保留它是为了说明当时观察到的
> 寄存器现象，以及提醒手工写 MMIO 的风险。

### 4.1 当时的现象与日志

当时以下路径都出现相同现象：

1. SDK 自带 rve sample（`rk_rve_sample_test`）；
2. 官方 `RK_MPI_IVE_Init()` + 任意算子；
3. 板端 Python `ctypes` 直接调 `RK_MPI_IVE_Hist` / `SAD` / `DMA`；
4. 手动映射 `/dev/mem` 的 `0xffad0000`，绕过驱动直接写寄存器启动。

驱动日志：

```text
rve_job: rve_job_wait timeout
rve_reg: soft reset timeout.
rve_job: rve_job_commit failed, i = 0
rve: commit ctx id[1] failed!
```

当时 `/proc/rve/scheduler_status` 里 `total_int_cnt = 0`，没有观察到 RVE
完成中断；失败后 `pd_ref` 会泄漏增长（曾见 4），说明 timeout 错误路径的
电源/时钟引用释放不干净。

### 4.2 当时手动直接寄存器测试

绕过内核 job 流程，直接通过 `/dev/mem` 映射 `0xffad0000`：

- 复位默认值：`0x214=0`、`0x278=0x00030000`、`0x21c=0x011f0000`；
- 写 `SWCFG0_EN=1` 后，`SWREG6_WORK_STA` 约 **33.7ms** 后变成 `0x4`
  （timeout error），同时 `SWCFG0_EN` 自动清零；
- monitor `0x29c` cycle 计数一直涨到约 `0xcb73e4`，略超阈值
  `0xcb7355`，说明 core 内部状态机确实在运行/计数；
- 但 `PERI_GRF_BIU_STATUS1`（`0xff00009c`）bits 10/11
  （IVE RD/WR nopendingtrans）始终为 1，monitor rd/wr bandwidth 为 0，
  当时据此判断 **RVE 没有发出任何 AXI 读写事务**。

### 4.3 当时排除过的方向

- **地址与内存**：低物理地址 `0xc04000`/`0xc06000` 与 `librockit`
  分配的 `0xc302000` 都超时；通过 `/dev/mem` 读写 `librockit` 返回的物理页
  内容正常；`rve_set_reg()` 回读用户态 58 个寄存器值也正确。
- **opcode 扫描**：直接写 `SWCFG4_OPERATOR=opcode` 并启动，当时 opcode
  `0..21` 均为有效算子且全部超时；`22..31` 不启动；`0x210` 只保留低 5 位。
- **时钟与复位**：
  - `PERISOFTRST_CON06`（`0xff3b2a18`）bits 9/10 当前为 0；手动写高再拉低
    可复位 RVE，复位期间版本寄存器读 0，释放后恢复 `0x2021581a`；
  - `PERICLKGATE_CON06`（`0xff3b2818`）bits 9/10 为 0（时钟使能）；
  - `/sys/kernel/debug/clk` 当时显示 `aclk_ive = 396MHz`、
    `hclk_ive = 198MHz`；
  - 手动清零过 `WORK_STA=4`，但后续软复位仍会超时。
- **寄存器变量扫描**：
  - 增大 `SWCFG6_TIMEOUT_THRESH` 仍超时；
  - 扫描 `SWCFG7_DDR_CTRL` 低 14 位及若干高位组合，当时没有组合能产生 AXI；
  - `SWCFG5_CTRL` 带 bit17（如驱动默认 `0x30000`）会超时；不带 bit17 时
    `EN` 保持 1、cycle 持续增加，但当时仍无 AXI、无输出；
  - `SWREG7_SWAP`、`SWREG1_IRQ`/`SWCFG2_IRQ_CTRL`、`SWLTB2_CFG_DONE`/
    `SWLTB3_ENABLE` 先后顺序等测试均未成功；
  - 写全 1 回读掩码：`0x210 -> 0x1f`、`0x224 -> 0x07ff07ff`、
    `0x21c -> 0x031f3737`、`0x214 -> 0x03030000`。
- **firewall / QoS 假设**：当时读到 `FW_DDR_BASE(0xff900000)` 的
  `0x000=0xffff0000`、`0x0f0=0x0000ffff`，OP-TEE 节点为 `disabled`、
  `CONFIG_TEE` 未开，U-Boot `rv1106.c` 只对 NPU/VENC 等写 QoS/shaping；
  没有做任何 firewall/QoS 修改，也没有证实该假设。

### 4.4 为什么 2026-12-24 又能用了？

从代码和仓库历史可以确认：

1. `rve` 驱动源码、`librve.so`、基础内核 `luckfox_rv1106_linux_defconfig`
   以及 `&rve` 使能方式在两次测试之间**完全没有修改**；
2. 当前复测是在重新构建并重新烧写整包、板子重新启动之后进行的；
   当前内核为 `5.10.160 #13`，且 `pd_ref = 0`、`/proc/rve/debug` 全部 `DIS`；
3. 2026-12-22 的排查过程中做过大量直接 `/dev/mem` 寄存器写/组合扫描，
   并出现过超时后的 `pd_ref` 泄漏；旧固件/旧启动状态没有保留下来，无法直接
   回放验证当时究竟是哪一次写入或哪个启动时状态把 RVE 留在了异常状态。

因此当前能给出的可靠结论是：

- **旧文档“本板所有算子永远超时”的结论是错的/已过时**，不能据此禁用 RVE；
- 旧超时是某个旧固件/旧启动状态下的真实现象，但**不是 RVE 在本板的固有限制**，
  也不是通过修改 RVE 驱动/库解决的；重新烧写/重新启动后已无法复现；
- 为降低再次把硬件留在异常状态的风险，不要在做完寄存器扫描后不复位/不重启就
  下“硬件坏”结论，也不要把某一次启动的寄存器状态当成芯片固定行为。

## 5. 调试现场备注与安全注意

- 手动复位 RVE 的方式（**只在明确需要时使用**）：向 CRU `0xff3b2a18`
  （`PERISOFTRST_CON06`）bits 9/10 先写 `0x06000600`（置位复位），
  再写 `0x06000000`（释放）；这可能清除 `WORK_STA=4`，但也可能只复位
  寄存器而不清掉 core 内部异常状态；若怀疑硬件状态异常，最稳妥的是重新上电/
  重刷固件。
- 不要在未确认寄存器含义前盲目写 DDR/SGRF/firewall、`SWCFG7_DDR_CTRL`、
  `SWCFG5_CTRL` 或 CRU 复位寄存器，避免板子无法启动。
- 驱动 `soft reset` 依赖 `SWREG3_IDLE_PRC_STA` bit1；timeout 后该位可能不置位，
  因此内核日志可能出现 `soft reset timeout.`，可以作为旧异常状态的一个信号。
- `/proc/rve/debug` 的 `reg`/`msg`/`time`/`int`/`check`/`stop`/`mon` 都是
  **toggle**（写一次切换，不是显式 set）。调试前先查看当前状态，只对显示为
  `EN` 的项再写对应关键词切回 `DIS`：

  ```sh
  cat /proc/rve/debug          # 查看 REG/MSG/TIME/INT/CHECK/STOP/MONITOR 状态
  echo reg > /proc/rve/debug   # 若 REG 为 EN，再写一次切换为 DIS
  echo msg > /proc/rve/debug   # 若 MSG 为 EN，再写一次切换为 DIS
  echo mon > /proc/rve/debug   # 若 MONITOR 为 EN，再写一次切换为 DIS
  cat /proc/rve/debug          # 确认全部为 DIS
  ```

- 调试 RVE 前后不建议停止 `rk_mpi_uvc`；如确实停止过 UVC app，USB gadget
  可能只剩空配置，可执行 `/etc/init.d/S99uvc restart` 或重新上电恢复 UVC、
  CDC-NCM 和 ADB 复合设备。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
