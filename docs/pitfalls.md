# 踩坑记录

记录 Luckfox Pico SDK（RV1106 / SPI NAND / Buildroot + GCC 8.3 uClibc 工具链）
整理与调试过程中遇到的问题，避免后续重复排查。

## 1. Buildroot 版本与 GCC 8.3 工具链兼容性

- 原 SDK 使用较早的 Buildroot，直接升级到过新的版本（如 2026.11）后，部分
  package 不再兼容外部 GCC 8.3 / uClibc 工具链，编译会失败在第三方包本身。
- 最终固定在 **Buildroot 2025.02.21 LTS**，继续使用原有的
  `arm-rockchip830-linux-uclibcgnueabihf` 工具链，而不是更换成 glibc/musl。
- 更新 defconfig 时要注意已废弃的配置项，例如：
  - `BR2_PACKAGE_DBUS_TRIGGERD`
  - `BR2_PACKAGE_FFMPEG_AVRESAMPLE`
- 不要盲目追新 Buildroot 版本或逐个修第三方包；先确认 package 与工具链
  GCC 版本是否匹配。

## 2. 自定义 Buildroot 集成方式

- 自定义配置、patch、overlay、post-build 脚本放在 `BR2_EXTERNAL` 目录树中
  （`sysdrv/tools/board/buildroot/external/`），不要直接修改解压出来的
  Buildroot 源码树，否则下次重新解压/升级会丢失。
- 使用 `BR2_GLOBAL_PATCH_DIR`、`BR2_PACKAGE_BUSYBOX_CONFIG`、
  `BR2_ROOTFS_OVERLAY`、`BR2_ROOTFS_POST_BUILD_SCRIPT` 接入定制内容。
- 精简配置单独新增 `luckfox_pico_slim_defconfig`，没有直接改动原有
  `luckfox_pico_defconfig` / `luckfox_pico_w_defconfig`。

## 3. legacy rootfs 与 Buildroot rootfs 混用

- 原流程在 Buildroot 组装阶段仍会解压 legacy 的 `rootfs_script.tar` 和工具链
  runtime 文件，导致目录来源混杂、重复覆盖、难以定位文件来自哪个包。
- 处理方式：
  - 将 legacy BusyBox rootfs 目标隔离到 `sysdrv/legacy/rootfs.mk`（`custom` 路径已移除），
    仅在 `TARGET_ROOTFS != buildroot` 时引入。
  - 不与 Buildroot 冲突的 legacy rootfs 文件迁入
    `external/board/luckfox/rootfs-overlay/`。
  - Buildroot 模式不再重复解压 legacy rootfs/toolchain runtime。
- 注意：Buildroot overlay 中的文件不属于任何 package，体积分析时会显示为
  `(unattributed)`。

## 4. `project/build.sh` 与环境脚本

- 原 `project/build.sh` 约 2500 行，使用 `eval "${option}"` 分发命令，且部分
  错误分支里是 `exit 0`，失败会被误判为成功。
- 已拆分为入口 `project/build.sh` + `project/scripts/lib/*.sh`，并修正错误
  返回码；后续修改时保持函数/命令失败要返回非 0。
- 分区解析原来多处重复实现且依赖 `bc`；现统一到
  `sysdrv/tools/pc/toolkits/partition_common.sh`，`get_part_info.sh` 只做包装。

## 5. 设备树与内核配置

- 新增设备树必须注册到 `sysdrv/source/kernel/arch/arm/boot/dts/Makefile`，
  否则 `make dtbs` 不会生成对应 dtb。
- 非 fastboot 的 DTS 不要在 `bootargs` 里硬编码 `root=/dev/...`，否则会覆盖
  启动参数，导致 rootfs 分区配置不生效。
- 修改内核 defconfig/DTS 后确认资源分区和 rootfs 挂载参数一致。

## 6. atbm WiFi 驱动编译“卡死”（重点）

### 现象

- 编译停在 `sysdrv/drv_ko/wifi/atbm`，`make rootfs` 一直不结束。
- 进程状态可能显示 `D+` / `anon_pipe_read`，有时看不到子进程，但 CPU 和
  context switch 持续增长。
