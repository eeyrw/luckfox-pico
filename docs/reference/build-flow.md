# 构建流程详解（阶段输入/输出与输出目录）

> **读前提示**：这是构建系统的参考手册，不是新手教程。第一次使用请看
> [入门指南](../getting-started/README.md) 和 [编译与烧写](../getting-started/build-and-flash.md)，需要查某个阶段的输入/输出、中间目录或
> stage stamp 时再翻到这里。

本文档以当前目标板配置为例说明：

- 开发板：RV1106 Luckfox Pico Pro Max
- 存储：SPI NAND
- rootfs：Buildroot
- 工具链：`arm-rockchip830-linux-uclibcgnueabihf`

同时描述各阶段的入口命令、输入文件、输出文件以及中间目录。

> 输出路径均按 target 隔离在 `output/boards/<board-id>/` 下，完整目录树见第 4 节。

## 1. 总入口与配置流

### 1.1 命令入口

```text
./build.sh -> project/build.sh
```

常用命令的完整说明和增量重建路径见 [编译与烧写](../getting-started/build-and-flash.md)。阶段入口包括
`all`/`sysdrv`/`uboot`/`kernel`/`dtb`/`modules`/`rootfs`/`media`/`env`/`meta`/`recovery`/`firmware`/`tool`；
`info`/`check` 为只读命令；`--board <config>` 只影响本次调用，不修改 `.BoardConfig.mk`。

### 1.2 板级配置

BoardConfig 入口是 `project/targets/BoardConfig-*.mk`；`--board <path|filename>` 可临时
指定 target，`lunch` 修改 `.BoardConfig.mk` 符号链接。配置分层、feature/product、
`config/*` 生成文件和分区表语法见
[配置系统入门](../customization/configuration.md) 与
[板级移植指南](../customization/porting-new-board.md)。

`build.sh` 根据解析结果派生 `RK_JOBS`、工具链 libc 类型、板级输出路径
`RK_PROJECT_OUTPUT*` 以及分区 bootargs/镜像参数。`RK_JOBS` 默认取在线 CPU 数减一
（单核为 1），可由环境变量覆盖（如 `RK_JOBS=12 ./build.sh all`）。`info`/`check`
等只读命令不写 `board.mk`、`.env.txt` 或启动脚本。

## 2. 顶层构建图

```text
./build.sh all = build_all
│
├─ build_sysdrv
│  ├─ build_uboot
│  ├─ build_kernel
│  ├─ build_modules（make -j$(RK_JOBS) -C sysdrv drv：独立内核模块阶段）
│  ├─ build_rootfs
│  │  └─ make rootfs -C sysdrv
│  │     ├─ rootfs_prepare
│  │     ├─ pctools
│  │     ├─ buildroot / busybox
│  │     ├─ boardtools
│  │     └─ 生成 rootfs 目录并复制到 stage/rootfs
│  └─ build_recovery（仅 RK_ENABLE_RECOVERY=y）
│
├─ build_media
│  └─ make -j$(RK_JOBS) -C media（组件共享 GNU Make jobserver）
│
└─ build_firmware
   ├─ 检查 uboot/kernel/driver/rootfs/media stage stamp
   │  （RK_ENABLE_RECOVERY=y 时额外检查 recovery）
   ├─ build_env（确定性重写 .env.txt 并生成 env.img）
   ├─ [meta 分区或 RK_META_SIZE 非空时 build_meta]
   ├─ 组装 rootfs/oem/userdata 目录
   ├─ 生成 oem.img / rootfs.img / userdata.img
   ├─ 生成 tftp/sd 更新脚本
   ├─ [recovery/ota 时 build_ota]
   ├─ build_updateimg（生成 update.img）
   └─ [spi_nand] 替换软链接并清理临时 ubi 文件
```

## 3. 各阶段详细输入/输出

### 3.1 宿主机工具链工具（pctools / build_tool）

**触发方式**

- `./build.sh tool`
- `make rootfs` 的前置目标 `pctools`
- 必要时的按需触发（如 `mkenvimage`、`mk-fitimage.sh`）

**输入**

- `sysdrv/tools/pc/uboot_tools/{mkimage,mkenvimage,Makefile}`
- `sysdrv/tools/pc/{genromfs,mksquashfs,erofs-utils,cramfs_tool,initramfs,toolkits,e2fsprogs,mtd-utils}/`
- `project/scripts/{mk-fitimage.sh,compress_tool,mk-tftp_sd_update.sh}` （SPI NAND fastboot 也复用同一套 `project/scripts/` 脚本）

**输出**

- `<RK_WORK_DIR>/sysdrv/bin/pc/`（`SYSDRV_OUT_DIR`）：
  - `mkimage`、`mkenvimage`、`resource_tool`
  - `genromfs`、`mksquashfs`、`unsquashfs`、`mkfs.erofs`、`mkfs.cramfs`、`mkfs.ubifs`、`ubinize`
  - `mkfs_*.sh`（`mkfs_ext4.sh`、`mkfs_ubi.sh`、`mkfs_squashfs.sh`、`mkfs_jffs2.sh`、`mkfs_romfs.sh`、`mkfs_erofs.sh`、`mkfs_initramfs.sh`）
  - `e2fsprogs` 工具、`lz4`、`partition_common.sh`、`repack_bootimg.sh`、`update_dtb_bootargs.sh` 等
