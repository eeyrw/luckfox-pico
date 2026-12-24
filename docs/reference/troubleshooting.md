# 常见问题与排错

这里记录 Luckfox Pico SDK（RV1106 / SPI NAND / Buildroot + GCC 8.3 uClibc 工具链）
开发中常见的报错、现象和根因，帮你先定位问题，再决定去看哪篇详细文档。
当前用法以 [构建流程详解](build-flow.md)、[配置系统入门](../customization/configuration.md) 和
[板级移植指南](../customization/porting-new-board.md) 为准。

> **新手先做三件事**：
> 1. 确认命令是在**宿主机仓库根目录**执行的，并且目标 target 选对（`./build.sh info`）；
> 2. 如果 `firmware` 报 stage stamp/配置原因，不要绕过：按提示重建报错的那个阶段；
> 3. 记录**原始报错全文**和对应命令，再按下面的索引查。

## 0. 按现象快速定位

| 你看到的现象 | 先看章节 / 文档 |
| --- | --- |
| 工具链找不到、宿主机依赖缺失 | [编译与烧写：检查环境](../getting-started/build-and-flash.md#2-检查宿主机环境)、本文第 1/4/16 节 |
| Buildroot 包编译失败或配置项过期 | [修改 Buildroot 配置](../customization/buildroot-config.md)、本文第 1/2/9 节 |
| 改了 DTS/配置但固件里没生效 | [检查最终设备树与配置](../getting-started/inspect-build-output.md)、本文第 5/12 节 |
| 想确认最终 DTB/启动参数/rootfs 是否用了旧产物 | [检查最终设备树与配置](../getting-started/inspect-build-output.md)、本文第 12/16 节 |
| atbm WiFi 驱动编译长时间“卡死” | 本文第 6 节 |
| 编译日志里有大量并行/CMake 警告 | 本文第 9/10 节 |
| 内核镜像阶段提示缺少 `mkimage` | 本文第 11 节 |
| SPI NAND 上 UBIFS 只读/IO 错误/SFC timeout | 本文第 13 节 |
| UVC 画面发暗、重复启停后 ISP 异常 | [UVC 应用试跑指南](../topics/uvc-app.md#5-图像发暗--噪点大--颜色异常)、本文第 14 节 |
| UVC/ADB 热切换、DWC3 卡死、RGN OSD 异常 | 本文第 15 节 |
| WebRTC 页面无画面、USB UVC 只有 5/15fps、RVE 统计在 WebRTC 下不显示 | [WebRTC 浏览器实时摄像头](../topics/webrtc-camera.md)、本文第 18 节 |
| `clean` 后状态异常、stage stamp/输出目录混乱 | 本文第 12/16 节、[在线调试与更新](../getting-started/debug-update.md) |
| 板子标称 256M，`htop` 只看到约 180M | [内存布局与 CMA 预留](memory-layout.md)、本文第 1 节 |

## 1. Buildroot 版本与 GCC 8.3 工具链兼容性

- 当前固定 **Buildroot 2025.02.21 LTS** + 外部
  `arm-rockchip830-linux-uclibcgnueabihf`（uClibc），不切换 glibc/musl。
- 不要盲目升级 Buildroot 或逐个修第三方包；先确认包与 GCC 8.3/uClibc 是否兼容。
- 更新 defconfig 留意废弃配置项，例如 `BR2_PACKAGE_DBUS_TRIGGERD`、
  `BR2_PACKAGE_FFMPEG_AVRESAMPLE`。

## 2. Buildroot 定制不要写进解压树

配置、patch、overlay、post-build 脚本放 `BR2_EXTERNAL=project/buildroot/` 或项目 patch
仓库，不要直接改解压出来的 Buildroot 源码树。入口见
[修改 Buildroot 配置](../customization/buildroot-config.md)。

## 3. legacy rootfs 与 Buildroot rootfs 混用

- 历史流程在 Buildroot 组装阶段仍解压 legacy `rootfs_script.tar` 和工具链 runtime，
  造成文件来源混杂、覆盖和体积膨胀。
- 现在 legacy BusyBox rootfs 仅在 `LF_TARGET_ROOTFS=busybox` 时通过
  `sysdrv/legacy/rootfs.mk` 构建；仅两个 FASTBOOT 板和 recovery tiny rootfs 使用。
- Buildroot 公共 rootfs 文件位于 `project/buildroot/board/luckfox/rootfs-overlay/`，
  不再解压 legacy runtime；未归属 package 的文件在体积分析中显示为 `(unattributed)`。

## 4. 构建入口与返回码

原 `project/build.sh` 用 `eval` 动态分发且部分错误分支 `exit 0`，失败会被误判成功。
现拆为 `project/build.sh` 入口 + `project/scripts/lib/*.sh`（构建阶段实现位于
`scripts/lib/stages/`），修改脚本时保持失败返回非 0；
分区解析统一在 `sysdrv/tools/pc/toolkits/partition_common.sh`。

## 5. 设备树与内核配置

- 板级 DTS 放 `project/boards/<soc>/<board>/dts/`，按文件名自动发现编译，**不要**再按
  旧方式到 `sysdrv/source/kernel/arch/arm/boot/dts/Makefile` 注册，也不要修改 vendor
  公共 dtsi。详见 [修改设备树](../customization/device-tree.md)。
- 非 fastboot DTS 不要在 `bootargs` 中硬编码 `root=/dev/...`；root/rootfstype 由分区
  配置经 U-Boot 环境变量传入。

## 6. atbm WiFi 驱动编译“卡死”（重点）

### 现象

编译停在 `sysdrv/drv_ko/wifi/atbm`，`./build.sh modules` / `make -C sysdrv drv` 不结束；进程可能为 `D+` /
`anon_pipe_read`，CPU 和 context switch 持续增长，大量短命 shell 子进程。

### 根因一：外部模块编译未传递内核 `O=` 输出目录

内核 out-of-tree 编译时 `include/config/kernel.release` 在
`<RK_WORK_DIR>/objs_kernel/include/config/`，不在内核源码根。atbm 的
`Makefile.build.customer` 调用内核 make 时漏传 `O=`，导致 `KERNELRELEASE` 为空，kbuild
include 顶层驱动 Makefile 时走了普通 make 分支，递归调用自身。

修复：

```make
KERNEL_O := $(if $(O),O=$(O))
$(MAKE) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) \
    -C $(KDIR) M=$(CURDIR) $(KERNEL_O) modules -j8
```

`Makefile.build` 的模块编译和 clean 路径同样处理。

### 根因二：GNU Make 4.4 下裸 `export` + 递归 `$(shell ...)` 变量

`Makefile.build.customer` / `Makefile.build.kernel` 中裸 `export` 导出了
`?=` 定义的递归展开变量（`MODULES_NAME`、`IF1NAME` 等，值为 `$(shell echo ...)`）。
Make 为每个子进程构造环境时反复展开 `$(shell ...)`，形成循环 fork。

修复：需要导出的派生变量改为简单赋值 `:=`，解析时展开一次；顶层
`DRIVER_PATH := $(CURDIR)`。

> 经验：不要同时使用裸 `export` 和递归展开的 `$(shell ...)` 变量。

### 调试坑

- 内核编译规则常把 stdout 重定向到 `/dev/null`，`gcc-wrapper.py` 把编译错误输出到
  stdout 时会看不到真实错误。用 `V=1` 取完整命令，手工执行 `gcc-wrapper.py ... gcc ...`
  查看，或把 wrapper 错误改到 stderr。
- 出现 `generated/autoconf.h` 缺失时不要伪造，用内核 `syncconfig` 恢复当前板
  `O=` 目录；注意 `make -n` 仍可能触发包含 `$(MAKE)` 的规则产生副作用。
- atbm 顶层 `modules: clean` 每次清掉 `hal_apollo/*.o`，只是无法增量编译，不是卡死原因；
  子 make 硬编码 `-j8`/`-j12` 已清理。

## 7. Buildroot 体积分析

工具用 `tools/size_profile.py`，用法和统计口径见
[Buildroot 体积分析](../customization/buildroot-size.md)。要点：

- 先看 `output/build/packages-file-list.txt` 归属，再看 `(unattributed)`；
  overlay、应用/媒体库、post-build 文件、`.pyc` 不在 package 清单中；
- `output/target` 与 `rootfs.tar` 可能有标记文件/hardlink 差异，对比时保持同一数据源；
- 完整配置主要占用来自 Python3 及 `.pyc`、OpenSSH、OpenSSL、libv4l、libunistring、
  GnuTLS、PCRE2、iptables、p7zip、NTP 等，`luckfox_pico_slim_defconfig` 已裁剪。

## 8. 调试协作注意事项

- 构建进行中不要修改正在被读取的源码/配置，先只读诊断或准备独立文件；
- 中断卡死构建后清理残留进程和临时文件再重跑；
- 修改 Makefile/脚本后先用最小目标验证，再跑完整 rootfs/media。

## 9. CMake 4.x 与旧 `cmake_minimum_required`

宿主机 CMake 4.2.3 移除了 `<3.5` 兼容，媒体/app 旧 `CMakeLists.txt` 会报
`Compatibility with CMake < 3.5 has been removed`。`media/Makefile.param` 与
`project/app/Makefile.param` 导出：

```make
CMAKE_POLICY_VERSION_MINIMUM ?= 3.5
export CMAKE_POLICY_VERSION_MINIMUM
```

CMake 4.x 会把旧工程按 3.5 policy 配置，旧 CMake 忽略该变量；不要大量修改第三方
`CMakeLists.txt` 或把项目版本盲目改高。

## 10. 并行编译 warning 与硬编码 `-j8`/`-j12`

递归 make 共享 jobserver；子 make 显式带 `-jN` 会重置 jobserver，出现
`warning: -j8 forced in submake: resetting jobserver mode` 且实际并行度与顶层不一致。

- `build.sh` 默认 `RK_JOBS=CPU 数-1`（单核为 1），环境变量 `RK_JOBS=...` 可覆盖；
  `common.mk` 提供 `RK_MAKE_JOBS_FLAG`：检测到已有 jobserver（含父 make 的 `-j`）时为空，
  仅独立 `make` 时兜底 `-j$(RK_JOBS)`。
- `build_media` / `build_modules` 分别用 `make -j"$RK_JOBS" -C media` 与
  `make -j"$RK_JOBS" -C sysdrv drv` 启动顶层 jobserver；`media/Makefile` 与
  `sysdrv/drv_ko/{Makefile,wifi/Makefile}` 以带依赖关系的目标并行调用
  `$(MAKE) -C <component>`，递归子 make 不再传 `-jN`。
- `sysdrv/Makefile.param`、WiFi/驱动子 Makefile 中删除 `MAKEFLAGS += -j...` 与显式
  `-j$(SYSDRV_JOBS)`；需要递归时使用 `$(MAKE)` 保持 jobserver 传递。
- `project/make_meta/zlib/Makefile` 等独立子构建仍使用实际并行数。

## 11. 内核镜像阶段缺少 `mkimage`

直接调用内核 make 时若 PATH 无 `mkimage`，`scripts/mkimg` 的 FIT 打包会报
`"mkimage" command not found` 并以 `exit 1` 结束。现在 `sysdrv` 显式传入
`MKIMAGE=$(SYSDRV_DIR)/tools/pc/uboot_tools/mkimage`；`project/scripts/mk-fitimage.sh`
也优先使用同目录或 SDK 内 `mkimage`。

## 12. 构建输出与隐藏状态

早期问题包括只读命令写输出文件、切换板后复用旧产物、构建修改源码树。当前约定：

- 所有输出按 target 隔离在 `output/boards/<board-id>/`，输出树见
  [构建流程详解](build-flow.md#4-最终输出目录)；
- `info`/`check` 等只读命令不写 `board.mk`、`.env.txt`、启动脚本或输出目录；
- `--board` 不修改 `.BoardConfig.mk`；`board_config.mk` 缺少配置时直接报错；
- 旧扁平输出布局不再自动迁移；若存在旧真实目录/文件按报错提示手工清理；
- 已修复：fastboot 内置 rockit/kmpp 驱动改为 solution 所有的 kernel source overlay +
  kernel patch，由 `sync-patched-source.sh` 复制进板级工作树；kernel 构建不再建立
  `drivers/` 符号链接或修改 vendor `drivers/Makefile`，vendor 树保持干净。详见
  [sysdrv/ 目录说明](sysdrv-layout.md) 与 [工程整理 Backlog](../history/backlog.md) P0.9。

## 13. SPI NAND（SFC）超时、UBIFS 只读/IO 错误

- 现象：运行 UVC/ISP/硬件编码一段时间或反复启停后出现
  `rockchip-sfc ffac0000.spi: DMA wait for transfer finish timeout`、
  `xfer data failed`、`UBIFS error ... dead directory entry`，`/` 或 `/oem` 转只读。
- 根因：频繁申请/释放 RKMPI 资源（循环启停、强制 `kill -9 rk_mpi_uvc`、反复重启 ISP）
  在 CPU/DDR 压力下放大 SPI NAND/SFC 问题；硬件信号余量不足也会触发。
- 软件侧已落地：Pro Max DTS `&sfc` 启用 `rockchip,sfc-no-dma;`（FIFO/PIO 不走 DMA），
  SPI NAND `spi-max-frequency` 降至 50MHz。实测 H264 1080p 连续推流并循环写 `/oem`
  10 次不再出现 SFC/UBIFS 错误；代价是 NAND 吞吐下降。
- 使用建议：不要循环启停或 `kill -9`，用 `app.sh ... stop` 优雅退出；UVC 只用
  MJPEG/H264/H265 且限制 1080p30；出现 UBIFS 错误先 `sync` 并断电重启，必要时用
  `update-rootfs.sh` 或重新烧写恢复。
- MPP/ISP 内核线程常驻 `D` 状态会让 `uptime` load average 偏高（约 10），判断卡死应看
  CPU 占用、SSH/文件系统和 `dmesg`。
- 旧 UVC gadget 对 64 个未入队 request 调 `usb_ep_dequeue` 会刷 `dwc3 ... was not
  queued` 并导致控制请求超时；现已在 `uvc_video.c` 跟踪入队状态，只出队真实 request。

## 14. UVC 重复启停后 ISP 掉参数/画面发暗

症状与排查命令见 [UVC 应用试跑指南](../topics/uvc-app.md#5-图像发暗--噪点大--颜色异常)。根因是
STREAMOFF 与 `camera_control_stop()` 的 3A/ISP 复位并发；当前已改为同步先停 VI/VENC
再复位 3A/ISP。详细数据流和社区参考（BAY3D/GAMMA_OUT）见
[摄像头链路、ISP、MPP 与 SC3336](../topics/camera-isp-mpp.md)。

## 15. UVC/ADB 热切换、DWC3 卡死与 RV1106 RGN OSD 踩坑记录

这次“UVC 自带人脸框叠加”功能表面上只是应用改动，实际连续踩到了 vendor USB 栈和
RGN/OSD 两套独立问题。记录如下，后续不要重复排查。

### 15.1 USB gadget 切换：不要直接杀应用，UDC 失败写会锁死 configfs

- 现象：切换 `ncm-adb` / `uvc-ncm-adb` 或停止 UVC 应用时：
  - `dmesg` 出现 `configfs-gadget gadget: uvc: UVC disconnect failed with -110`；
  - 随后 `ffs_func_unbind` 空指针 oops，调用栈
    `configfs_composite_bind -> purge_configs_funcs -> ffs_func_unbind`；
  - configfs 的 `gi->lock` 被 oops 任务持有不释放，之后写 `UDC`、`reboot`、
    `dwc3-of-simple/unbind` 全部卡住，只能物理断电/复位。
- 根因：
  1. `f_uvc` 在 bind 时 `bind_deactivated=true`，应用退出时
     `uvc_function_disconnect -> usb_function_deactivate -> usb_gadget_disconnect`
     调 DWC3 `pullup(0)`；RV1106 vendor DWC3 偶发 `dwc3_gadget_run_stop(false)`
     `DSTS.DEVCTRLHLT` 超时返回 `-ETIMEDOUT`；
  2. 同一时刻 configfs 切换 gadget，`usb_add_function()` 在 deactivate 失败路径没有
     从 `c->functions` 移除 UVC，configfs 错误处理又把同一 list 节点加到
     `cfg->func_list`，list 错乱后 `purge_configs_funcs()` 对未初始化的 FFS function
     调用 `ffs_func_unbind()`，访问 `func->ffs == NULL` 触发 oops；
  3. 这不是普通应用退出流程能恢复的状态，`dump` 寄存器可见 DWC3 卡在
     `RUN_STOP=1` 但 `DSTS.DEVCTRLHLT=1`；单纯 `dwc3-of-simple` unbind/rebind 也不
     能恢复，只能物理复位。
- 官方确认：Luckfox issue #296
  （<https://github.com/LuckfoxTECH/luckfox-pico/issues/296>）中工程师明确说明
  RV1103/RV1106 peripheral 热插拔/重配不受支持是 DWC3 bug，并给出
  `dwc3_gadget_fix.patch`；社区另有
  `rv1103-rv1106-usb-hotplug-full.patch`（DWC3 reconnect workqueue + configfs/FFS
  UDC 重新绑定 + `f_mass_storage` `-ESHUTDOWN` 修复）和上游 DWC3 soft_connect 修复
  参考。
- 已落地根治：项目补丁
  `project/patches/linux/5.10.160/0004-dwc3-gadget-fix-endpoint-teardown.patch`
  （取自 Luckfox issue #296 官方工程师 `dwc3_gadget_fix.patch`，修正 DWC3 EP0/EP1
  dequeue、stall、`ENDTRANSFER` 与取消请求清理路径）。已用非 RT 5.10.160 #9 内核
  （`0001` + `0004`）构建并只更新 `boot` 分区验证：
  - 连续 10 次 `uvc-ncm-adb <-> ncm-adb` gadget 切换全部成功；
  - 连续 5 次 `app.sh uvc_tiny run` → 主机 1280x720 MJPEG 抓流 → `app.sh stop`
    全部成功，每次 ADB 恢复、UDC 为 `configured`；
  - 连续 3 次推流过程中直接 `kill -9 rk_mpi_uvc` 后切换 `ncm-adb` 成功，无
    `-110`、无 `ffs_func_unbind` oops、硬件寄存器回到运行态；
  - `dmesg` 不再出现 `UVC disconnect failed`、oops 或 `BUG:`。
  - 追加 `0005-dwc3-reset-ep0-on-unresponsive-disconnect.patch`：真实 PC 摄像头
    软件打开 H264 1080p 后异常退出时，EP0 控制传输可能停留在非 SETUP phase，
    旧代码在 `dwc3_gadget_soft_disconnect()` 等待超时后继续 `pullup(0)` 返回
    `-110`，新 gadget 绑定时在 `rx_complete` 触发空指针 oops。该补丁从 Rockchip
    `develop-5.10` 回移：先停活动传输，等待 SETUP 超时后强制
    `dwc3_ep0_reset_state()`；`run_stop` 前后处理 GUSB2PHYCFG.SUSPHY/ENBLSLPM；
    `pullup` 传播 soft reset 错误；修正 EP0 状态和断连 giveback。非 RT `#10`
    实测 H264 1080p 推流中 `kill -9` 后切 `ncm-adb` 无 -110/oops，ADB 和 UDC
    自动恢复。
  - 说明：完整社区 `rv1103-rv1106-usb-hotplug-full.patch`（含物理线缆拔插后的
    DWC3 重连 worker 和 FFS UDC rebind）未合入；当前软件切 gadget、正常/异常停应用
    场景由 `0004` + `0005` 覆盖。
- 直接 `kill -9 rk_mpi_uvc`（或普通 `kill`）后的“没有恢复”不等于内核又坏了：
  - `#10` 内核下 `kill -9` 实测无 oops、无 `-110`、无 configfs/UDC 锁死，eth0 仍可
    SSH；说明 DWC3 补丁正常。
  - 但进程被强制结束后内核关闭 `/dev/video21` fd，仍会走
    `uvc_v4l2_release -> uvc_v4l2_disable -> uvc_function_disconnect ->
    usb_function_deactivate`，整个复合 gadget 被 deactivate；此时 gadget 配置仍停留在
    `uvc-ncm-adb`，主机侧 UVC/ADB/NCM 一起消失。
  - 恢复：通过 eth0 执行 `/usr/sbin/luckfox-usb-gadget.sh ncm-adb`；或停应用时使用
    `app.sh uvc_tiny stop`（它会切回 `ncm-adb`）。
  - 若需要直接 `kill -9` 后自动恢复，需要额外的板级监测脚本检测 `rk_mpi_uvc` 退出并
    自动切回 `ncm-adb`；当前未启用该守护。
- 当前软件侧规避：
  - `luckfox-usb-gadget.sh` 切换时 `kill -9 adbd` 并等待进程退出；
  - 启动 adbd 后轮询 `/dev/usb-ffs/adb/ep1`、`ep2`，确认 FFS 描述符就绪后再写
    `UDC`；写 `UDC` 检查返回值并报错退出；
  - `app.sh stop` 先 `SIGTERM` 并等待 `rk_mpi_uvc` 退出（最多 10s），仍存活才
    `SIGKILL`；随后切回 `ncm-adb`；
  - **禁止在 UVC 已绑定时直接 `kill -9 rk_mpi_uvc`**；不要在 SSH/ADB 会话里
    `adb shell reboot` 前保留正在推流的 UVC 应用。
- 调试弯路：曾尝试在卡死状态 unbind PHY `ff3e0000.usb2-phy`，触发
  `rockchip_usb2phy_otg_sm_work` oops 且仍无法恢复；物理复位后重新绑定驱动才恢复。
  卡死时 `lsusb` 无 `2207:0019`、`/sys/class/udc/.../state` 为 `not attached`，
  不要浪费时间反复切脚本，直接断电复位。

### 15.2 RGN OSD：单块 1280x720 画布不生效，需分块 RGBA8888

- 现象：RockIVA 推理正常、`/dev/mpi/vrgn` 能看到 `OVERLAY 1280x720 2BPP/ARGB8888`
  与 `rkv_enc` attach，canvas 内存也确实写入（非零字节数 230400/230400），但主机
  UVC 抓帧里看不到任何叠加；把画布改成 320x96 立即生效。
- 排除项：
  - 不是 API 返回失败：`RGN_Create`/`AttachToChn`/`GetCanvasInfo`/
    `UpdateCanvas`/`SetBitMap` 都返回成功；
  - 不是 H264/MJPEG 或 VENC channel 1 单独问题：官方
    `media/samples/simple_test/simple_vi_bind_venc_osd` 在 channel 0 的 MJPEG/H264
    都能显示 OSD；应用内最终也改用 VENC `channel_id=0`；
  - 不是线程刷新问题：初始同步画框和线程 40ms 后更新的框都会出现在抓帧里，但
    `ffmpeg -frames:v 1` 取首帧会看到初始 canvas，验证动态框应取第 2 秒后的帧；
  - 不是格式本身：`RK_FMT_RGBA8888` + `RK_MPI_RGN_GetCanvasInfo` 写 canvas +
    `RK_MPI_RGN_UpdateCanvas` 与官方/参考 rkipc 路径一致；2BPP 与 `SetBitMap` 的
    组合在该 vendor 版本上不作为最终方案。
- 当前实现：
  - 画布改用 `RK_FMT_RGBA8888`、VENC `channel_id=0`；
  - 按 `640x368` 分块覆盖 1280x720（2x2 共 4 个 region，每块独立 RGBA canvas）；
    1920x1080 实际必须用 2x2 共 4 个 `960x544` region：旧实现按同规则扩成
    3x3=9 个 `640x368` tile 时，虽然 `/dev/mpi/vrgn` 能看到 9 个 OVERLAY 和
    attach、日志无报错，但主机抓帧完全不显示叠加；根因是 vendor RGN/VENC
    对 overlay region/layer 的实际支持有限（`u32Layer` 只有 0..7，旧代码还有
    `handle % 8` 回绕），不是 RGA 画框能力或线程/格式问题。改成 4 个较大
    tile 后 1920x1080 面板/测试框均可显示。
  - 每帧把所有 tile 的 canvas 清零后按全局坐标把检测框边框裁剪绘制到相交 tile，
    再逐个 `RK_MPI_RGN_UpdateCanvas`；
  - `UVC_FACE_TEST_BOX=1` 时在无人脸情况下画固定框验证链路；`UVC_FACE_TEST_FULL`
    调试填充已移除。
- 底片验证：抓取 `ffmpeg -f v4l2 -input_format mjpeg -video_size 1280x720
  -i /dev/video0 -t 3 -c:v copy out.avi`，取 `-ss 2` 帧检查白框/满屏验证，不要只看
  第一帧。当前 1280x720 实测 4 tile 覆盖正常、测试框边缘位置正确；正常模式
  无人面时 `face overlay: 0 face(s)` 不破坏画面。当前 `osd.c` 对 1920x1080 使用
  2x2 `960x544`（4 tile）+ 独立 stats region，RVE 统计面板在 640/720/1080p
  MJPEG 下均实测可见。
- 分块撕裂修复：此前 OSD 线程每 40ms 对每个 tile 依次
  `GetCanvasInfo` → 清空绘制 → `UpdateCanvas`，1080p 大 tile 或移动框跨越
  tile 边界时，VENC 可能在两个 tile 提交之间编码，出现分块接缝撕裂。现改为：
  1) 记录上一次 face 框/统计快照，内容未变不重绘；只把旧框/新框相交的
     face tile 标为 dirty；
  2) 所有 dirty canvas 先全部准备完，再连续提交 `UpdateCanvas`，缩短跨帧窗口；
  3) RVE 统计面板放到独立的 `432x144`/`288x96` 小 region，不参与 face tile 更新；
  4) `UVC_FACE_TEST_BOX=1` 静态测试框和直方图面板实测不再出现分块撕裂。

