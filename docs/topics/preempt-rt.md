# RV1106 Linux 5.10 PREEMPT_RT 移植与验证

> **这篇讲什么**：在 RV1106 Linux 5.10 上启用 PREEMPT_RT 的补丁选择、ARM32 单核适配、
> 构建与实测数据。只想用默认非 RT 内核不需要阅读本文。

本文记录在 Luckfox Pico Pro Max（RV1106G3 / 单核 Cortex-A7 / SPI NAND /
Buildroot）上，为现有 Rockchip vendor Linux 5.10.160 内核启用 PREEMPT_RT 的
补丁选择、ARM32 适配、构建结果和板端验证数据。

当前实现只更新内核 `boot` 分区；**没有**执行全量固件烧写，也没有改动板端 rootfs
或 `/oem` 模块。

## 1. 结论摘要

- 选用 Orange Pi 的 Rockchip 适配版 `patch-5.10.180-rt89` 补丁：
  commit `a0ad355f96b28f13720f436a651d45469ed2b583`；
- 该补丁对当前 vendor 5.10.160 源码 **0 reject / 0 failed hunk** 应用，共 411 个文件；
- 额外补 2 个 ARM32/单核适配点后，Pro Max 配置可成功编译 `zImage`、`Image.gz`、
  DTB、`boot.img`；
- 已通过板端在线更新只写 `boot` 分区（`/dev/mtd3`）并启动成功：
  - `uname -a`：`Linux luckfox 5.10.160-rt89 #7 PREEMPT_RT ... armv7l`
  - `/sys/kernel/realtime`：`1`
  - 启动日志未出现 `scheduling while atomic`、RT 锁/死锁、`BUG:`、`WARNING:`、
    `Call trace` 等 RT 相关异常；
  - ALSA 声卡 `rv-acodec` 正常注册；
  - 简单 `SCHED_FIFO` 1 ms 周期唤醒测试：RT 最大抖动约 32~44 us；相同测试在旧非 RT
    5.10.160 内核为 848~1387 us；
  - `fluidsynth_rt` 在真实 `hw:CARD=rvacodec,DEV=0` 上完整播放重负载
    `1812_Overture.mid`（默认 polyphony 64）：0 XRUN、CPU 63.7%、音频 63.701 s /
    wall 63.712 s；详见 [FluidSynth 实时合成器](fluidsynth-rt.md)。

当前仍待验证：

- `/oem/usr/ko/` 里现有的 41 个 `*.ko` 仍是旧内核 `5.10.160` 构建的，vermagic
  不匹配新内核 `5.10.160-rt89`，尚未重建/更新；本次启动测试未依赖这些模块；
- 摄像头/ISP/NPU/RGA/RVE/rockit、Wi-Fi 等 vendor 驱动在 RT 下的运行和延迟；
- ALSA 录音/播放、UVC、AINR/USB 声卡在负载下的 RT 抖动和长时间稳定性；
- FIQ debugger 与 RT 调度共存的硬实时影响（当前保留 `ttyFIQ0` 控制台）。

## 2. 补丁来源与选择依据

### 2.1 直接使用官方 RT 补丁的问题

当前 vendor 内核 Makefile 仍是 `5.10.160`，但含有 Rockchip/Android 定制回移。
实测用 kernel.org 官方 `patch-5.10.180-rt89.patch.xz` 直接对 vendor 源码
`patch --dry-run`，有 **54 处 hunk FAILED**，并存在文件路径差异
（例如官方补丁针对 `kernel/futex/core.c`，vendor 是 `kernel/futex.c`）。
官方 `5.10.162-rt78` 之前实测也有 19 个 reject 文件，主要集中在
`kernel/sched/core.c`、`kernel/printk/printk.c`、`kernel/softirq.c`、
`kernel/locking/rtmutex.c`、`mm/page_alloc.c`、`mm/slub.c`、`include/linux/sched.h`
等 vendor 已有定制的核心文件。