- 早期还会看到大量 `make all -f Makefile.build.customer ...` 或
  `/bin/sh -c 'echo ...'` 子进程不断产生（递归 fork）。

### 根因一：外部模块编译没有传递内核 `O=` 输出目录

- SDK 内核是 out-of-tree 编译，`include/config/kernel.release` 在
  `sysdrv/source/objs_kernel/include/config/kernel.release`，不在
  `sysdrv/source/kernel/`。
- `sysdrv/drv_ko/wifi/atbm/Makefile` 最外层已经传了
  `O=$(WIFI_BUILD_KERNEL_OBJ_DIR)`，但 `Makefile.build.customer` 调用内核
  编译时没有继续传 `O=`：
  ```make
  $(MAKE) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) \
      -C $(KDIR) M=$(shell pwd) modules -j8
  ```
- 结果内核侧读不到 `kernel.release`，`KERNELRELEASE` 为空；kbuild include
  atbm 顶层 `Makefile` 时走了 `ifeq ($(KERNELRELEASE),)` 的普通 make 分支，
  默认目标变成 `all:install`，又递归调用 `Makefile.build.customer`，形成
  无限递归。
- 修复：传递 `O=$(O)`（仅在非空时添加），并使用 `$(CURDIR)`：
  ```make
  KERNEL_O := $(if $(O),O=$(O))
  $(MAKE) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) \
      -C $(KDIR) M=$(CURDIR) $(KERNEL_O) modules -j8
  ```
  `Makefile.build` 的模块编译和 clean 路径也做了同样处理。

### 根因二：GNU Make 4.4 下递归的导出 `$(shell ...)` 变量

- 修完 `O=` 后仍然卡住，且不产生编译产物；`strace` 显示 make 在不停执行：
  `/bin/sh -c 'echo "wlan%d"'`、`echo "atbm603x_wifi_usb"`、
  `echo 0x007a` 等短命令。
- 原因是 `Makefile.build.customer`（以及 `Makefile.build.kernel`）里有：
  ```make
  export
  ...
  MODULES_NAME ?= $(shell echo $(CONFIG_ATBM_MODULE_NAME))
  IF1NAME      ?= $(shell echo $(CONFIG_ATBM_WIFIIF1_NAME))
  ...
  ```
  `?=` 定义的是递归展开变量，又被裸 `export` 导出。GNU Make 为每个子进程
  构造环境时会重新展开这些变量，多个 `$(shell ...)` 相互触发，导致循环
  创建 shell。
- 修复：这些最终只用于导出的派生变量改为简单变量 `:=`，在解析时展开一次：
  ```make
  MODULES_NAME := $(shell echo $(CONFIG_ATBM_MODULE_NAME))
  IF1NAME      := $(shell echo $(CONFIG_ATBM_WIFIIF1_NAME))
  ```
  同时把顶层 `Makefile` 的 `DRIVER_PATH ?= $(shell pwd)` 改成
  `DRIVER_PATH := $(CURDIR)`。
- 经验：不要同时使用裸 `export` 和递归展开的 `$(shell ...)` 变量；需要导出
  的派生值优先用 `:=` 固化。

### 调试补充坑：编译错误被静默吞掉

- 内核编译规则里通常有 `exec >/dev/null`，而该内核的
  `scripts/gcc-wrapper.py` 把捕获到的编译器 stderr 用 `print` 输出到了
  **stdout**；stdout 被重定向到 `/dev/null` 后，编译失败只能看到
  `错误 1`，看不到真正的错误信息。
- 排查方法：用 `V=1` 拿到完整编译命令，在构建目录下手工执行其中的
  `gcc-wrapper.py ... gcc ...` 命令即可看到真实报错；或把 wrapper 的输出
  改到 stderr。

### 调试补充坑：内核 generated/autoconf.h 丢失

