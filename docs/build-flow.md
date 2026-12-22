# SDK 编译与打包流程（详细输入/输出）

本文档以当前目标板配置为例说明：

- 开发板：RV1106 Luckfox Pico Pro Max
- 存储：SPI NAND
- rootfs：Buildroot
- 工具链：`arm-rockchip830-linux-uclibcgnueabihf`

同时描述各阶段的入口命令、输入文件、输出文件以及中间目录。

> **输出路径约定**：从当前板级隔离改造开始，所有产物的真实位置都在
> `output/boards/<board-id>/` 下：
>
> - `output/boards/<board-id>/build/work/`：sysdrv、内核、驱动、media/app 中间目录
> - `output/boards/<board-id>/build/buildroot/`：该板独立解压/编译的 Buildroot
> - `output/boards/<board-id>/build/out/`：stamps、打包输入、app 构建输出、启动脚本
> - `output/boards/<board-id>/stage/`：最终组装区 `rootfs/`、`oem/`、`userdata/`、`boot/`
> - `output/boards/<board-id>/image/`：最终固件
> - `output/boards/<board-id>/config/board.mk`：自动生成的板级配置
>
> 板根目录 `work`/`out`/`buildroot` 保留为指向 `build/*` 的兼容符号链接；
> 根目录 `output/out`、`output/image`、`output/config` 是指向最近一次实际构建板的兼容链接。
> 其中 `<board-id>` 为 BoardConfig 去掉 `BoardConfig-` 前缀和 `.mk` 后缀后的名称。

## 1. 总入口与配置流

### 1.1 命令入口

```text
./build.sh -> project/build.sh
```

主要命令：

| 命令 | 作用 |
| --- | --- |
| `./build.sh all` | 按顺序编译并打包完整固件 |
| `./build.sh sysdrv` | uboot + kernel + rootfs + recovery |
| `./build.sh uboot` | 只编译 U-Boot |
| `./build.sh kernel` | 只编译内核和内核镜像 |
| `./build.sh rootfs` | 编译 sysdrv rootfs（Buildroot/工具/驱动）并复制到板级 `stage/rootfs/` |
| `./build.sh driver` | 编译内核与外部驱动模块 |
| `./build.sh media` | 编译 Rockchip 媒体库和示例 |
| `./build.sh env` | 生成 `env.img` |
| `./build.sh firmware` | 组装 rootfs/oem/userdata，打包分区镜像和 `update.img` |
| `./build.sh info` | 只读显示当前配置（不写构建产物） |
| `./build.sh --board <config> <cmd>` | 临时指定 BoardConfig，不修改 `.BoardConfig.mk` 符号链接 |
| `./build.sh tool` | 构建宿主机打包工具 |

### 1.2 板级配置选择

配置来源优先级/流程：

1. `--board <path|filename>` 指定的 BoardConfig；否则使用 `.BoardConfig.mk` 符号链接指向的 BoardConfig。
2. `build.sh` `source` 该 target 文件，由 `config_model.sh` 依次加载 SoC common、
   `board.mk`、`profiles/storage.mk`、`profiles/system.mk`、`profiles/features.mk`，
   得到 `RK_*` / `LF_*` 环境变量。
3. `build.sh` 计算派生变量：
   - `RK_JOBS`：`CPU 核数 / 2 + 1`
   - `RK_LIBC_TYPE`：由工具链名称推导（当前为 `uclibc`）
   - 输出路径：`RK_PROJECT_OUTPUT`、`RK_PROJECT_OUTPUT_IMAGE`、`RK_PROJECT_PATH_*` 等
   - 分区派生信息：`RK_PARTITION_ARGS`、`RK_KERNEL_CMDLINE_FRAGMENT`、`RK_PROJECT_ROOTFS_TYPE`、`SYS_BOOTARGS`、`ENV_SIZE` 等