### 2.2 实际采用的补丁

采用 Orange Pi `linux-orangepi` 的 commit：

- 仓库：<https://github.com/orangepi-xunlong/linux-orangepi>
- 分支：`orange-pi-5.10-rk35xx-rt`
- commit：`a0ad355f96b28f13720f436a651d45469ed2b583`
  （2025-04-07，`patch-5.10.180-rt89.patch on rockchip base cae91899b67b`）
- 父提交：`b0002e2962bd804bcc30929d31d9e54b513fd787`
- 规模：411 个文件，改动 14333 行（+9102 / -5231）

已作为项目 patch 加入：

```text
project/solutions/audio_rt/kernel/patches/0002-preempt-rt-5.10.180-rt89-rockchip.patch
sha256 d05ffab73197801b0f541f5e8f3b69ee5b2747842721040382b195e6f4658248
```

它相当于 `patch-5.10.180-rt89` 针对 Rockchip vendor 树做了 rebase，差异包括：

- `drivers/soc/rockchip/fiq_debugger/fiq_debugger.c`：适配 RT 修改后的 kmsg dump
  API（`kmsg_dumper_iter` / `kmsg_dump_rewind` / `kmsg_dump_get_line`）；
- `include/asm-generic/bug.h`、`include/net/sock.h`、
  `include/trace/hooks/dtask.h`：适配 vendor Android hooks/结构体；
- `kernel/futex.c`：对应官方补丁的 futex 部分，适配 vendor 的路径。

Orange Pi 的后续修复 commit `b38c1f2c911074c1775a65ae65ca6e02d554fadd`
（arm64 pgtable/fpsimd + `cpufreq_interactive`/`cpufreq_times`）未纳入：
当前 RV1106 是 ARM32 单核，`CONFIG_CPU_FREQ_TIMES` 关闭且未启用
`CPU_FREQ_INTERACTIVE`，这些文件不参与编译。未来若移植到 ARM64 或开启这些
配置，应重新评估是否合入。

### 2.3 版本基线说明

`localversion-rt` 写入 `-rt89`，Makefile 的 `SUBLEVEL` 仍是 160，因此 UTS 版本为
`5.10.160-rt89`。这实际是“Rockchip vendor 5.10.160 源码 + 5.10.180-rt89 的
Rockchip 适配补丁”，存在跨 stable 小版本的版本偏移。Orange Pi 本身也是在同一
vendor 5.10.160 树上应用该补丁；目前编译与基本启动通过，但后续仍应通过模块和
外设测试确认没有依赖 5.10.161-180 中缺失的 stable 修复。

## 3. ARM32 / 单核适配

在 Pro Max 的 `!CONFIG_SMP`、`!CONFIG_HOTPLUG_CPU` 配置下，RT 补丁暴露两处
vendor 驱动编译问题。项目 patch：

```text
project/solutions/audio_rt/kernel/patches/0003-arm32-rv1106-preempt-rt-fixes.patch
sha256 9292e5ec402c91de58ce0d0796392459e8b9dbee6b72cac66e8972e553c09595
```

### 3.1 `rockchip_system_monitor.c` 未使用 mutex

`cpu_on_off_mutex` 仅在 `rockchip_system_monitor_cpu_on_off()` 的
`#ifdef CONFIG_HOTPLUG_CPU` 代码块中使用。非 RT 内核的 `DEFINE_MUTEX` 初始化
包含自引用，未触发 `-Wunused-variable`；RT 的 mutex 定义改变了初始化形式，
单核无热插拔配置下触发 `-Werror=unused-variable` 编译失败。

修复：用 `#ifdef CONFIG_HOTPLUG_CPU` 包住定义。

### 3.2 `rockchip-cpufreq.c` 在 !SMP 下引用 `wake_up_if_idle`