- 复制到 `output/boards/<board-id>/build/work/sysdrv/bin/pc/`，并额外复制：
  - `mk-fitimage.sh`
  - `compress_tool`
  - `mk-tftp_sd_update.sh`

> `mk-fitimage.sh` 内部使用同目录的 `mkimage`，不再依赖全局 PATH。

### 3.2 U-Boot

**入口**

`./build.sh uboot` 或 `build_sysdrv` 首个阶段

**输入**

- `sysdrv/source/uboot/u-boot/` vendor 基线 + `project/patches/uboot/2017.09/` patches
- `RK_UBOOT_DEFCONFIG`（当前 `luckfox_rv1106_uboot_defconfig`）
- `RK_UBOOT_DEFCONFIG_FRAGMENT`（当前 `rk-sfc.config`）
- `sysdrv/source/uboot/rkbin/`
- 可选 overlay：`RK_UBOOT_RKBIN_INI_OVERLAY`，或设置 `RK_UBOOT_RKBIN_MCU_CFG` 时生成的
  `output/boards/<board-id>/build/out/fastboot/rk_uboot_rkbin_rkboot_overlay.ini`
- `RK_BOOT_MEDIUM`、NAND block/page size 配置

**输出**

- `<RK_WORK_DIR>/uboot/u-boot/` 工作树生成 U-Boot 构建产物（`rkbin` 副本在
  `<RK_WORK_DIR>/uboot/rkbin/`）
- `<RK_WORK_DIR>/sysdrv/image_<libc>_<chip>/`：
  - `uboot.img`
  - `idblock.img`
  - `download.bin`
- `<RK_WORK_DIR>/sysdrv/bin/board_<libc>_<chip>/uboot.debug.tar.bz2`
- 复制到：
  - `output/image/uboot.img`
  - `output/image/idblock.img`
  - `output/image/download.bin`
  - `output/boards/<board-id>/stage/boot/uboot.debug.tar.bz2`
- stage stamp：`output/boards/<board-id>/build/out/stamps/uboot.stamp`

U-Boot 在本板的启动链、设备树切换、环境变量、`boot_fit` 和 `bootargs` 合并细节见
[RV1106 U-Boot 2017.09 启动流程与当前行为](../topics/uboot-rv1106.md)。

### 3.3 Kernel

**入口**

`./build.sh kernel`、`build_sysdrv`、`build_driver`，或直接：

```bash
make -C sysdrv kernel
```

只改 DTS/DTSI 时可用快速入口：

```bash
./build.sh dtb          # make -C sysdrv kernel_dtb
```

并可选地直接 `make -C sysdrv kernel_dtb`。`build_kernel` 会先比较
`build/out/stamps/kernel-image.stamp`（源码 patch/overlay/config 摘要，不含 DTS）和
现有内核镜像产物；若内核镜像输入未变，`./build.sh kernel` 也会自动只调用
`kernel_dtb`。`kernel_dtb` 只执行 `build-dtb.sh` + `scripts/mkimg` 并更新
`boot.img`/`resource.img`/`stage/boot/*.dtb`，不改 `.config`、不跑 Kbuild。

> 直接 make 依赖 `output/config/board.mk`（当前板兼容路径）；若缺失且未设置 `RK_CHIP` 会报错。

**输入**

- `sysdrv/source/kernel/` vendor 基线 + `project/patches/linux/5.10.160/` patches
- 板级工作树：`<RK_WORK_DIR>/kernel_src/`（硬链接基线 + patch + 外部 DTS/config）
- `RK_KERNEL_DEFCONFIG`（`arch/arm/configs/luckfox_rv1106_linux_defconfig`）
- `RK_KERNEL_DEFCONFIG_FRAGMENT`（当前默认 target 为 `rv1106-st7565-dual.config` 等板级 fragment）
- `RK_KERNEL_DTS`（`rv1106g-luckfox-pico-pro-max.dts`）
- `sysdrv/source/kernel/boot.its`
- `sysdrv/tools/pc/uboot_tools/mkimage`（显式 `MKIMAGE=` 传入）
- 启动参数分两部分：板级 DTS `/chosen/bootargs` 提供静态参数（随 DTB 编译，如
  `earlycon`/`console`/`log_buf_len`）；分区/方案 hook 生成的 `SYS_BOOTARGS` 写入
  `output/image/.env.txt`（`env.img`，如 `ubi.mtd`/`root`/`rk_dma_heap_cma`）。U-Boot
  启动时合并两者；内核构建不读取 env 启动参数模板，也不再维护仅用于展示的兼容变量
- 内核 out 目录：`<RK_WORK_DIR>/objs_kernel/`（`SYSDRV_KERNEL_OBJS_OUTPUT_DIR`）
  - recovery 构建时使用 `<RK_WORK_DIR>/objs_kernel_recovery/`
- solution kernel source overlay（如 fastboot 的 `solutions/fastboot/kernel/prebuilt/`，
  提供内置 `rockit-ko`/`kmpp` 源文件）与 solution kernel patch（添加 Kbuild 条目）

**流程**

