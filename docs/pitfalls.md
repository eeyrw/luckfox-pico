# 踩坑记录

记录 Luckfox Pico SDK（RV1106 / SPI NAND / Buildroot + GCC 8.3 uClibc 工具链）
整理与调试中遇到的典型问题和处理结论，避免重复排查。当前用法以
[build-flow.md](build-flow.md)、[config-files-reference.md](config-files-reference.md) 和
[porting-new-board.md](porting-new-board.md) 为准。

## 1. Buildroot 版本与 GCC 8.3 工具链兼容性

- 当前固定 **Buildroot 2025.02.21 LTS** + 外部
  `arm-rockchip830-linux-uclibcgnueabihf`（uClibc），不切换 glibc/musl。
- 不要盲目升级 Buildroot 或逐个修第三方包；先确认包与 GCC 8.3/uClibc 是否兼容。
- 更新 defconfig 留意废弃配置项，例如 `BR2_PACKAGE_DBUS_TRIGGERD`、
  `BR2_PACKAGE_FFMPEG_AVRESAMPLE`。

## 2. Buildroot 定制不要写进解压树

配置、patch、overlay、post-build 脚本放 `BR2_EXTERNAL=project/buildroot/` 或项目 patch
仓库，不要直接改解压出来的 Buildroot 源码树。入口见
[buildroot-defconfig.md](buildroot-defconfig.md)。

## 3. legacy rootfs 与 Buildroot rootfs 混用

- 历史流程在 Buildroot 组装阶段仍解压 legacy `rootfs_script.tar` 和工具链 runtime，
  造成文件来源混杂、覆盖和体积膨胀。
- 现在 legacy BusyBox rootfs 仅在 `LF_TARGET_ROOTFS=busybox` 时通过
  `sysdrv/legacy/rootfs.mk` 构建；仅两个 FASTBOOT 板和 recovery tiny rootfs 使用。
- Buildroot 公共 rootfs 文件位于 `project/buildroot/board/luckfox/rootfs-overlay/`，
  不再解压 legacy runtime；未归属 package 的文件在体积分析中显示为 `(unattributed)`。

## 4. 构建入口与返回码

原 `project/build.sh` 用 `eval` 动态分发且部分错误分支 `exit 0`，失败会被误判成功。
现拆为 `project/build.sh` 入口 + `project/scripts/lib/*.sh`，修改脚本时保持失败返回非 0；
分区解析统一在 `sysdrv/tools/pc/toolkits/partition_common.sh`。

## 5. 设备树与内核配置

- 板级 DTS 放 `project/boards/<soc>/<board>/dts/`，按文件名自动发现编译，**不要**再按
  旧方式到 `sysdrv/source/kernel/arch/arm/boot/dts/Makefile` 注册，也不要修改 vendor
  公共 dtsi。详见 [device-tree-overlay.md](device-tree-overlay.md)。
- 非 fastboot DTS 不要在 `bootargs` 中硬编码 `root=/dev/...`；root/rootfstype 由分区
  配置经 U-Boot 环境变量传入。

## 6. atbm WiFi 驱动编译“卡死”（重点）

### 现象

编译停在 `sysdrv/drv_ko/wifi/atbm`，`make rootfs` 不结束；进程可能为 `D+` /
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
[buildroot-size-profile.md](buildroot-size-profile.md)。要点：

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

- `sysdrv/Makefile.param` 统一导出 `SYSDRV_JOBS`（优先 `RK_JOBS`）；
- 驱动/WiFi Makefile 只在顶层传一次 `-j$(SYSDRV_JOBS)`，内层子 make 继承；
- 删除 app 层 `MAKEFLAGS += -j...`；`project/make_meta/zlib/Makefile` 也改用实际并行数。

## 11. 内核镜像阶段缺少 `mkimage`

直接调用内核 make 时若 PATH 无 `mkimage`，`scripts/mkimg` 的 FIT 打包会报
`"mkimage" command not found` 并以 `exit 1` 结束。现在 `sysdrv` 显式传入
`MKIMAGE=$(SYSDRV_DIR)/tools/pc/uboot_tools/mkimage`；`project/scripts/mk-fitimage.sh`
也优先使用同目录或 SDK 内 `mkimage`。

## 12. 构建输出与隐藏状态

早期问题包括只读命令写输出文件、切换板后复用旧产物、构建修改源码树。当前约定：

- 所有输出按 target 隔离在 `output/boards/<board-id>/`，输出树见
  [build-flow.md](build-flow.md#4-最终输出目录)；
- `info`/`check` 等只读命令不写 `board.mk`、`.env.txt`、启动脚本或输出目录；
- `--board` 不修改 `.BoardConfig.mk`；`board_config.mk` 缺少配置时直接报错；
- 旧扁平输出布局不再自动迁移；若存在旧真实目录/文件按报错提示手工清理；
- 已知遗留：fastboot 驱动模块构建仍会修改板级 kernel 工作树 `drivers/Makefile`
  （与 vendor 基线 hardlink 共享 inode）并建立驱动符号链接，详见
  [sysdrv-layout.md](sysdrv-layout.md) 与 [backlog.md](backlog.md) P0.9。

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

症状与排查命令见 [uvc-app.md](uvc-app.md#5-图像发暗--噪点大--颜色异常)。根因是
STREAMOFF 与 `camera_control_stop()` 的 3A/ISP 复位并发；当前已改为同步先停 VI/VENC
再复位 3A/ISP。详细数据流和社区参考（BAY3D/GAMMA_OUT）见
[camera-isp-mpp-notes.md](camera-isp-mpp-notes.md)。
