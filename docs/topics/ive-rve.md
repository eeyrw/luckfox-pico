# RKIVE / RVE 调研与超时排查记录

> **这篇讲什么**：RV1106 RKIVE/RVE 硬件与驱动接口的调研记录，以及当前所有任务超时
> 问题的排查过程和结论。需要摄像头/图像处理背景时先看
> [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)。

本文记录 2026-12 对 RV1106G3（Luckfox Pico Pro Max）上 **RKIVE / RVE**
（Rockchip Intelligent Video Engine，硬件节点 `rve@ffad0000`）的调研、
用户态/内核接口整理，以及本轮 RVE 任务全部超时问题的排查过程与结论。

结论先行：

- RV1106 的 IVE 硬件在官方文档里叫 **RKIVE**，Linux 设备节点是 `/dev/rve`，
  驱动和库名使用 `rve`。
- 当前这块 RV1106G3 板子上，RVE 寄存器可读写、版本可读、时钟/复位/中断
  框架正常，但 **所有有效算子（opcode 0..21）都会在约 34ms 后报 timeout**，
  core 在计数、没有任何 AXI 读写事务、最终也不产生完成中断。
- 已排除时钟未开、复位未释放、物理地址非法、缓存一致性、地址越界、
  DDR/QoS 明显配置错误、用户态库与驱动接口不匹配等常见原因；根因仍未定位。
- **当前不能把 RVE 当作可用的加速路径**。需要图像处理时：
  - 基础画质/亮度/对比度/降噪/锐化/灰度等仍走 ISP/RKAIQ；
  - 缩放/旋转/叠加走 RGA / VPSS / RGN；
  - SAD 等小算子可以用 CPU NEON（例如 4reel 的 `depth.c` 已从 RVE 改回 CPU SAD）。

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
    `sample_comm_rve.c`/`sample_comm_rve.h`、`sample_rve_mem.c` 等）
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

板级 DTS/overlay 会打开该节点。注意：当前节点没有 `resets` 属性，
驱动 probe 里也没有做 reset 控制，只有时钟、IRQ 和 MMIO 映射。

驱动文件：

- `rve_drv.c`：`/dev/rve` 的 ioctl、IRQ handler、probe 和时钟控制；
- `rve_job.c`：job 排队/提交、同步等待超时、`rve_job_done()`；
- `rve_reg.c`：寄存器写入、软复位、版本读取、monitor 信息；
- `include/rve_reg.h`：寄存器偏移定义。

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
| `0x294/0x298/0x29c` | monitor rd/wr bandwidth、cycle | 运行时 rd/wr 为 0，cycle 会涨到阈值附近 |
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

内核模块与上游/其他分支对比：

- 本地 `rve` 驱动与 Luckfox 分支 `824b817f` 一致；
- 与上游 `77168c8d/6.1` 相比只有 timeout 常量和 `close_fd` 差异；
- 没有找到现成修复或与当前症状对应的补丁。

## 3. 超时现象与实测结果

### 3.1 复现方式

以下路径都复现相同现象：

1. Luckfox 自带 rve sample（`rk_rve_sample_test`）；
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

`/proc/rve/scheduler_status` 里 `total_int_cnt=0`，未观察到 RVE 完成中断。
`pd_ref` 在失败任务后会泄漏增长（曾见 4），说明错误路径的电源/时钟引用
释放也不干净。

### 3.2 手动直接寄存器测试

绕过整个内核 job 流程，直接通过 `/dev/mem` 映射 `0xffad0000`：

- 复位默认值：`0x214=0`、`0x278=0x00030000`、`0x21c=0x011f0000`；
- 写 `SWCFG0_EN=1` 后，`SWREG6_WORK_STA` 约 **33.7ms** 后变成 `0x4`
  （timeout error），同时 `SWCFG0_EN` 自动清零；
- monitor `0x29c` cycle 计数一直涨到约 `0xcb73e4`，略超阈值
  `0xcb7355`，说明 core 内部状态机确实在运行/计数；