1. 通过 `sync-patched-source.sh` 从 vendor 基线准备 `<RK_WORK_DIR>/kernel_src/`，应用
   common/solution patch，再复制 solution kernel source overlay
2. 在 `O=<RK_WORK_DIR>/objs_kernel` 下配置 defconfig/fragment（增量构建，不再每次 mrproper）
   - 用 `objs_kernel/.project-config.stamp` 记录 defconfig/fragment 内容摘要；未变化时
     跳过 `make defconfig`、`merge_config.sh` 和 `olddefconfig`
3. 构建 `rv1106g-luckfox-pico-pro-max.img`
   - 编译 `zImage`、`Image.gz`、`Image`
   - 调用 `make kernel_dtb`：`build-dtb.sh` 编译 `dtb`，`scripts/mkimg` 生成
     `resource.img`，再用 `boot.its` + `mkimage` 生成 FIT `boot.img`
   - 仅改 DTS 时不会重新执行 Kbuild；见上面的 `./build.sh dtb` 快速路径
4. 复制镜像和调试文件

**输出**

- `<RK_WORK_DIR>/objs_kernel/` 中：
  - `.config`
  - `vmlinux`
  - `arch/arm/boot/Image`
  - `arch/arm/boot/Image.gz`
  - `arch/arm/boot/zImage`
  - `arch/arm/boot/dts/rv1106g-luckfox-pico-pro-max.dtb`
  - `resource.img`
  - `boot.img`
- `<RK_WORK_DIR>/sysdrv/image_<libc>_<chip>/`：
  - `boot.img`（`SYSDRV_KERNEL_INSTALL_BOOTIMG=y` 时的内核 FIT）
- `<RK_WORK_DIR>/sysdrv/bin/board_<libc>_<chip>/`：
  - `Image`、`Image.gz`、`zImage`、`resource.img`
  - `rv1106g-luckfox-pico-pro-max.dtb`、`vmlinux`、`uboot.debug.tar.bz2`
  - 单独构建 `recovery` 时使用 `objs_kernel_recovery/` 与 `build/work/.../ramdisk/`
- 复制到：
  - `output/image/boot.img`
  - `output/boards/<board-id>/stage/boot/`：`vmlinux`、`<dts>.dtb`、
    `uboot.debug.tar.bz2`（调试/保存用；普通内核镜像保留在板级 `board_*` 目录，
    fastboot solution 则放入 `build/out/fastboot/` 供 hook 使用）
- stage stamp：`output/boards/<board-id>/build/out/stamps/kernel.stamp`
  - 另有 `kernel-image.stamp` 记录不含 DTS 的内核镜像输入摘要，供 `dtb` 快速路径校验；
    `dtb` 成功后会把 `kernel.stamp` 刷新到与当前 DTS 一致

### 3.4 sysdrv rootfs 与 Buildroot

**入口**

`make rootfs -C sysdrv`（由 `./build.sh rootfs` / `build_sysdrv` 调用）

**前置依赖**

```text
Buildroot rootfs:  rootfs_prepare  pctools  buildroot
legacy busybox:    rootfs_prepare  pctools  legacy_rootfs_base  busybox  boardtools
```

> rootfs 阶段不再编译内核模块；模块由独立的 `./build.sh modules`（或 `driver`）
> 阶段构建，输出由 firmware 打包阶段复制到 `/oem/usr/ko`。

#### 3.4.1 rootfs_prepare

- 输入：无（Buildroot 模式下只清理并创建 `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`）
- 输出：`<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`
- Buildroot 模式不再解压 legacy `rootfs_script.tar`/toolchain runtime，也不再引用
  `busybox/init`；Buildroot 基础文件由 Buildroot 自身与公共 rootfs overlay 提供
- legacy `busybox` 模式通过 `legacy_rootfs_base`（定义在 `sysdrv/legacy/rootfs.mk`）
  解压 `rootfs_script.tar`，随后由 `rootfs_prepare` 解压工具链 runtime；
  recovery tiny rootfs 直接调用 `busybox` 时使用同一 `legacy_rootfs_base` 目标，
  并在 `busybox` 目标内统一安装 BusyBox 与 `busybox/init`（`custom` 路径已移除）

#### 3.4.2 Buildroot

**输入**

- `sysdrv/tools/board/buildroot/buildroot-2025.02.21.tar.gz`
  解压到 `output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/`（`BUILDROOT_DIR`）
- `BR2_EXTERNAL=project/buildroot/`：
  - `configs/luckfox_pico_defconfig`（由 `RK_BUILDROOT_DEFCONFIG` 选择）
  - `configs/fragments/`：profile/BoardConfig 开关声明的 `RK_BUILDROOT_FRAGMENTS`
    （`base-tools.config`、`mtd-utils.config`、`gdb.config`、`android-tools.config`、
    `memtester.config`、`rockchip-test.config`、`rk-ota.config`、
    `idb-bootconfig.config` 及 `sysstat`/`fio`/`i2c-tools`/`strace`/`exfatprogs`
    可选 fragment），与 solution
    fragment 一起在 defconfig 后合并
  - `package/`：项目 BR2_EXTERNAL package（`luckfox-toolkits`、
    `luckfox-stressapptest`、`luckfox-rockchip-test`、`luckfox-rk-ota`、
    `luckfox-idb-bootconfig`），由 `external.mk`/`Config.in` 接入
  - `board/luckfox/busybox.config`
  - `board/luckfox/post-build.sh`
  - `board/luckfox/rootfs-overlay/`（含 vfat/udev 兼容规则、`usbdevice`、
    `flash_eraseall` 包装脚本）