`wake_up_if_idle()` 在 `kernel/sched/core.c` 中位于 `#ifdef CONFIG_SMP` 内；
RV1106 单核配置下没有该符号。RT 配置启用 `CONFIG_DEBUG_PREEMPT` 后，编译器
不再把 `for_each_cpu()` 下对它的调用消除，导致链接：
`undefined reference to wake_up_if_idle`。

修复：用 `#ifdef CONFIG_SMP` 包住唤醒其他 idle CPU 的代码块；单核下本来也不存在
远端 idle CPU。

## 4. 内核配置

使用 `audio_rt` solution 的 fragment：

```text
project/solutions/audio_rt/kernel/config/rv1106-preempt-rt.config
```

内容：

```conf
CONFIG_EXPERT=y
# CONFIG_PREEMPT_NONE is not set
# CONFIG_PREEMPT_VOLUNTARY is not set
# CONFIG_PREEMPT is not set
CONFIG_PREEMPT_RT=y

CONFIG_HZ_1000=y
CONFIG_HZ_PERIODIC=y
CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y
```

在 Pro Max AudioRT target 中通过 solution 启用：

```bash
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifibt wifi
load_solution audio_rt
```

对应 BoardConfig：

```text
project/targets/BoardConfig-pro-max-nand-audio-rt.mk
```

生效后的关键配置：

```text
CONFIG_ARCH_SUPPORTS_RT=y
CONFIG_EXPERT=y
CONFIG_PREEMPT_RT=y
CONFIG_PREEMPTION=y
CONFIG_PREEMPT_LAZY=y
CONFIG_PREEMPT_COUNT=y
CONFIG_DEBUG_PREEMPT=y
CONFIG_POSIX_CPU_TIMERS_TASK_WORK=y
CONFIG_TREE_RCU=y
CONFIG_PREEMPT_RCU=y
CONFIG_RCU_BOOST=y
CONFIG_HZ=1000
CONFIG_HZ_PERIODIC=y
CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y
CONFIG_FIQ_DEBUGGER=y
CONFIG_RK_CONSOLE_THREAD=y
CONFIG_SND_SEQUENCER=y
```

说明：

- ARM 的 `ARCH_SUPPORTS_RT` 由
  `select ARCH_SUPPORTS_RT if HAVE_POSIX_CPU_TIMERS_TASK_WORK` 自动满足，不需要
  额外改 `arch/arm/Kconfig`；
- RT 配置下 ARM 自动关闭 `JUMP_LABEL`（`select HAVE_ARCH_JUMP_LABEL ... if !PREEMPT_RT`），
  这是 RT 补丁的预期行为；
- `HZ_1000` + `HZ_PERIODIC` + `performance` 是按低延迟优先选择的；如果更关注
  功耗/温度，可在首轮验证后回退到 `HZ_100`/`NO_HZ_IDLE`/`ondemand` 再测延迟；
- `CONFIG_SND_SEQUENCER=y` 提供 `/dev/snd/seq`，供 `fluidsynth_rt` 的实时 MIDI
  sequencer 输入使用（`aplaymidi -p 128:0` 实测通过）；
- 当前板子启动参数是 `console=ttyFIQ0`，FIQ debugger 是实际串口控制台，所以暂时
  保留 `CONFIG_FIQ_DEBUGGER=y`；`CONFIG_RK_CONSOLE_THREAD=y` 把普通 printk 输出
  交给 `kconsole` 线程，避免在 RT 上直接长时间占用 console 锁。FIQ handler 本身
  仍不经过 RT 线程化，是后续硬实时评估项；
- 若未来改成禁用 FIQ debugger，需同时处理 `console=ttyFIQ0` 和 UART2 节点/console
  配置；当前代码在 FIQ 模式下会走 FIQ glue，而在 IRQ 模式 + `NO_GKI` 下会走
  `request_nmi()` 路径，后者会在 NMI 上下文访问非 raw 锁，不建议在未调整代码时
  直接切换。

## 5. 构建与实测结果

### 5.1 编译

执行：

```bash
./build.sh kernel
```

结果：