- 但 `PERI_GRF_BIU_STATUS1`（`0xff00009c`）bits 10/11
  （IVE RD/WR nopendingtrans）始终为 1，monitor rd/wr bandwidth 为 0，
  说明 **RVE 从未发出任何 AXI 读写事务**。

也就是说：问题发生在 core 执行到访存之前或访存发起阶段，不是 DDR 带宽、
缓存一致性或目标地址越界导致的“算得慢”。

### 3.3 地址与内存验证

- 低物理地址（FDT 区 `0xc04000` / `0xc06000`）与 `librockit`
  分配的 `0xc302000` 都超时；
- 通过 `/dev/mem` 读写 `librockit` 返回的物理页内容正常，说明 MMZ/物理
  地址映射本身有效；
- `rve_set_reg()` 读取用户态回传的 58 个寄存器值也正确（曾开
  `/proc/rve/debug` 的 `REG` 日志确认）。

### 3.4 opcode 扫描

直接写 `SWCFG4_OPERATOR=opcode` 并启动，扫描 0..39：

- opcode `0..21` 均为有效算子，全部超时；
- opcode `22..31` 不启动（`WORK_STA=0`、`EN=0`）；
- 确认 `0x210` 只保留低 5 位 operator 字段。

没有观察到“某一个算子能过、其他不行”的情况，说明不是某个算子配置问题。

### 3.5 时钟与复位

复位/时钟寄存器读取结果（Linux 正常运行态）：

- CRU `PERISOFTRST_CON06`（调试脚本用 `0xff3b2a18`）bits 9/10：
  当前值 0；手动写高再拉低可复位 RVE，复位期间版本寄存器读 0，
  释放后恢复 `0x2021581a`；
- `PERICLKGATE_CON06` 中 `hclk_ive`/`aclk_ive` 门控位（脚本读
  `0xff3b2818`，bits 9/10）均为 0，即时钟使能；该寄存器读出
  `0x8806`，仅 bits 0/1/2/11/15 置位；
- `/sys/kernel/debug/clk`：
  - `aclk_ive = 396MHz`（parent `aclk_peri_root`）；
  - `hclk_ive = 198MHz`；
  - `aclk_peri_root` 和 `clk_400m_src` 都是 396MHz，`clk_300m_src` 297MHz；
  - 时钟 `enable_count` 约 11，符合多次测试/驱动持有；
- CRU 复位寄存器 `0xff3b0a18`/`0xff3b2a18` 当前读 0，说明没有处于复位态。

### 3.6 变量扫描

为避免遗漏配置项，手工测试了多种寄存器组合，均未成功：

- `SWCFG6_TIMEOUT_THRESH` 增大：保持 `EN=1` 但不产生 AXI，也不完成；
- `SWREG1_IRQ` / `SWCFG2_IRQ_CTRL`：不同写值无改善；
- `SWCFG7_DDR_CTRL`：
  - 驱动默认 `0x011f0000` 与 `0x001f0001`；
  - 对低 14 位所有 bit 组合 × 若干高位组合做了扫描，
    无任何组合能让 `WORK_STA != 4` 或产生 AXI；
- `SWCFG5_CTRL` 的 bit16/17/24/25 组合：
  - 带 bit17（如驱动默认 `0x30000`）会超时；
  - 不带 bit17 时 `EN` 保持 1、cycle 持续增加，但依然无 AXI、无输出；
- `SWREG7_SWAP` 各 bit/组合无效；
- `SWCFG0_EN` 仅 bit0 有效，其他位无帮助；
- 寄存器写全 1 回读可看出掩码：
  - `0x210 -> 0x1f`
  - `0x224 -> 0x07ff07ff`
  - `0x21c -> 0x031f3737`
  - `0x214 -> 0x03030000`
- 最小化启动（只写 CFG 区、不写 SYS/LTB、不清 `WORK_STA`）也超时；
- `SWLTB2_CFG_DONE`/`SWLTB3_ENABLE` 各种先后顺序都未产生有效计算。

### 3.7 可能方向：firewall / QoS

目前只能列为待验证假设，**没有修改**：