## 16. 编译系统审计后的注意事项（2026-12）

完整问题清单和验证见 [编译系统审计与修复记录](../history/build-system-audit.md)，日常操作记住以下
几点：

- **不要手工依赖板级 `pc/` 旧副本**：`mk-fitimage.sh`、`compress_tool`、
  `mk-tftp_sd_update.sh`、`mkimage`/`mkenvimage`、各 `mkfs_*.sh` 由
  `project/scripts/lib/build.sh` 统一管理；`ensure_pc_tools` 会在镜像/打包命令前同步
  内容变化。若怀疑工具脚本行为与源码不一致，直接运行 `./build.sh tool` 或检查
  `cmp project/scripts/mk-fitimage.sh output/boards/<board>/build/work/sysdrv/bin/pc/mk-fitimage.sh`。
- **`firmware` 会强制校验 `uboot/kernel/driver/rootfs/media`**（recovery 开启时加
  `recovery`）。修改内核 defconfig/fragment/patch 可能同时使 `driver` 输入变化，需按提示
  重建 `kernel`/`modules`；只改 DTS 不会失效 U-Boot/rootfs/media。清理阶段用
  `./build.sh clean <stage>`，不要误以为旧 stamp 还能复用。
- **`make -n clean` 有副作用**：GNU Make 在 dry-run 下仍会执行包含 `$(MAKE)` 的递归
  清理命令行，曾导致 U-Boot 工作树 distclean、`scripts/kconfig/conf` 被清掉。检查变量
  用 `make -C sysdrv printvars VARS=...`，不要用 `make -n clean` 做干跑；如果已清理
  U-Boot，当前 `uboot.mk` 会自动用 `sandbox_defconfig` 重建 kconfig `conf` 工具。