- 项目补丁仓库：`project/patches/`（Buildroot 全局 patch 在 `patches/buildroot/`）
- `RK_POST_OVERLAY`：由 Buildroot `post-build.sh` 应用到 target，路径为
  `project/rootfs/overlays/<overlay>/`
- 外部工具链路径：
  `tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/`
- 镜像源：由 defconfig 中 `BR2_PRIMARY_SITE` 固定，不再构建时测速修改

**输出**

- `<BUILDROOT_DIR>/buildroot-2025.02.21/output/target/`
- `<BUILDROOT_DIR>/buildroot-2025.02.21/output/build/`
- `<BUILDROOT_DIR>/buildroot-2025.02.21/output/images/rootfs.tar`
- 之后 `sysdrv/Makefile` 将 `rootfs.tar` 解压到
  `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`

#### 3.4.3 boardtools（legacy busybox/fastboot/recovery only）

**输入**

- Buildroot 路径不执行 `boardtools`（`ROOTFS_BUILD_ENV` 不包含它，直接调用
  `make boardtools` 也为 no-op）；所有通用/vendor 工具由 Buildroot package 或
  `project/buildroot/board/luckfox/rootfs-overlay/` 提供：
  - 标准包：`eudev`、`dosfstools`、`mtd-utils`、`gdb`/`gdbserver`、`android-tools`
    （adbd）、`memtester`、`e2fsprogs` 及可选 `sysstat`/`fio`/`i2c-tools`/`strace`/
    `exfatprogs`
  - 项目 BR2_EXTERNAL 包：`luckfox-toolkits`（`io`/`rk-reboot`）、
    `luckfox-stressapptest` + `luckfox-rockchip-test`（测试脚本与
    `S99_auto_reboot`）、`luckfox-rk-ota`、`luckfox-idb-bootconfig`
- 项目包与标准包由 `base-tools.config`、`mtd-utils.config`、`gdb.config`、
  `android-tools.config`、`memtester.config`、`rockchip-test.config`、
  `rk-ota.config`、`idb-bootconfig.config` 及可选 fragment 选择
- **legacy BusyBox/fastboot/recovery** 仍通过 `boardtools` 构建最小旧工具集：
  `toolkits`（io/rk-reboot）、`gdb`、`eudev`、`rndis`、`android-tools`（静态 adbd）、
  `e2fsprogs`（emmc）、`dosfstools`、`mtd-utils`（NAND/NOR）；其余已迁 Buildroot
  或 legacy 不用的组件（memtester/stressapptest/sysstat/fio/strace/i2c-tools/
  exfatprogs/rk_ota/rockchip_test/idb_bootconfig）已从 `boardtools` 删除

**输出**

- Buildroot rootfs 由 Buildroot 直接安装：
  - `/sbin/udevd`、`/usr/bin/udevadm`、`/sbin/{mkfs,fsck}.fat`
  - `/usr/sbin/{flashcp,flash_erase,nanddump,nandwrite,ubi*}`
  - `/usr/bin/{gdb,gdbserver,memtester,adbd,io,rk-reboot}`
  - `/bin/stressapptest`、`/rockchip_test`、`/etc/init.d/S99_auto_reboot`
  - 可选 `/usr/bin/rk_ota`、`/bin/idb_bootconfig`、
    `/etc/init.d/S80idb_bootconfig`
- 公共 overlay 提供 `/usr/bin/flash_eraseall` 兼容包装、`/usr/bin/usbdevice`、
  `S50usbdevice` 及自定义 udev rules
- legacy BusyBox 的最小 `boardtools` 产物仍安装到
  `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`；legacy `toolkits` 复用
  `project/buildroot/package/luckfox-toolkits/src/`，legacy `android-tools`/`eudev`
  复用公共行为 patch、`S50usbdevice`/`S99usb0config` 及 udev rules/usbdevice

#### 3.4.4 drv / modules（独立内核模块阶段）

**入口**

`./build.sh modules`（`driver` 为 kernel + modules 的兼容别名）

**输入**

- 内核源码与 out 目录 `<RK_WORK_DIR>/objs_kernel/`、内核 `.config`
- `sysdrv/drv_ko/`：
  - `rockit/`、`kmpp/`
  - `wifi/`（`atbm`、`atbm6441`、`aic8800*`、`rtl*`、`ssv*`、`hichannel`、`bcmdhd*` 等，按 `RK_ENABLE_WIFI_CHIP` 或默认分支构建）
  - `motor/`
- 工具链、`SYSDRV_JOBS`（来自 `RK_JOBS`）

**输出**

- `<RK_WORK_DIR>/objs_kernel/drivers/` 下内核模块编译产物
- `sysdrv/drv_ko/out/`：
  - 各 `*.ko` 模块
  - `insmod_ko.sh`
  - `insmod_wifi.sh`
  - Wi-Fi 固件目录（如 `aic_fw`、`aic8800dc_fw`）