- OP-TEE RV1106 firewall 布局（网上资料）：
  - `FW_DDR_BASE = 0xff900000`
  - RGN `0x000..0x03c`
  - MST `0x040..0x06c`
  - CON `0x0f0`
- 本板 `/proc/device-tree/firmware/optee/status` 为 `disabled`，
  内核 `CONFIG_TEE` 未开；
- 板端读 `FW_DDR`：`0x000=0xffff0000`，MST 区域全 0，
  `0x0f0=0x0000ffff`；含义未完全确认；
- U-Boot `rv1106.c` 只对 NPU/VENC 写 QoS/shaping，并在一些初始化里写
  `FW_DDR_MST3=0`；Ive 相关 QOS/Shaping 地址虽有定义，但板端读取非零默认值，
  未发现明显异常；
- 不排除硬件 core 版本与当前 `librve`/驱动初始化序列不匹配、
  缺少某个未文档化的 firepower/BIU/MMU 初始化、或芯片个体/固件配置问题。

## 4. 当前可用结论

- RVE 在板端**不可用**：所有有效算子都在访存发起前/发起时卡住并报
  timeout，不能用于 UVC 实时处理。
- 如果后续 UVC 需要 SAD/直方图/滤波等，优先选择：
  - ISP/RKAIQ（画质类）；
  - RGA（缩放/旋转/合成/格式转换）；
  - CPU NEON / 降分辨率处理（轻量算子）。
- 后续若要继续定位 RVE，建议方向：
  1. 获取 RV1106 TRM Part2 或 RKIVE 寄存器/初始化章节，确认
     `SWCFG7_DDR_CTRL`、`SWCFG5_CTRL`、LTB/MMU、BIU 是否需要额外初始化；
  2. 对比真实能跑 RVE 的 RV1106/RV1103 板子，读同一组寄存器做 diff
     （尤其 `0x21c`、`0x278`、`0x300+` MMU、CRU/GRF/QoS/firewall）；
  3. 验证 firewall MST 位是否需要在 U-Boot 阶段放开，或是否存在
     非 OP-TEE 的访问控制；
  4. 用最小 C 程序只做 `open(/dev/rve)` + 单算子 ioctl，配合
     `/proc/rve/debug` 进一步对比驱动和 librve 写入序列；
  5. 不要在未确认寄存器含义前盲目写 DDR/SGRF/firewall，避免板子无法启动。

## 5. 调试现场备注

- 本轮调试脚本均在板端 `/tmp` 和主机 `/tmp`，未加入仓库；
- 手动复位 RVE 的方式：向 CRU `0xff3b2a18`（`PERISOFTRST_CON06`）bits 9/10
  先写 `0x06000600`（置位复位），再写 `0x06000000`（释放），可清除
  `WORK_STA=4`；
- 驱动 `soft reset` 依赖 `SWREG3_IDLE_PRC_STA` bit1，但 timeout 后该位不置位，
  因此内核日志会继续打印 `soft reset timeout`；
- 测试期间开过 `/proc/rve/debug` 的 `REG`/`MSG` 日志，调试完应恢复关闭；
  注意该接口的 `reg`/`msg` 是 **toggle**（切换）而不是显式 set，写未知内容会
  被忽略。应先用 `cat /proc/rve/debug` 确认当前状态，仅对显示为 `EN` 的项
  再写对应关键词切回 `DIS`：
  ```sh
  cat /proc/rve/debug          # 查看 REG / MSG / TIME / INT / CHECK / STOP / MONITOR 状态
  echo reg > /proc/rve/debug   # 若 REG 为 EN，再写一次切换为 DIS
  echo msg > /proc/rve/debug   # 若 MSG 为 EN，再写一次切换为 DIS
  cat /proc/rve/debug          # 确认全部为 DIS（或仅保留需要的项）
  ```
- 调试 RVE 前后如果停止过 `uvc_tiny`，USB gadget 可能只剩空配置，
  UDC 会报 `Config b/1 of rockchip needs at least one function`；
  恢复方式：
  ```sh
  export BOARD_PASSWORD=luckfox BOARD_HOST=192.168.10.93
  ./project/scripts/debug/app.sh uvc_tiny run
  ```

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