- 3 个项目 patch 按 `0001 -> 0002 -> 0003` 顺序应用，无 reject；
- 生成 `output/image/boot.img`（3.7M，FIT，包含内核、DTB、resource）；
- 内核镜像为 `Linux version 5.10.160-rt89 #7 PREEMPT_RT`；
- 另在隔离探测树中用同一补丁验证过 `make zImage Image.gz`、`make modules`
  （27 个 in-tree `.ko`）以及项目 DTB 编译，全部通过。

### 5.2 仅更新 boot 分区

为避免全量烧写，使用现有在线内核更新脚本（只擦写 raw MTD `boot` 分区）：

```bash
./build.sh kernel
BOARD_PASSWORD=luckfox ./project/scripts/debug/update-kernel.sh --yes --reboot
```

脚本流程：上传 `boot.img` → 校验 → `nanddump` 备份当前 boot 到
`output/debug-backups/` → `flash_erase /dev/mtd3` →
`nandwrite -p /dev/mtd3 boot.img` → 回读 sha256 校验 → 重启。

本次测试的 `boot.img`：

```text
sha256 7499e88d79abaf48ef19b1f871787e211f5548805e5680adcf791e2edb11c710
```

备份文件：

```text
output/debug-backups/boot-pre-rt-5.10.160.img
output/debug-backups/SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC-boot-20261222-194739.img
```

回退（仍只写 boot 分区）：

```bash
# 板子正常运行、SSH 可达时
./project/scripts/debug/update-kernel.sh \
  --image output/debug-backups/boot-pre-rt-5.10.160.img --yes --reboot

# 板子无法启动时：手动进入 BOOT/Loader 模式后
./rkflash.sh boot output/debug-backups/boot-pre-rt-5.10.160.img
```

> 不要因为只更新内核而执行 `./rkflash.sh update` 或重新烧写 rootfs/oem；
> 本次测试只写了 `/dev/mtd3`。

### 5.3 板端验证

启动后通过 USB CDC-NCM `172.32.0.93` 检查：

```text
Linux luckfox 5.10.160-rt89 #7 PREEMPT_RT ...
/sys/kernel/realtime = 1
```

- 启动日志中未出现 RT 相关 `BUG`、`WARNING`、`scheduling while atomic`、
  `Call trace`、`rtmutex` 异常；
- ALSA 声卡正常：
  ```text
  0 [rvacodec]: rv-acodec - rv-acodec
  00-00: ffae0000.i2s-rv1106-hifi ff480000.acodec-0 : playback 1 : capture 1
  ```
- 当前没有自动加载 `/oem` 模块（`lsmod` 为空），所以旧模块 vermagic 不匹配没有
  影响基本启动和内置声卡；
- 简单用户态调度抖动测试（`SCHED_FIFO 80`，1 ms 周期，5000 次）：

| 场景 | min | avg | max | >100 us | >500 us |
| --- | --- | --- | --- | --- | --- |
| 空载 | 4 us | 5 us | 35 us | 0 | 0 |
| 2 个普通优先级 CPU 忙循环 | 5 us | 7 us | 32 us | 0 | 0 |

该测试只验证了线程唤醒调度路径，未覆盖 USB/ISP/音频 DMA 负载、串口大量输出、
NPU/摄像头或长时间压力测试。

### 5.4 合入 DWC3 补丁后的 RT 内核复测（`#11`）

在 `0001`~`0005` 全部合入后，按当时的临时 RT BoardConfig（启用
`rv1106-preempt-rt.config`）重新构建并验证 RT 内核（现已拆分为 `audio_rt`
solution 的独立目标，公共 DWC3 补丁仍在 `project/patches/linux/5.10.160/`）：

```text
Linux luckfox 5.10.160-rt89 #11 PREEMPT_RT ...
/sys/kernel/realtime = 1
```