4. 构建命令执行 `__PREPARE_BOARD_CFG` 并生成：
   - `output/boards/<board-id>/config/board.mk`（兼容路径 `output/config/board.mk`）
   - `output/image/.env.txt`
   - `output/boards/<board-id>/build/out/S20linkmount`
   - recovery 相关脚本（若开启 recovery）

> 只读命令 `info`/`check` 等不会执行上述文件写入。

### 1.3 统一配置加载

`project/mk/board_config.mk` 被以下 Makefile 统一加载：

- `sysdrv/Makefile`（其配置与各阶段 target 分布在 `sysdrv/mk/*.mk`）
- `sysdrv/Makefile.param`
- `media/Makefile.param`
- `project/app/Makefile.param`

公共颜色和并行数默认值统一由 `project/mk/common.mk` 提供。

加载行为：

- 优先读取 `output/config/board.mk`（即当前板 `output/boards/<board-id>/config/board.mk` 的兼容符号链接；变量采用 `?=` + `export`，当前 `build.sh` 环境优先）。
- 若 `board.mk` 不存在且未提供 `RK_CHIP`，直接报错，不再静默回退到
  `sysdrv/cfg/cfg.mk` 的 evb/emmc 默认配置。
- 自动将 SDK 工具链目录加入子进程 `PATH`，直接 `make` 也能找到交叉编译器。

### 1.4 关键配置变量

| 变量 | 当前值/含义 |
| --- | --- |
| `RK_BOARD_CONFIG_NAME` | 当前 BoardConfig 文件名 |
| `RK_CHIP` | `rv1106` |
| `RK_BOOT_MEDIUM` | `spi_nand` |
| `RK_BUILDROOT_DEFCONFIG` | `luckfox_pico_defconfig` |
| `RK_KERNEL_DEFCONFIG` | `luckfox_rv1106_linux_defconfig` |
| `RK_KERNEL_DTS` | `rv1106g-luckfox-pico-pro-max.dts` |
| `RK_PARTITION_CMD_IN_ENV` | 分区布局，当前为 256K(env), 256K@256K(idblock), 512K(uboot), 4M(boot), 30M(oem), 10M(userdata), 210M(rootfs) |
| `RK_PARTITION_FS_TYPE_CFG` | `rootfs@IGNORE@ubifs,oem@/oem@ubifs,userdata@/userdata@ubifs` |
| `RK_BUILD_APP_TO_OEM_PARTITION` | `y` |

> 媒体相关开关也可由 BoardConfig 通过 `export CONFIG_RK_*` / `export CONFIG_*`
> 覆盖；`build.sh` 会把 BoardConfig 导出的 `CONFIG_*` 一并写入
> `output/config/board.mk`，`media/cfg/cfg.mk` 只提供 `?=` 默认值。

## 2. 顶层构建图

