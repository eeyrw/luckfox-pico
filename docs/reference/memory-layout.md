# 内存布局：为什么 256 MiB 板子 `htop` 只看到约 180 MiB

适用示例：Luckfox Pico Pro Max（RV1106 / 256 MiB DRAM / SPI NAND / Buildroot / UVC）。

这不是内存识别错误，也不是固件“少了一半内存”。**256 MiB 是芯片物理 DRAM，
`MemTotal` 是内核交给普通 Linux 内存管理器的可用内存**，两者之间包含固定预留。

## 1. 实测数据

在板端执行：

```bash
grep -E '^(MemTotal|MemFree|MemAvailable|CmaTotal|CmaAllocated|CmaReleased|CmaFree):' /proc/meminfo
tr ' ' '\n' < /proc/cmdline | grep rk_dma_heap_cma
grep -E 'System RAM|Kernel code|Kernel data' /proc/iomem
```

当前 Pro Max UVC 固件的典型结果：

```text
MemTotal:         184528 kB   ≈ 180.2 MiB
MemAvailable:     ~151000 kB  ≈ 147 MiB（随运行状态变化）
CmaTotal:          67584 kB   = 66.0 MiB
CmaAllocated:      ~5192 kB   ≈ 5.1 MiB（当前相机链路实际占用）
```

`/proc/cmdline` 中会看到：

```text
rk_dma_heap_cma=66M
```

## 2. 256 MiB 怎么变成 180 MiB

| 项目 | 大小 | 说明 |
| --- | --- | --- |
| 物理 DRAM | 256 MiB | 芯片/板级实际 DRAM |
| Rockchip DMA Heap CMA 预留 | **66 MiB** | `rk_dma_heap_cma=66M`，预留给摄像头 ISP/MPP/VENC/RKNPU 等需要物理连续内存的模块 |
| 内核镜像与早期内存 | **约 9.8 MiB** | 内核 code/data（`/proc/iomem` 可见约 7.3 MiB）及 memblock/DTB/页表等早期预留 |
| 普通 Linux 可用内存 `MemTotal` | **约 180.2 MiB** | 256 - 66 - 9.8 ≈ 180.2 MiB |

### 为什么 `CmaReleased` 看起来很大，但 `htop` 还是 180M？

当前内核固定开启：

```text
CONFIG_CMA_INACTIVE=y
```

在这个 vendor 内核里，CMA 区域不会激活交给系统 buddy 分配器，普通进程/页缓存不能借用
这块内存；它只供 Rockchip DMA Heap/媒体驱动使用。因此：

- `CmaTotal = 66 MiB` 会从普通 `MemTotal` 中扣除；
- `CmaAllocated` 是相机链路当前占用；
- `CmaReleased` 是 vendor 内核的统计字段，**不代表普通系统内存可用**；
- `htop` 显示的“总量”来自 `MemTotal`，约 180 MiB 是正常的。

## 3. 66 MiB 是从哪里来的

配置链路：

```text
project/boards/rv1106/luckfox-pico-pro-max/board.mk
    RK_BOOTARGS_CMA_SIZE="66M"
        │
        ▼
project/scripts/lib/partitions.sh
    SYS_BOOTARGS 追加 rk_dma_heap_cma=66M
        │
        ▼
output/boards/<board-id>/image/.env.txt / env.img
        │
        ▼
板端 /proc/cmdline: rk_dma_heap_cma=66M
        │
        ▼
内核 early_param("rk_dma_heap_cma") 调用 rk_dma_heap_cma_setup()
    cma_declare_contiguous(..., "rk-dma-heap-cma", ...)
```

相关实现位于：

- `project/boards/rv1106/luckfox-pico-pro-max/board.mk`
- `project/scripts/lib/partitions.sh`
- `sysdrv/source/kernel/drivers/dma-buf/rk_heaps/rk-dma-cma.c`
- `sysdrv/source/kernel/mm/cma.c`
- `sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig`
  （`CONFIG_CMA_INACTIVE=y`）

其他板型的 `RK_BOOTARGS_CMA_SIZE` 不同（例如部分板为 24M/1M，Zero 为 100M），所以不同
target 的 `MemTotal` 也不一样，不要把 Pro Max 的 180M 当成所有板子的固定值。

## 4. 如果确实想增加普通系统内存

优先调整板级配置，而不是手改 `.env.txt` 或 `env.img`：

1. 修改 `project/boards/<soc>/<board>/board.mk` 的 `RK_BOOTARGS_CMA_SIZE`，例如把 Pro Max
   的 `66M` 改小；
2. 重新构建并烧写：
   ```bash
   ./build.sh --board BoardConfig-pro-max-nand-uvc.mk all
   ./rkflash.sh update
   ```
3. 重新查看：
   ```bash
   grep -E '^(MemTotal|MemAvailable|CmaTotal|CmaAllocated|CmaReleased|CmaFree):' /proc/meminfo
   ```
   同时确认 `/proc/cmdline` 的 `rk_dma_heap_cma=` 已变化。

注意：

- 改小 CMA 会减少摄像头/ISP/VENC/RKNPU 可用的连续物理内存，可能导致高分辨率 UVC
  （尤其 1080p/H265、人脸检测/OSD、多路流）分配失败或掉帧；改完必须做实际推流压测。
- 当前 `CONFIG_CMA_INACTIVE=y` 是 vendor 内核行为；不建议只为了增加 `htop` 数字就贸然
  关闭它，先确认媒体驱动、DMA Heap 和相机链路是否仍稳定。
- `MemFree`/`MemAvailable` 是运行期当前状态，会随应用、page cache、相机缓冲而波动；
  判断硬件最大普通内存看 `MemTotal`。
- 内存如何配合 ISP/VENC/RVE/NPU/OSD 使用，见
  [SoC 加速器选型与最佳实践](soc-acceleration-best-practices.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