- **FIT 模板节点带缩进**：`mk-fitimage.sh` 用 `^[[:space:]]*<node>[[:space:]]*\{` 识别
  `fdt/kernel/ramdisk/resource` 节点，`preload` 同样匹配缩进行；替换路径后会保持 ITS
  其它内容，arm64 的 `sed` 已补上目标文件名。自定义 ITS 时保持 `node {` 单独一行结构。
- **`.env.txt` 确定性重写**：`build_env` 每次按固定顺序重写
  `mtdparts/blkdevparts...`、`sys_bootargs=...`；仅 `sd_card` 目标追加由当前分区表
  派生的 `sd_parts=mmcblk1:...`。NAND 目标为 2 行，SD 目标为 3 行；重复执行不会重复追加。
- **hook 环境已扩展**：solution/board hook 除 `HOOK_*` 外会继承已导出的 `RK_*`/`LF_*`，
  新增方案配置无需再改 `hooks.sh`；显式配置但缺失的 hook 文件会报错而非静默跳过。
  凭据不写入 `config/*.mk`，但会传给本地可信 hook 脚本。
- **退出码与清理**：`./build.sh clean all` 会删除 `.BoardConfig.mk` 和整个 `output/`；
  `./rkflash.sh` 未知参数/缺失镜像/设备操作失败会返回非 0；`mkfs_*.sh` 参数错误不再
  返回 0。