```text
./build.sh all = build_all
│
├─ build_sysdrv
│  ├─ build_uboot
│  ├─ build_kernel
│  ├─ build_rootfs
│  │  └─ make rootfs -C sysdrv
│  │     ├─ rootfs_prepare
│  │     ├─ pctools
│  │     ├─ buildroot
│  │     ├─ boardtools
│  │     ├─ drv
│  │     └─ 生成 rootfs 目录并复制到 stage/rootfs
│  └─ build_recovery（仅 RK_ENABLE_RECOVERY=y）
│
├─ build_media
│  └─ make -C media
│
└─ build_firmware
   ├─ 检查 rootfs/media stage stamp
   ├─ build_env（生成 env.img）
   ├─ [fastboot 时 build_meta]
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
  - `e2fsprogs` 工具、`lz4`、`get_part_info.sh`、`partition_common.sh`、`repack_bootimg.sh`、`update_dtb_bootargs.sh` 等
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
- 可选 overlay：`RK_UBOOT_RKBIN_INI_OVERLAY` 或 fastboot 时生成的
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

### 3.3 Kernel

**入口**

`./build.sh kernel`、`build_sysdrv`、`build_driver`，或直接：

```bash
make -C sysdrv kernel
```

> 直接 make 依赖 `output/config/board.mk`（当前板兼容路径）；若缺失且未设置 `RK_CHIP` 会报错。

**输入**

- `sysdrv/source/kernel/` vendor 基线 + `project/patches/linux/5.10.160/` patches
- 板级工作树：`<RK_WORK_DIR>/kernel_src/`（硬链接基线 + patch + 外部 DTS/config）
- `RK_KERNEL_DEFCONFIG`（`arch/arm/configs/luckfox_rv1106_linux_defconfig`）
- `RK_KERNEL_DEFCONFIG_FRAGMENT`（当前为空）
- `RK_KERNEL_DTS`（`rv1106g-luckfox-pico-pro-max.dts`）
- `sysdrv/source/kernel/boot.its`
- `sysdrv/tools/pc/uboot_tools/mkimage`（显式 `MKIMAGE=` 传入）
- `RK_KERNEL_CMDLINE_FRAGMENT`（当前含分区/bootargs 参数）
- 内核 out 目录：`<RK_WORK_DIR>/objs_kernel/`（`SYSDRV_KERNEL_OBJS_OUTPUT_DIR`）
  - recovery 构建时使用 `<RK_WORK_DIR>/objs_kernel_recovery/`
- 外部驱动源码（仅 fastboot/`SYSDRV_DRIVER_MODULE=y` 时参与）：
  - `sysdrv/drv_ko/rockit/`
  - `sysdrv/drv_ko/kmpp/`

**流程**

1. 通过 `sync-patched-source.sh` 从 vendor 基线准备 `<RK_WORK_DIR>/kernel_src/` 并应用 patch
2. 在 `O=<RK_WORK_DIR>/objs_kernel` 下配置 defconfig/fragment（增量构建，不再每次 mrproper）
3. 构建 `rv1106g-luckfox-pico-pro-max.img`
   - 编译 `dtb`、`zImage`、`Image.gz`、`Image`
   - `scripts/mkimg` 生成 `resource.img`
   - 使用 `boot.its` + `mkimage` 生成 FIT `boot.img`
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
- `<RK_WORK_DIR>/sysdrv/image_<libc>_<chip>/boot.img`
- `<RK_WORK_DIR>/sysdrv/bin/board_<libc>_<chip>/`：
  - `Image`、`Image.gz`、`zImage`
  - `rv1106g-luckfox-pico-pro-max.dtb`
  - `resource.img`
  - `vmlinux`
- 复制到：
  - `output/image/boot.img`
  - `output/boards/<board-id>/stage/boot/`
    - `Image`、`Image.gz`、`zImage`、`rv1106g-luckfox-pico-pro-max.dtb`、`resource.img`、`vmlinux`
- stage stamp：`output/boards/<board-id>/build/out/stamps/kernel.stamp`

### 3.4 sysdrv rootfs 与 Buildroot

**入口**

`make rootfs -C sysdrv`（由 `./build.sh rootfs` / `build_sysdrv` 调用）

**前置依赖**

```text
rootfs_prepare  pctools  buildroot  boardtools  drv
```

#### 3.4.1 rootfs_prepare

- 输入：无（Buildroot 模式下只清理并创建 `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`）
- 输出：空的 `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`
- legacy `busybox` 模式才会额外解压 legacy rootfs/toolchain runtime（`custom` 路径已移除）

#### 3.4.2 Buildroot

**输入**

- `sysdrv/tools/board/buildroot/buildroot-2025.02.21.tar.gz`
  解压到 `output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/`（`BUILDROOT_DIR`）
- `BR2_EXTERNAL=project/buildroot/`：
  - `configs/luckfox_pico_defconfig`（由 `RK_BUILDROOT_DEFCONFIG` 选择）
  - `board/luckfox/busybox.config`
  - `board/luckfox/post-build.sh`
  - `board/luckfox/rootfs-overlay/`
  - `patches/`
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

#### 3.4.3 boardtools

**输入**

- `sysdrv/tools/board/` 下各组件（由板级变量/介质选择）：
  - `toolkits`、`rockchip_test`、`eudev`、`gdb`、`rndis`、`android-tools`、`rk_ota`、`e2fsprogs`、`sysstat`、`fio`、`i2c-tools`、`dosfstools`、`exfatprogs`、`mtd-utils`
- 控制变量：`RK_ENABLE_ROCKCHIP_TEST`、`RK_BOOT_MEDIUM`、`ENABLE_*` 等

**输出**

- 安装到 `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`（例如 `/rockchip_test`、`/lib/udev`、mtd 工具等）

#### 3.4.4 drv（内核模块）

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

#### 3.4.5 rootfs tar 与展开

**输入**

- `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>/`

**输出**

- `<RK_WORK_DIR>/sysdrv/rootfs_<libc>_<chip>.tar`
- `output/boards/<board-id>/build/work/sysdrv/rootfs_<libc>_<chip>/`
- `build_rootfs` 在 `build.sh` 中再展开到：
  - `output/boards/<board-id>/stage/rootfs/`（后续固件打包使用的根目录）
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
  - `project/scripts/<chip>-boot-tb.its`（fastboot 路径）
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

`./build.sh media` -> `make -C media`

**输入**

- `media/cfg/cfg.mk`（媒体包开关的 `?=` 默认来源，可被 BoardConfig 的 `CONFIG_*` 覆盖）
- `RK_CHIP` / `RK_TOOLCHAIN_CROSS`（来自 `output/config/board.mk`）
- `media/<component>/` 源码：
  - `alsa-lib`、`avs`、`common_algorithm`、`isp`、`iva`、`ive`、`libdrm`、`libv4l`、`luckfox`、`mpp`、`rga`、`rkpostisp`、`rockit`、`security`、`sysutils`、`samples`
- `RK_JOBS`（通过 `SYSDRV`/媒体 Makefile 使用）
- `CMAKE_POLICY_VERSION_MINIMUM=3.5`（CMake 4.x 兼容旧 CMakeLists）

**输出**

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
[applications.md](applications.md)。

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

- `build_firmware` 检查 stage stamp：`uboot`、`kernel`、`rootfs`、`media`
- stamp 记录当前板 `board.mk` 的 MD5 + 对应阶段输入摘要；缺失、配置变化或输入变化直接失败，提示先执行对应构建命令

#### 3.9.1 env.img

**输入**

- `RK_PARTITION_CMD_IN_ENV`
- `RK_PARTITION_FS_TYPE_CFG`
- `RK_KERNEL_CMDLINE_FRAGMENT` / `SYS_BOOTARGS`
- `output/boards/<board-id>/build/work/sysdrv/bin/pc/mkenvimage`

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
  - `RK_PRE_BUILD_OEM_SCRIPT`（fastboot 使用 `luckfox-rv1106-tb-pre-oem.sh` 裁剪
    调试工具/VQE 模型，使 legacy busybox rootfs 适配 20M ramdisk）
  - `RK_PRE_BUILD_USERDATA_SCRIPT`
  - `RK_POST_BUILD_SCRIPT`
- 模型过滤配置：`RK_AUDIO_MODEL`、`RK_AIISP_MODEL`、`RK_NPU_MODEL`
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
- `output/boards/<board-id>/stage/userdata/`：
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
│     │  └─ board.mk              # 自动生成的板级 Make 配置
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
│     │     ├─ media/ media_pkg/ media_build/
│     │     └─ app/ app_pkg/ app_build/
│     ├─ stage/
│     │  ├─ rootfs/               # 最终 rootfs 组装树（含 overlay/驱动/启动脚本）
│     │  ├─ oem/                  # OEM 分区内容（ko/媒体/IQ 等）
│     │  ├─ userdata/             # userdata 分区内容
│     │  └─ boot/                 # 调试安装物：vmlinux/dtb/uboot.debug.tar.bz2
│     ├─ work -> build/work       # 兼容符号链接
│     ├─ out -> build/out         # 兼容符号链接
│     └─ buildroot -> build/buildroot # 兼容符号链接
├─ out -> boards/<当前板>/out      # 兼容符号链接（最近一次实际构建）
├─ image -> boards/<当前板>/image  # 兼容符号链接
├─ config -> boards/<当前板>/config
└─ current -> boards/<当前板>      # 当前板输出目录快捷入口
```