- 复制到 `<RK_WORK_DIR>/sysdrv/kernel_drv_ko/`
- 复制到 `output/boards/<board-id>/build/work/sysdrv/kernel_drv_ko/`

#### 3.4.5 rootfs staging

**输入**

- `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`（由 sysdrv rootfs 目标生成）

**输出**

- `output/boards/<board-id>/stage/rootfs/`：`build_rootfs` 直接将上述目录复制到板级
  stage（不再生成中间 rootfs tar 往返），供 firmware 后续 overlay/打包使用
- stage stamp：`output/boards/<board-id>/build/out/stamps/rootfs.stamp`

### 3.5 Recovery（可选）

**入口**

`./build.sh recovery` 或 `build_sysdrv` 末尾；仅 `RK_ENABLE_RECOVERY=y` 时执行

**输入**

- `RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT`
- 内核源码、`RK_KERNEL_DTS`
- `sysdrv` 的 busybox 极小 rootfs
- 项目脚本：
  - `project/scripts/RkLunch-recovery.sh`
  - `project/scripts/boot4recovery.its`
  - `solutions/fastboot/hooks/build-recovery.sh` 与 `scripts/<chip>-boot-tb.its`（fastboot solution 路径）
- `output/boards/<board-id>/build/work/sysdrv/bin/pc/mk-fitimage.sh`、`mkimage`

**输出**

- `output/boards/<board-id>/build/out/ramdisk/`：
  - `zImage` / `Image`、`Image.gz`
  - `rv1106g-luckfox-pico-pro-max.dtb`
  - `resource.img`
  - `rootfs.cpio.gz`（或 fastboot 的 `recovery_erofs.img`）
  - `boot4recovery.its`
  - `RK_OTA_update.sh`
- `output/image/recovery.img`
- `output/boards/<board-id>/stage/recovery_rootfs/` 下 recovery init 脚本/工具（构建中间 rootfs 在 `build/work/sysdrv/tiny_rootfs_recovery/`）
- stage stamp：`output/boards/<board-id>/build/out/stamps/recovery.stamp`

### 3.6 Media

**入口**

`./build.sh media` -> `make -j"$RK_JOBS" -C media`

**输入**

- `media/cfg/cfg.mk`（媒体包开关的 `?=` 默认来源，可被 BoardConfig 的 `CONFIG_*` 覆盖）
- `RK_ARCH` / `RK_CHIP` / `RK_TOOLCHAIN_CROSS` / `RK_BUILD_VERSION_TYPE`（来自 `output/config/board.mk`）
- BoardConfig 导出的 `CONFIG_*`、可选 `RK_ENABLE_SAMPLE` / `RK_MEDIA_SAMPLE_STATIC_LINK`
- 通用用户态库头文件/库：来自板级 Buildroot staging sysroot（`BUILDROOT_DIR` 下的
  `buildroot-*/output/staging/usr/{include,lib}`），`media/Makefile.param` 自动注入
  `RK_MEDIA_OPTS`；`alsa-lib`/`libdrm`/`libv4l` 等不在 `media/` 内重复存放
- `media/<component>/` 源码/预编译基线：
  - `avs`、`common_algorithm`、`isp`、`iva`、`ive`、`luckfox`、`mpp`、`rga`、`rkpostisp`、`rockit`、`security`、`sysutils`、`samples`
- `RK_JOBS`（通过 `SYSDRV`/媒体 Makefile 使用；顶层 `make -j` 创建 GNU Make jobserver，
  media 组件通过 `$(MAKE)` 递归继承，组件内不再自行传 `-jN`）
- `CMAKE_POLICY_VERSION_MINIMUM=3.5`（CMake 4.x 兼容旧 CMakeLists）

**输出**

拓扑：`media_libs` 先清空汇总目录，再并行构建各独立组件；`rockit` 依赖
`mpp/rga/common_algorithm`，`isp` 依赖 `rga`，`ive` 依赖 `rockit`，`luckfox` 依赖
`rockit/isp`；全部完成后才构建 `samples` 并汇总。并行度由顶层 jobserver 统一控制，
不会出现多个组件各自 `-jN` 超配 CPU。

- 中间产物（板级隔离）：`<RK_WORK_DIR>/media_pkg/<pkg>/`、`<RK_WORK_DIR>/media_build/<pkg>/`（`PKG_BIN`/`PKG_BUILD`）
- 汇总目录：`<RK_WORK_DIR>/media/`（`RK_MEDIA_OUTPUT`）
- 复制到 `output/boards/<board-id>/build/work/media/`：
  - `bin/`、`lib/`、`include/`
  - `share/`、`avs_calib/`、`avs_lut/`
  - `isp_iqfiles/`（相机 IQ 文件与 CAC 文件）
  - `install_to_userdata/`
  - `host/`、`rkisp_demo/`、`rga_samples/`
- stage stamp：`output/boards/<board-id>/build/out/stamps/media.stamp`

### 3.7 App（已移出板级构建）

`./build.sh app` 与 `project/app/Makefile` 聚合目标已移除；板级 `all` 只构建
`sysdrv + media + firmware`。单个应用通过 `project/scripts/debug/app.sh` 直接调用
对应应用包（如 `uvc_tiny`）构建并部署到板端 `/oem/usr`，详见
[应用开发与部署](../customization/applications.md)。