- 外部模块编译如果报
  `include/linux/kconfig.h:7:10: fatal error: generated/autoconf.h`，
  说明内核 out-of-tree 输出目录的配置头不完整（中断构建、清理或 dry-run
  副作用都可能造成）。
- 不要手工伪造，使用内核配置同步恢复：
  ```bash
  make O=sysdrv/source/objs_kernel ARCH=arm \
      CROSS_COMPILE=arm-rockchip830-linux-uclibcgnueabihf- syncconfig
  ```
- 注意内核 kbuild 里包含 `$(MAKE)` 的规则在 `make -n` 下仍可能真正执行，
  对真实构建目录做 dry-run 可能触发 `syncconfig` 等副作用；调试时尽量备份
  `O=` 目录或使用临时目录。

### atbm Makefile 仍可优化的点

- `modules: clean` 使每次编译前都清掉 `hal_apollo/*.o`，无法增量编译，只是
  效率问题，不是卡死原因。
- 原先子 make 硬编码 `-j8` / `-j12` 已清理：现在由 `sysdrv/Makefile.param`
  导出实际并行数 `SYSDRV_JOBS`（优先取 `build.sh` 的 `RK_JOBS`），只在驱动
  顶层 make 传入一次，内层 make 继承 jobserver，不再反复重置 jobserver。
- 顶层 Makefile 的 `KERDIR` 默认路径和实际使用的 `KERNEL_DIR` 变量命名不
  一致，修改相关变量时注意 SDK 导出的是 `KERNEL_DIR`。

## 7. Buildroot 体积分析

- 使用 `tools/size_profile.py` 统计，说明见
  [buildroot-size-profile.md](buildroot-size-profile.md)。
- 注意 `output/build/packages-file-list.txt` 只记录 package 安装的文件：
  - overlay、应用/媒体库、post-build 生成文件，以及 Python 运行时生成的
    `.pyc` 都不在清单中，会归入 `(unattributed)`；
  - 因此不能只看单个 `python3` package 的大小，还要看未归属的 `.pyc`，
    精简 Python3 时实际收益远大于 python3 package 本身。
- 统计时硬链接按 inode 去重，符号链接和目录不计算大小；`output/target` 与
  `rootfs.tar` 可能有细微差异（例如 Buildroot 标记文件、hardlink 表示方式），
  做前后对比时保持同一数据源。
- 当前 full 配置中主要占用来自 Python3/其模块及 `.pyc`、OpenSSH、OpenSSL、
  libv4l、libunistring、GnuTLS、PCRE2、iptables、p7zip、NTP 等；
  `luckfox_pico_slim_defconfig` 已移除这些非必要包。

## 8. 操作与协作注意事项

- 用户正在编译时不要修改正在被构建读取的源码/配置；先只读诊断或新增独立文件。
- 中断卡死构建后要注意清理残留进程和临时文件，再重新执行构建。
- 修改生成器/构建脚本后优先跑最小目标验证（例如单独编译 atbm 模块、单独
  `get_ver` 目标），确认不再卡死后再跑完整 `rootfs`。

## 9. CMake 4.x 与旧版 `cmake_minimum_required` 不兼容

- 现象：编译 `media/common_algorithm` 时失败：
  ```text
  CMake Error at CMakeLists.txt:2 (cmake_minimum_required):
    Compatibility with CMake < 3.5 has been removed from CMake.
  ```
- 原因：宿主机升级到 CMake 4.2.3，而 Buildroot/SDK 内的媒体和 app 源码仍有
  大量 `cmake_minimum_required(VERSION 2.8/3.0/3.2)` 的旧 `CMakeLists.txt`。
  CMake 4.x 已删除对 `< 3.5` 的兼容（后续版本还会继续要求更高）。
- 修复：在 `media/Makefile.param` 和 `project/app/Makefile.param` 中导出：
  ```make
  CMAKE_POLICY_VERSION_MINIMUM ?= 3.5
  export CMAKE_POLICY_VERSION_MINIMUM
  ```
  CMake 4.x 会通过该环境变量把旧工程按 3.5 policy 配置；CMake 3.x/旧版本
  会忽略该变量，不需要修改大量第三方 `CMakeLists.txt`。