- **已知限制**：`media` 源码变化不会自动使 `media.stamp` 失效，需显式
  `./build.sh media`；`driver` 依赖散列整个 `sysdrv/drv_ko/`（约 600MB，约 0.7s）；
  同一 board 并发构建无锁；ARM64 路径未完全泛化。详见
  [编译系统审计与修复记录](../history/build-system-audit.md#5-当前仍存在的设计限制与后续建议)。

## 17. RVE 算子独立 demo/旁路的常见误判（2026-12-24）

- **看到“只更新前几行/后半张还是 0”**：先检查 CPU 与 RVE 之间是否做了 cache 同步。
  即使 MMZ 用 `RK_MMZ_ALLOC_UNCACHEABLE`，实测仍需在 CPU 填写输入后调用
  `RK_MPI_SYS_MmzFlushCache(blk, RK_FALSE)`、RVE 写完后 CPU 读取前调用
  `RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE)`；否则会把 DMA/Thresh/Map/Integral 等
  误判为算子失败。
- **`OrdStatFilter` 的 raw `enMode` 与 `rk_ive.h` 枚举名称不一致**：当前 `librve.so`
  实测 raw `0/1/2` 为 3×3 min/median/max（与 CPU 3×3 参考核对），而头文件写的是
  `MEDIAN=0,MAX=1,MIN=2`。接入前用最小图校准或直接按实测 raw 值调用。
- **`CSC` 输出 `U8C3_PACKAGE` 图层字段不完整**：需按 `sample_comm_rve.c` 设置
  `au64VirAddr[1/2]`、`au64PhyAddr[1/2]` 和 `au32Stride[1/2]`；`LIMIT` 模式输出
  RGB 限幅 `[16,235]`，`FULL` 模式按 `(Y-16)*255/219` 展开到 `[0,255]`。
- **`Integral` 必须给 `ctrl.stMem` 至少 `w*h*6` 字节**；`Canny` stride 需 64 像素
  对齐；`EqualizeHist` 的 `u32HistMem` 不保证回写直方图，需要直方图请单独调用
  `RK_MPI_IVE_Hist`。
- 独立 demo 与完整逐项实测见
  [RKIVE / RVE 调研与实测 §3.6](../topics/ive-rve.md)（`project/app/rve_demo/`）。
- **UVC 实时相机效果（`rve_effect`）**：默认配置 `"off"`，设为 `sketch/neon/comic/
  thermal/dream/cycle` 并重启 `S99uvc`、主机重新 STREAMON 后生效；开启时自动跳过
  NN 人脸通道/RockIVA 线程和 face/stats OSD。优化后 640×480 约 30fps（单帧
  约 5–9ms）、720p 约 29.8fps（20.9ms）、1080p 约 14fps（55.8ms）；日志会给出
  `avg=..ms rve=..ms render=..ms` 便于判断瓶颈。VI Y 平面和 RVE 中间结果都是
  零拷贝/设备直写，反色/海报化/提亮已折进调色板；RVE DMA 不能做调色板 8→32bit
  扩展，因此最后 3–4ms 的 RGBA 渲染由 CPU 完成。若彩色 overlay 红蓝互换，检查
  `RK_FMT_RGBA8888` 的 `uint32` 字节序应按 `0xFF000000 | (B<<16) | (G<<8) | R`
  填写；若画面仍带人脸框/直方图，确认主机已重新打开流且 `/tmp/app.log` 有
  `rve effect: started mode=...`。详见
  [UVC 应用试跑指南 §4.3](../topics/uvc-app.md)。

## 18. WebRTC 浏览器实时预览与 USB UVC 并发（2026-12-24）

- **UVC solution 已内置 WebRTC 并开机自启**：`pre-oem.sh` 同时构建 `rk_mpi_uvc`
  （`/oem/usr`）和 `rk_webrtc`（rootfs `/usr/bin/rk_webrtc`），`S99uvc` + `S99webrtc`
  自动启动。`rk_mpi_uvc` 进程内 `webrtc share` 使用 VI ch0 直连 VENC ch1，
  USB UVC 主码流使用 VI ch1/VPSS grp0/VENC ch0，NN 检测使用 VI ch2；两路可同时
  30fps（1280×720 MJPEG/H264 抓流与 WebRTC 同时实测）。Chrome 访问
  `http://192.168.10.93:8080/` 或 `http://172.32.0.93:8080/`。
- **USB UVC 只有 5fps / 15fps**：`/usr/sbin/luckfox-usb-gadget.sh` 的
  `dwFrameInterval` 以前写入多行 `333333
...`，configfs 只保留最后一项
  （MJPEG/H264=2000000→5fps，HEVC=666666→15fps），还会经共享 ISP 拖慢 WebRTC。
  现已改为单值 `333333`；用 `v4l2-ctl -d /dev/video0 --list-formats-ext` 应看到
  MJPEG/H264/HEVC 都是 `0.033s (30.000 fps)`。
- **网页应用码率/分辨率后画面发黄**：确认 `/proc/rkisp-vir0` 中
  `AWBGAIN/CCM/LSC/GAMMA_OUT` 是否 `ON`。旧逻辑配置变化直接停/启 VI ch0 导致 ISP
  3A/IQ 丢失（日志 `ANALYZER: stats/sof disorder`）；现在同分辨率改码率只更新 VENC
  属性，分辨率变化时 UVC 空闲会调用 `camera_control_stop/start` 复位 ISP，UVC 活跃
  则跳过复位。若仍发黄，可 `/etc/init.d/S99uvc restart`。
- **没有 WebRTC 画面**：检查 `/etc/init.d/S99uvc status`、`/etc/init.d/S99webrtc status`；
  `/tmp/app.log` 中应有 `webrtc share: listening ...`、`pipeline started ... VI chn=0
  -> VENC chn=1` 和 `frames, 30.0 fps`；`/tmp/rk_webrtc.log` 应有
  `share data connected`；`/healthz` 的 `frames` 应增长。S99uvc restart 后 Go 会自动
  重试连接 `/tmp/rk_cam_h264*.sock`，无需重启 S99webrtc。若日志出现
  `rve stats/rve effect`，WebRTC 启用时它们应被跳过（ch0 被 WebRTC 占用）。
- **需要 RVE 统计/风格化效果**：`touch /tmp/uvc_webrtc_share_disable`，
  `/etc/init.d/S99webrtc stop`，再 `/etc/init.d/S99uvc restart`，启动时跳过 share
  服务并把 VI ch0 释放给 RVE；恢复时删除该文件并重启 S99uvc/S99webrtc。仅停
  `S99webrtc` 不会释放 share 占用的 VI ch0。
- **USB gadget 断连/画面异常**：不要 `kill -9 rk_mpi_uvc`；使用
  `/etc/init.d/S99uvc restart`，必要时 `/usr/sbin/luckfox-usb-gadget.sh ncm-adb` 后
  重启服务。WebRTC 与 UVC 共用摄像头/ISP 时若 UVC `STREAMOFF`，共享编码活跃会跳过
  ISP 3A 复位与 VI device 关闭，避免打断浏览器流。
- 详细架构、`/config` 切换分辨率/码率、实测数据见
  [WebRTC 浏览器实时摄像头](../topics/webrtc-camera.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