### 3.8 Meta（可选）

**入口**

`./build.sh meta`，或 fastboot 打包流程

**输入**

- `project/make_meta/`：`include/`、`sensor_ae_awb_table/`、`sensor_init/`、`zlib/`、`mtd_updateEngeen/`、`make_meta/`
- `RK_META_PARAM`、`RK_META_SIZE`（可由分区解析得到）
- `RK_CAMERA_SENSOR_IQFILES`、`RK_CAMERA_SENSOR_CAC_BIN`
- `output/boards/<board-id>/build/work/media/isp_iqfiles/`

**输出**

- `project/make_meta/meta.img`
- `output/image/meta.img`
- `output/boards/<board-id>/build/work/sysdrv/bin/pc/make_meta_host`（宿主机工具）
- 可选：`RK_PROJECT_PACKAGE_ROOTFS_DIR/bin/make_meta`（由 `build_meta.sh` 写入时）
- stage stamp：`output/boards/<board-id>/build/out/stamps/meta.stamp`

### 3.9 Firmware 打包

**入口**

`./build.sh firmware`（也由 `build_all` 调用）

**前置检查**

- `build_firmware` 检查 stage stamp：`uboot`、`kernel`、`driver`、`rootfs`、`media`；
  `RK_ENABLE_RECOVERY=y` 时额外检查 `recovery`
- 每个 stage stamp 记录统一板级配置快照摘要 + 阶段输入文件内容摘要；缺失、配置
  变化或输入变化直接失败，提示先执行对应构建命令。`clean <stage>` 会同步删除对应
  stamp（`clean kernel` 同时删除 `kernel`/`driver` 的 stamp）
- 工具脚本同步：打包/打包前会调用 `ensure_pc_tools`，如果板级 `pc/` 中工具缺失则
  执行 `build_tool`，已存在则按内容同步 `project/scripts` 与 `sysdrv/tools/pc` 管理的
  脚本，避免继续使用旧副本

#### 3.9.1 env.img

**输入**

- `RK_PARTITION_CMD_IN_ENV`
- `RK_PARTITION_FS_TYPE_CFG`
- `SYS_BOOTARGS`（来自分区/方案 hook）与 `RK_DMA_HEAP_CMA` 对应的 `rk_dma_heap_cma`
- `output/boards/<board-id>/build/work/sysdrv/bin/pc/mkenvimage`

> `build_env` 每次按固定顺序重写 `.env.txt`：`mtdparts/blkdevparts...` 与
> `sys_bootargs=...`；`RK_BOOT_MEDIUM=sd_card` 时追加由当前分区表派生的
> `sd_parts=mmcblk1:...`（与首行一致，不再使用硬编码旧布局）。重复执行不会追加重复行。

**输出**

- `output/image/.env.txt`
- `output/image/env.img`

#### 3.9.2 rootfs 组装与 oem

**输入**

- `output/boards/<board-id>/stage/rootfs/`
- `output/boards/<board-id>/build/work/media/{root,bin,lib,share,usr,...}`
- `output/boards/<board-id>/build/work/sysdrv/kernel_drv_ko/`
- `SDK_ROOT_DIR/external/`
- `output/boards/<board-id>/build/out/S20linkmount`
- `RK_CAMERA_SENSOR_IQFILES`、`RK_CAMERA_SENSOR_CAC_BIN`
- 板级脚本（位于 `project/rootfs/scripts/`）：
  - `RK_PRE_BUILD_OEM_SCRIPT`（fastboot solution 使用 `solutions/fastboot/hooks/pre-oem.sh`
    裁剪调试工具/VQE 模型，使 legacy busybox rootfs 适配 20M ramdisk）
  - `RK_PRE_BUILD_USERDATA_SCRIPT`
  - `RK_POST_BUILD_SCRIPT`（fastboot 的 `solutions/fastboot/hooks/post-build.sh` 由约定自动发现）
  - 钩子调用上下文：`HOOK_PHASE`、`HOOK_STAGE_ROOTFS`、`HOOK_STAGE_OEM`、
    `HOOK_STAGE_USERDATA`、`HOOK_OUTPUT_IMAGE`、`HOOK_BOARD_ID`、`HOOK_BOOT_MEDIUM` 等，
    旧 `RK_PROJECT_PACKAGE_*` 等变量在迁移期继续提供
- `RK_BUILD_APP_TO_OEM_PARTITION`

**输出/修改**

- `output/boards/<board-id>/stage/rootfs/` 增加/修改：
  - `bin/sdkinfo`
  - `etc/init.d/S20linkmount`
  - `etc/profile.d/enable_coredump.sh`
  - `usr/bin/coredump2sd.sh`
  - `etc/iqfiles` 符号链接（若 oem 有 iqfiles）
  - app/media 的 root 文件
- `output/boards/<board-id>/stage/oem/`：
  - `usr/ko/`（内核模块）
  - `usr/bin/`、`usr/lib/`、`usr/share/`、`usr/etc/`
  - `usr/share/iqfiles/`
  - app/media 的安装内容