- 说明：
  - 也可以在每个 `cmake` 命令前加 `-DCMAKE_POLICY_VERSION_MINIMUM=3.5`，
    但集中放在 Makefile.param 更不容易漏掉媒体/app 下的多个子工程。
  - 配置时仍可能出现 `Compatibility with CMake < 3.10 will be removed` 的
    警告，这是下一版 CMake 的弃用警告；不要盲目把项目版本
    改到很高，以免启用不兼容的新 policy。
  - 已通过 `./build.sh media` 完整验证媒体包可正常编译。

## 10. 并行编译 warning 与硬编码 `-j8` / `-j12`

- 警告现象：
  ```text
  make[5]: warning: -j8 forced in submake: resetting jobserver mode.
  ```
- 原因：递归 make 之间共享 jobserver；如果子 make 命令行又显式带 `-jN`，
  GNU Make 会丢弃父 jobserver 并重新建立自己的并行池。多个厂商 Makefile
  把 `-j8` / `-j12` 写死在不同递归层级，所以警告会重复出现，并且实际并行
  度与顶层 `RK_JOBS` 不一致。
- 修复方式：
  - `sysdrv/Makefile.param` 统一确定并 `export SYSDRV_JOBS`（优先用
    `build.sh` 导出的 `RK_JOBS`，否则按 CPU 数计算）。
  - 各 WiFi/驱动 Makefile 顶层只传一次 `-j$(SYSDRV_JOBS)`；内层
    `Makefile.build.customer` / atbm6441 等子 make 不再重复传 `-j`，直接
    继承 jobserver。
  - 删除 `project/app/Makefile.param` 里的 `MAKEFLAGS += -j$(RK_APP_JOBS)`；
    它会随每个子 make 反复附加，从而产生大量 jobserver 重置警告。
  - `project/make_meta/zlib/Makefile` 的 `-j4` 也改为使用实际 `RK_JOBS`。
- 不要把“硬编码 `-j8`”误认为安全并行数；真正安全的是统一由顶层 jobserver
  控制并行度。

## 11. 内核镜像打包阶段 `exit 1`：缺少 `mkimage`

- `sysdrv` 的 `kernel` 目标最后会执行 `rv1106g-*.img`，它调用
  `arch/arm/Makefile` 的 `%.img` 规则和 `scripts/mkimg`；当存在 `BOOT_ITS`
  时，`mkimg` 需要执行 `mkimage -f boot.its boot.img`。
- 如果当前 PATH 中没有 `mkimage`，会看到：
  ```text
  Image:  resource.img (...) is ready
  "mkimage" command not found - U-Boot images will not be built
  make[1]: *** [arch/arm/Makefile:376: rv1106g-....img] 错误 1
  ```
  最终外层看到 `exit 1`。直接单独调用内核 make 时最容易触发，因为可能
  没有经过 `sysdrv/Makefile.param` 或 `build.sh` 的 PATH 设置。
- 修复：`sysdrv/Makefile` 在调用内核镜像目标时显式传入
  `MKIMAGE=$(SYSDRV_DIR)/tools/pc/uboot_tools/mkimage`，不依赖 PATH 中是否
  已经包含该工具。
- 另注意：直接 `make -C sysdrv kernel` 以前不会 source `.BoardConfig.mk`，
  会回退到默认 `rv1106`/evb 配置。现在 `build.sh` 会生成
  `output/config/board.mk`，`project/mk/board_config.mk` 由 sysdrv/media/app
  Makefile 统一加载；缺少配置时明确报错。另支持 `./build.sh --board <config>`
  非交互选择板级配置。
## 12. 构建流水线的隐藏状态与副作用

- 问题：构建入口、配置来源、工具查找和源代码树副作用耦合在一起；直接 make
  会使用私有默认配置，`info` 等只读命令也会写输出文件。