- RT 内核本身启动正常，eth0、USB CDC-NCM、ADB 正常；
- 连续 5 次 `uvc-ncm-adb ↔ ncm-adb` gadget 切换成功；
- `dmesg` 未出现 `scheduling while atomic`、`rtmutex`、`WARNING`、`oops`；
- 说明 `0004`/`0005` DWC3 补丁在 RT 配置下可以正常编译、运行。

此时摄像头/UVC 应用无法启动，原因不是 RT 内核或 DWC3，而是 `/oem/usr/ko/`
仍是旧的非 RT 预编译模块：

```text
luckfox-kmod: module vermagic does not match running kernel 5.10.160-rt89
(/oem/usr/ko/sc3336.ko)
```

`lsmod` 为空；启动 `rk_mpi_uvc` 后日志为：

```text
rkaiq: open device() failed
CAMHW:E:failed to open dev ()
CAMHW:E:camerainfo of not fount!
```

即 RT 内核下缺少匹配的 `sc3336`、`video_rkisp`、`video_rkcif`、`rknpu`、
`rga3`、`mpp_vcodec`、`rockit` 等模块，无法创建 `/dev/mpi` 和 ISP/摄像头设备；
UVC gadget 因此保持 deactivated 状态。本次已把板子恢复为可用的非 RT
`5.10.160 #10`（模块、ADB、NCM 正常）；RT `#11` 的 boot 备份位于
`output/debug-backups/SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC-boot-20261222-233107.img`。

## 6. Solution 化后的复现与后续验证

当前默认 `BoardConfig-pro-max-nand-uvc.mk` 已改为 `load_solution uvc`（非 RT），RT 方案使用独立
`BoardConfig-pro-max-nand-audio-rt.mk`（`load_solution audio_rt`）。RT solution 构建时会先应用
公共 DWC3 patch，再应用 RT patch `0002`/`0003` 和 RT fragment；已用该目标编译出
`5.10.160-rt89 PREEMPT_RT` 内核并确认配置生效。

当前板端仍运行非 RT `5.10.160 #10`（模块、ADB、NCM 正常）；RT `#11` 只更新内核时
会出现上述 vermagic 不匹配。`/oem/usr/ko/` 中 41 个模块仍是旧 `5.10.160` 构建产物。
启用 RT 后需要使用摄像头、ISP、RGA/RVE、NPU（AINR）或 rockit 时，必须用同一 RT
内核配置重建所有内核模块（尤其是 out-of-tree 的 `rockit.ko`/`mpp_vcodec.ko`），并
更新 `/oem`（仍不必整包重刷）：

```bash
# 重新编译 RT 方案内核 + in-tree/out-of-tree 模块
./build.sh --board BoardConfig-pro-max-nand-audio-rt.mk driver
# 重新生成 stage/oem 等打包产物（不烧写）
./build.sh --board BoardConfig-pro-max-nand-audio-rt.mk firmware
# 只把新的 /oem 文件级同步到板端（或者只烧 oem 分区）
./project/scripts/debug/update-rootfs.sh --oem-only --reboot
```

后续验证重点：

1. `./build.sh modules`（或 `driver`）：确认 `sysdrv/drv_ko` 下 rockit、MPP、Wi-Fi、rknpu 等
   out-of-tree 模块在 RT 配置下能编译，记录任何需要 raw spinlock/线程化 IRQ
   适配的驱动；
2. 加载新模块后测试摄像头 UVC、ISP/MPP、RGA/RVE、NPU/AINR 是否报
   `scheduling while atomic`/RT 锁异常或时序异常；
3. 内部 ACodec 上 `fluidsynth_rt` 1812 重负载与 CPU 忙循环对照已完成（见
   [FluidSynth 实时合成器](fluidsynth-rt.md)）；外部 I2S DAC / USB 声卡、录音链路和
   摄像头/NPU 并发负载仍待测；
4. 评估 FIQ 控制台、串口日志量、`HZ_PERIODIC`/`performance` 对功耗温度的影响；
5. 若要长期作为默认内核，评审补丁体积（411 个文件）和后续升级到更新 RT 版本
   的维护成本。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