- 若 `RK_BUILD_APP_TO_OEM_PARTITION=y`：
  - 生成 `output/image/oem.img`
- 否则先清理旧 `rootfs/oem`，再把本次 `stage/oem/` 合并回 `rootfs/oem`
- `output/boards/<board-id>/stage/userdata/`（每次打包前清空重建，避免旧文件残留）：
  - 从 `output/boards/<board-id>/build/work/media/install_to_userdata` 复制
- 分区镜像：
  - `output/image/rootfs.img`
  - `output/image/oem.img`（独立 oem 分区时）
  - `output/image/userdata.img`

#### 3.9.3 tftp/sd/ota

**输入**

- `output/image/` 下各分区镜像
- `output/boards/<board-id>/build/work/sysdrv/bin/pc/mk-tftp_sd_update.sh`
- `GLOBAL_PARTITIONS`
- 可选 `output/boards/<board-id>/build/out/ramdisk/RK_OTA_update.sh`

**输出**

- `output/image/tftp_update.txt`
- `output/image/sd_update.txt`
- 可选 `output/image/update_ota.tar`
- 可选 `output/image/sd_update.img`（sd_card）

#### 3.9.4 update.img

**输入**

- `output/image/`：
  - `env.img`、`idblock.img`、`uboot.img`、`boot.img`、`oem.img`、`userdata.img`
  - `rootfs.img`、`download.bin`
- `tools/linux/Linux_Pack_Firmware/mk-update_pack.sh`

**输出**

- `output/image/package-file`
- `output/image/update.img`
- 对 SPI NAND：
  - 将 `oem.img`/`rootfs.img`/`userdata.img` 软链接替换为真实文件
  - 清理临时 `*.ubi` 文件
- stage stamps：`output/boards/<board-id>/build/out/stamps/updateimg.stamp`、`firmware.stamp`

## 4. 最终输出目录

以当前配置为例（`<board-id>` 为当前板级配置 ID）：

```text
output/
├─ boards/
│  └─ <board-id>/
│     ├─ config/
│     │  ├─ inputs.mk             # 稳定配置输入（board/storage/features/solution）
│     │  ├─ paths.mk              # 派生路径、staging 与内部状态
│     │  ├─ board.mk              # 兼容聚合入口（include 上面两个文件）
│     │  └─ resolved.mk           # 完整配置快照（检查/调试）
│     │  └─ manifest.txt          # 组合/分区/fragment 摘要
│     ├─ image/                   # 最终固件输出
│     │  ├─ update.img            # 完整升级固件
│     │  ├─ boot.img              # 内核 FIT 镜像
│     │  ├─ rootfs.img            # rootfs 分区镜像
│     │  ├─ oem.img               # oem 分区镜像
│     │  ├─ userdata.img          # userdata 分区镜像
│     │  ├─ uboot.img / idblock.img / download.bin / env.img
│     │  ├─ package-file / tftp_update.txt / sd_update.txt
│     │  └─ ...
│     ├─ build/
│     │  ├─ out/                  # stamps、S20linkmount、wifi、apps、ramdisk/fastboot
│     │  ├─ buildroot/
│     │  │  └─ buildroot-2025.02.21/ # 该板独立 Buildroot 源码与编译树
│     │  └─ work/
│     │     ├─ sysdrv/            # SYSDRV_OUT_DIR（bin/{pc,board}、image、rootfs、kernel_drv_ko）
│     │     ├─ kernel_src/        # patch 后的内核源码工作树
│     │     ├─ objs_kernel/       # 内核 O= 目录
│     │     ├─ uboot/             # U-Boot 工作树 + rkbin 副本
│     │     └─ media/ media_pkg/ media_build/
│     ├─ stage/
│     │  ├─ rootfs/               # 最终 rootfs 组装树（含 overlay/驱动/启动脚本）
│     │  ├─ oem/                  # OEM 分区内容（ko/媒体/IQ 等）
│     │  ├─ userdata/             # userdata 分区内容
│     │  ├─ boot/                 # 调试安装物：vmlinux/dtb/uboot.debug.tar.bz2
│     │  └─ recovery_rootfs/      # 可选 recovery tiny rootfs
│     ├─ work -> build/work       # 兼容符号链接
│     ├─ out -> build/out         # 兼容符号链接
│     └─ buildroot -> build/buildroot # 兼容符号链接
├─ out -> boards/<当前板>/out      # 兼容符号链接（最近一次实际构建）
├─ image -> boards/<当前板>/image  # 兼容符号链接
├─ config -> boards/<当前板>/config
└─ current -> boards/<当前板>      # 当前板输出目录快捷入口
```

> 旧扁平输出不再自动迁移：若发现非符号链接的旧 `output/{out,image,config}` 或
> `sysdrv/source/buildroot` 等遗留布局，`build.sh` 会直接报错，需手工迁移或清理。
> 板根 `work`/`out`/`buildroot` 与顶层 `output/{out,image,config,current}` 仅为兼容符号链接；
> 打包只读取 `stage/` 与 `build/work/`。

## 5. 中间目录与源码树副作用