- 已做的第一阶段整理：
  - `build.sh` 生成 `output/config/board.mk`，sysdrv/media/app 统一加载；
    变量使用 `?=` + `export`，激活中的 `build.sh` 环境和命令行覆盖优先。
  - 新增 `./build.sh --board <path|filename>`，可在不修改 `.BoardConfig.mk`
    符号链接的情况下临时选择板级配置。
  - `info`、`check`、`tool`、`clean`、`save` 等命令不再调用
    `__PREPARE_BOARD_CFG` 写 `.env.txt`/启动脚本；`info` 前后输出文件不变。
    `info`/`check` 也不触发板级输出目录迁移。
  - 输出目录按板隔离到 `output/boards/<board-id>/{out,image,config,buildroot,work}`，
    `output/{out,image,config}` 为兼容符号链接；旧扁平目录首次构建迁移到旧板目录。
    sysdrv 输出（`SYSDRV_OUT_DIR`）、内核 `O=`、`BUILDROOT_DIR`、media/app 汇总与
    包级 `PKG_BIN`/`PKG_BUILD` 均按板存放，避免切换板后复用旧产物。
  - Wi-Fi 配置改写到 `output/boards/<board-id>/out/wifi/wpa_supplicant.conf`，
    不再污染 `project/app/wifi_app/` 源码目录；wifi 子构建产物也写入板级工作区。
  - Buildroot 构建不再调用测速脚本动态 `sed -i` 修改 `.config`，镜像源固定
    由 BR2_EXTERNAL defconfig 决定。旧 Buildroot 树迁移时保留
    `sysdrv/source/buildroot/buildroot-*` 兼容符号链接，因为 Buildroot 的
    `output/host/bin/fakeroot` 等文件内嵌了原 TOPDIR；新板直接使用板级
    `buildroot/`，不依赖该链接。
- 仍待整理（见 `docs/backlog.md`）：build.sh 与 Makefile 重复依赖图、
  fastboot 驱动源码树符号链接/修改、部分包内源码树临时产物。


## 13. UVC/摄像头运行时 SPI NAND（SFC）超时、UBIFS 只读/IO 错误

- 现象：运行 `uvc_app_tiny` / ISP + 硬件编码一段时间或反复启停后，出现：
  ```text
  UBIFS error (ubi4:0 ...): ubifs_lookup: dead directory entry 'rk_event_test', error -5
  rockchip-sfc ffac0000.spi: DMA wait for transfer finish timeout
  rockchip-sfc ffac0000.spi: xfer data failed ret -110 dir 1
  rockchip-sfc ffac0000.spi: wait sfc idle timeout
  ```
  `/oem` 或 `/` 随后切到只读，严重时 `ls`/`df`/`reboot` 也报 I/O/Bus error。
- 官方 Luckfox 论坛有相同问题（"luckfox pico max: ubifs error after using camera
  and hardware encoder"）：反馈的原因是 **反复申请/释放 RKMPI 资源**
  （循环启动/停止摄像头 + 编码器、强制 `kill -9 rk_mpi_uvc`、反复重启 ISP）
  给 CPU/DDR 带来压力，导致 UBIFS 同步/读写 SPI NAND 时出错；不是 USB
  CDC-NCM/UVC 协议本身把 SPI 控制器"抢坏"。本板实测在多次强杀
  `rk_mpi_uvc` / 反复重启 UVC gadget 后也复现同样 SFC DMA timeout；重启
  后 UBIFS 恢复可写。此外板子摔过/连接器接触不良、SPI 信号余量不足也会
  放大该问题（驱动有 DLL delay-line tuning，但硬件信号差时仍会失败）。
- 建议：
  - 不要循环反复启停 UVC/`rk_mpi_uvc`；必须停止时用 `app.sh uvc_tiny stop`
    或 `RkLunch-stop.sh` 走 SIGTERM 优雅退出，不要频繁 `kill -9`。
  - 运行 ISP/编码器时尽量降低带宽占用：UVC 只用 MJPEG/H264/H265，不要用
    raw YUYV；分辨率控制在 1080p30 内；避免同时跑 RTSP/多路编码。
  - 出现 UBIFS 错误后尽快 `sync` 并断电重启，避免继续读写 UBIFS 导致
    文件系统进入只读；之后用 `update-rootfs.sh` / 重新烧写恢复。
  - 若裸机不跑摄像头也复现，优先排查板子 SPI NAND 焊接/电源/排线；