> 旧版扁平输出（`output/out`、`output/image`、`sysdrv/out`、`sysdrv/source/objs_kernel`、
> `media/out` 等）以及板根的 `work/`、`out/`、`buildroot/` 会在首次构建时迁移到
> `output/boards/<board-id>/build/`，并保留兼容符号链接；旧的 `out/sysdrv_out`、
> `out/media_out`、`out/{oem,userdata}` 镜像目录已废弃，打包只读取 stage 与 build/work。

## 5. 中间目录与源码树副作用

| 目录/文件 | 说明 |
| --- | --- |
| `output/boards/<board>/build/work/sysdrv/` | sysdrv 中间输出（`SYSDRV_OUT_DIR`）；pc 工具/驱动/rootfs 由打包阶段直接引用或复制到 `stage/` |
| `output/boards/<board>/build/work/objs_kernel/` | 内核 out-of-tree 构建目录（recovery 为 `objs_kernel_recovery`） |
| `output/boards/<board>/build/buildroot/buildroot-2025.02.21/` | 解压的 Buildroot 源码和构建目录，`output/` 在其内部 |
| `output/boards/<board>/build/work/media_pkg/`、`media_build/` | 媒体组件独立输出与 CMake 构建目录；汇总到 `build/work/media` |
| `output/boards/<board>/build/work/app_pkg/`、`app_build/` | 应用组件独立输出与 CMake 构建目录；汇总到 `build/work/app` |
| `output/boards/<board>/build/out/wifi/` | 生成的 `wpa_supplicant.conf`（不再写源码树） |
| `sysdrv/source/kernel/` | 只读 vendor 基线；构建在 `<RK_WORK_DIR>/kernel_src/` 应用 patch 后编译，不再修改 vendor 树 |
| `sysdrv/drv_ko/` | 驱动源码与 `out/` 中间 staging；当前仍位于源码目录，后续可继续隔离 |
| `sysdrv/source/buildroot/` | 已移除；Buildroot 只解压/构建在板级 `output/boards/<board>/build/buildroot/` |
| `media/`、`project/app/` 下旧 `<pkg>/out`、`build` | 升级前遗留的忽略目录，新构建不再使用，可安全清理 |