| 目录/文件 | 说明 |
| --- | --- |
| `output/boards/<board>/build/work/sysdrv/` | sysdrv 中间输出（`SYSDRV_OUT_DIR`）；pc 工具/驱动/rootfs 由打包阶段直接引用或复制到 `stage/` |
| `output/boards/<board>/build/work/objs_kernel/` | 内核 out-of-tree 构建目录（recovery 为 `objs_kernel_recovery`） |
| `output/boards/<board>/build/buildroot/buildroot-2025.02.21/` | 解压的 Buildroot 源码和构建目录，`output/` 在其内部 |
| `output/boards/<board>/build/work/media_pkg/`、`media_build/` | 媒体组件独立输出与 CMake 构建目录；汇总到 `build/work/media` |
| `output/boards/<board>/build/out/wifi/` | 生成的 `wpa_supplicant.conf`（不再写源码树） |
| `sysdrv/source/kernel/` | 只读 vendor 基线；构建在 `<RK_WORK_DIR>/kernel_src/` 应用 patch 后编译，不再修改 vendor 树 |
| `sysdrv/drv_ko/` | 驱动源码与 `out/` 中间 staging；当前仍位于源码目录，后续可继续隔离 |
| `sysdrv/source/buildroot/` | 已移除；Buildroot 只解压/构建在板级 `output/boards/<board>/build/buildroot/` |
| `media/`、`project/app/` 下旧 `<pkg>/out`、`build` | 升级前遗留的忽略目录，新构建不再使用，可安全清理 |

> 媒体目录说明见 [media/README.md](../../media/README.md)；已知遗留项见 [工程整理 Backlog](../history/backlog.md)（如 P0.9 fastboot 驱动工作树副作用、预编译资源与
> 工具链边界整理）。

## 6. Stage stamp 机制

- 每个成功的构建阶段由 `finish_build` 写入：
  ```text
  output/boards/<board-id>/build/out/stamps/<stage>.stamp
  # 兼容路径：output/out/stamps/<stage>.stamp
  ```
- stamp 第一列为**板级配置快照摘要**（`board_config_fingerprint`，由 `inputs.mk` +
  `paths.mk` 计算），第二列为**阶段输入文件内容摘要**（`stage_dependency_fingerprint`）：
  - 第一列对所有阶段使用同一份配置快照；任何 BoardConfig/profile/feature/solution
    或派生分区配置变化都会使已有 stage stamp 失效，避免维护分散的变量白名单；这是
    偏保守但更简单、不会漏检的取舍；
  - 第二列按阶段散列输入文件：
    - `uboot` = U-Boot 板级配置、`project/patches/uboot`、`build-dtb.sh`/`sync-patched-source.sh`；
    - `kernel` = DTS/DTSI、kernel config fragment、`project/patches/linux`、
      solution kernel、`build-dtb.sh`/`sync-patched-source.sh`；
    - `rootfs` = `project/buildroot`、`rootfs/overlays`、`patches/buildroot`、
      fragment 合并脚本、solution rootfs/modules/hooks/buildroot/scripts；legacy BusyBox
      时还包括 `sysdrv/tools/board` 与 `sysdrv/legacy/rootfs.mk`；
    - `driver` = 内核配置/patch、solution kernel/modules、`sysdrv/drv_ko`；
    - `media` = media Makefile/Makefile.param/cfg/组件 Makefile（C 源码/预编译资源
      不在摘要内，改源码后需显式重建 `./build.sh media`）。
- `stage` 包括：
  `uboot`、`kernel`、`driver`（modules）、`rootfs`、`sysdrv`、`recovery`、`media`、`meta`、`env`、`tool`、`ota`、`updateimg`、`firmware` 等
- 板级输出目录统一在 `output/boards/<board-id>/`，旧格式目录不再迁移。
- `build_firmware` 在打包前检查 `uboot`、`kernel`、`driver`、`rootfs`、`media`
  （`RK_ENABLE_RECOVERY=y` 时还包括 `recovery`）：
  - stamp 缺失：直接失败
  - 板级配置快照变化（任一 BoardConfig/profile/feature/solution 变化）：直接失败；
    需重建所有作为固件输入的阶段，避免跨阶段配置漂移漏检
  - 对应阶段输入文件内容变化（例如修改 DTS 只影响 `kernel`，修改 U-Boot fragment
    只影响 `uboot`，修改 overlay 只影响 `rootfs`）：由第二列摘要直接失败
  - 必须重建对应阶段（`./build.sh uboot|kernel|modules|rootfs|media`）后再执行
    `./build.sh firmware`。
- `clean` 与 stamp 的关系：`./build.sh clean <stage>` 会在删除阶段产物的同时删除对应
  stamp（`clean kernel` 同时失效 `kernel`/`driver`，`clean sysdrv` 失效 sysdrv 相关
  main stages），避免清理后仍被当成可打包产物。
- 钩子执行环境：`run_hook_script`/`run_solution_hook` 通过 `env -i` 隔离环境，但会
  继承已导出的 `RK_*`/`LF_*` 配置并叠加固定 `HOOK_*` 上下文；显式指定但缺失的 hook
  脚本会直接报错，不再静默跳过。
- 已知限制与后续优化（依赖覆盖范围、并发构建锁、ARM64 泛化等）见
  [编译系统审计与修复记录](../history/build-system-audit.md#5-当前仍存在的设计限制与后续建议)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