- **已落地的软件侧修复（2026-12）**：板级 DTS
  `rv1106g-luckfox-pico-pro-max.dts` 的 `&sfc` 已启用
  `rockchip,sfc-no-dma;`（强制 FIFO/PIO，不走 DMA）并把 SPI NAND
  `spi-max-frequency` 降到 50MHz（低于 DLL delay-line tuning 阈值）。
  修复后已实测 H264 1080p 连续推流同时循环向 `/oem` 写入并 `sync`
  10 次，未再出现 `rockchip-sfc` DMA timeout / UBIFS error，`/` 和 `/oem`
  保持读写。代价是 NAND 吞吐下降（启动略慢、flash 大文件写入变慢），
  换来稳定性优先。
- 说明：Rockchip MPP 的若干内核线程（`venc`/`rkisp-vir0`/`vpss`/`vlog` 等）
  常驻 D 状态，`uptime` 的 load average 可能显示 ~10，即使 CPU 基本空闲；
  判断系统是否卡死应看 CPU 占用、SSH/文件系统和 `dmesg`，不要把该 load
  数字单独当成故障。
- 另一个已修复的连带问题：旧 UVC gadget 驱动在 STREAMOFF 时对 64 个未入队
  USB request 都调用 `usb_ep_dequeue`，会刷 `dwc3 ... was not queued` 并可能
  让后续 UVC 控制请求超时（主机 `Failed to set UVC probe control -110/-71`，
  表现像控制端点卡死）。内核 `uvc_video.c` 现在跟踪 request 的 queued 状态，
  只 dequeue 真正在 UDC 中的 request；实测多次 STREAMON/STREAMOFF 后
  `v4l2-ctl --set-fmt-video`/VLC 均可正常继续打开。


## 14. UVC 重复启停后 ISP 模块掉线、画面发暗/噪点大

- 现象：`dmesg` 出现
  `rkisp-vir0: waiting on params stream on event timeout` 和
  `rkisp rkisp-vir0: can not get first iq setting in stream on`；
  同时 `/proc/rkisp-vir0` 中 `GAMMA_OUT/CCM/LSC/AWBGAIN/BAY3D` 等变成 `OFF`，
  画面发暗、灰绿、噪点大，`/tmp/app.log` 反复打印 `AWB stats invalid, ignore`
  和 `sof disorder/stats disorder`。
- 原因：UVC STREAMOFF 处理里把 `set_uvc_control_stop()` 放到
  `uvc_control_streamoff()` 之前，导致主循环并发执行
  `camera_control_stop()`（`rk_isp_deinit/init`）与 VI/VENC 停止/下一次
  STREAMON，3A/ISP 首帧 IQ 参数丢失。社区同类问题还提到：
  - ISP 时域降噪 `BAY3D` 在建流时分配 buffer 失败会被关掉，画面更噪；
  - 多次重建 pipeline 后 `GAMMA_OUT` 可能丢失，画面中灰被压暗。
  参考：`ashbmstu/luckfox-pico-webcam` 的 `docs/troubleshooting.md`、
  `docs/roadmap.md`（WP7/WP8）。
- 修复：STREAMOFF 先同步 `uvc_control_streamoff()` 停 VI/VENC，完成后再同步
  `camera_control_stop()` 重置 3A/ISP，去掉异步 stop 标志路径。实测连续快速
  开关 6 次后所有关键 ISP 模块保持 `ON`，`dmesg` 无超时，`AWB stats invalid`
  归零，画面亮度保持一致。
- 诊断：推流时 `cat /proc/rkisp-vir0 | grep -E 'GAMMA_OUT|CCM|LSC|BAY3D|AWBGAIN'`
  应看到 `ON(...)`；若看到 `OFF(0x0)` 再检查 `dmesg`/`/tmp/app.log`。