> 当前仍保留的整理项见 `docs/backlog.md`，例如统一依赖图、fastboot 驱动源码树符号链接、
> 部分包内源码树临时产物、预编译资源与工具链边界等。

## 6. Stage stamp 机制

- 每个成功的构建阶段由 `finish_build` 写入：
  ```text
  output/boards/<board-id>/build/out/stamps/<stage>.stamp
  # 兼容路径：output/out/stamps/<stage>.stamp
  ```
- stamp 第一列为当前板 `output/boards/<board-id>/config/board.mk` 的 MD5，第二列为阶段输入摘要
  （`uboot` = U-Boot DTS/defconfig/fragment/patches，`kernel` = DTS/DTSI/kernel config fragment/linux patches，
  `rootfs` = Buildroot external + overlays + Buildroot patches，`media` = media Makefile/patches）
- `stage` 包括：
  `uboot`、`kernel`、`rootfs`、`sysdrv`、`recovery`、`media`、`meta`、`env`、`tool`、`ota`、`updateimg`、`firmware` 等
- `build_firmware` 在打包前检查 `uboot`、`kernel`、`rootfs`、`media`：
  - stamp 缺失：直接失败
  - `board.mk` MD5 变化（例如 DTS/fragment/分区表/BoardConfig 变化）：直接失败
  - 阶段输入文件内容变化（例如直接修改 DTS、kernel fragment、overlay、patch）：直接失败
  - 必须重建对应阶段（`./build.sh uboot|kernel|rootfs|media`）后再执行 `./build.sh firmware`。
