# `sysdrv/` 目录说明

`sysdrv/` 负责底层系统驱动栈的构建：U-Boot、Linux 内核、Buildroot/busybox rootfs、
内核模块/外置驱动、板上工具和宿主机镜像工具。它既可以通过 `./build.sh` 调用，也可以
在 `output/config/board.mk` 已生成后直接用 `make -C sysdrv` 调用。

## 1. 顶层入口与配置

```text
sysdrv/
├── Makefile                 # 顶层入口，只包含 mk/*.mk，提供单阶段目标与 clean/info/help
├── Makefile.param           # 平台/工具链/公共变量与拷贝宏
├── cfg/
│   ├── cfg.mk               # 老平台/启动介质默认配置（evb/emmc 等）
│   └── package.mk           # 板上工具包的 RK_ENABLE_* 开关映射
├── mk/                      # 拆分后的各阶段 Makefile
├── legacy/
│   └── rootfs.mk            # 旧 busybox rootfs 构建路径（仅 busybox 模式加载；custom 已移除）
├── drv_ko/                  # 外置内核驱动（rockit/kmpp/wifi/motor）
├── source/                  # U-Boot、内核、MCU 源码；Buildroot 解压目录（构建时）
├── tools/
│   ├── board/               # 运行在单板上的工具源码与预置资源
│   └── pc/                  # 运行在宿主机上的镜像/打包工具
├── out/                     # 旧版共享中间输出，迁移到板级输出后不再作为主输出使用
└── readme_cn.txt / readme_en.txt  # 原厂 sysdrv 说明（部分路径已过时）
```

### 1.1 配置加载顺序

`sysdrv/Makefile` 首先通过 `project/mk/board_config.mk` 加载
`output/config/board.mk`（由 `project/build.sh` 生成），随后：

1. `sysdrv/mk/config.mk` 将 `RK_*` 变量映射为 `SYSDRV_*`，并加载
   `sysdrv/tools/board` 等所需的平台配置。
2. `sysdrv/mk/config.mk` 在中间位置 `include sysdrv/Makefile.param`，
   由它设置交叉工具链、并行数、公共宏（`MAROC_COPY_PKG_TO_SYSDRV_OUTPUT` 等）。
3. 仅当 `TARGET_ROOTFS=busybox` 时额外包含 `sysdrv/legacy/rootfs.mk`；其他 rootfs 类型会明确报错。

关键变量：

| 变量 | 说明 |
| --- | --- |
| `RK_CHIP` / `CHIP` | 芯片，从 board.mk 读取；缺失会报错 |
| `RK_TOOLCHAIN_CROSS` / `SYSDRV_CROSS` | 交叉工具链前缀 |
| `RK_LIBC_TYPE` / `SYSDRV_LIB_TYPE` | `uclibc` / `glibc`（保留旧拼写 `RK_LIBC_TPYE` 兼容） |
| `RK_BOOT_MEDIUM` / `BOOT_MEDIUM` | `emmc` / `spi_nor` / `spi_nand` / `slc_nand` |
| `RK_KERNEL_DEFCONFIG` / `KERNEL_CFG` | 内核 defconfig |
| `RK_KERNEL_DTS` / `KERNEL_DTS` | 设备树 |
| `RK_UBOOT_DEFCONFIG` / `UBOOT_CFG` | U-Boot defconfig |
| `RK_BUILDROOT_DEFCONFIG` / `BUILDROOT_DEFCONFIG` | Buildroot defconfig 名 |
| `SYSDRV_OUT_DIR` | sysdrv 中间输出目录，默认 `sysdrv/out`；`build.sh` 设置为板级 `<RK_WORK_DIR>/sysdrv` |
| `SYSDRV_KERNEL_OBJS_BASE` | 内核构建目录基址；默认 `sysdrv/source`，`build.sh` 设置为 `<RK_WORK_DIR>` |
| `SYSDRV_KERNEL_OBJS_OUTPUT_DIR` | 内核 O= 目录：`.../objs_kernel`，recovery 为 `.../objs_kernel_recovery` |
| `BUILDROOT_DIR` | Buildroot 解压/构建根目录；默认 `sysdrv/source/buildroot`，`build.sh` 设置为 `<RK_OUTPUT_ROOT>/buildroot` |

> 直接 `make -C sysdrv <target>` 依赖 `output/config/board.mk`；若缺失且没有 `RK_CHIP`，
> `project/mk/board_config.mk` 会明确报错，而不会静默回退到 evb/emmc 默认配置。

## 2. `sysdrv/mk/` 阶段划分

| 文件 | 目标/职责 |
| --- | --- |
| `targets.mk` | `clean`、`distclean`、`info`、`help`（默认 `help`）；不再提供旧的 `all` 组合编排 |
| `config.mk` | 板级配置到 `SYSDRV_*` 的映射、编译落盘路径、分区变量、驱动模块路径 |
| `prepare.mk` | `prepare`：创建 `SYSDRV_DIR_OUT_{IMAGE,BOARD,PC,ROOTFS}` |
| `uboot.mk` | `uboot_prepare_src`（建板级 `build/work/uboot/u-boot` 与 `rkbin`，应用 `project/patches/uboot/`）、`uboot`：调用工作树 `make.sh`，复制 `uboot.img`、`idblock.img`、`download.bin` |
| `kernel.mk` | `kernel_prepare_src`（从 vendor 基线建板级 `build/work/kernel_src` 并应用 `project/patches/linux/`）、`kernel`、`kernel_menuconfig`、`kernel_savedefconfig`、`kernel_clean` |
| `buildroot.mk` | `rootfs_prepare`、`buildroot_create`、`buildroot`、`buildroot_menuconfig`、`buildroot_savedefconfig`、`buildroot_clean` |
| `rootfs.mk` | `rootfs`：在 `build/work/sysdrv/rootfs_<libc>_<chip>/` 生成 rootfs、调用 `rootfs_{ubi,jffs2,squashfs,erofs,ext4,initramfs}`、`strip` |
| `tools.mk` | `pctools`、`boardtools` 及其 clean；包含 `tools/pc`、`tools/board` 的聚合 Makefile |
| `drv.mk` | `drv`：编译内核模块并安装外置驱动到 `SYSDRV_KERNEL_MOD_PATH`、`drv_clean` |
| `clean.mk` | `out_clean`、`printvars`（调试变量打印） |
| `legacy/rootfs.mk` | 旧 busybox rootfs：`busybox`、`busybox_menuconfig`、`busybox_clean`（`custom` 已移除） |

典型依赖关系：

```text
uboot   -> prepare -> copy u-boot 产物到 SYSDRV_DIR_OUT_IMAGE / 输出 image
kernel  -> prepare -> make O=<SYSDRV_KERNEL_OBJS_OUTPUT_DIR> -C source/kernel
rootfs  -> ROOTFS_BUILD_ENV：
             Buildroot: rootfs_prepare pctools buildroot boardtools drv
             Busybox:   rootfs_prepare pctools busybox   boardtools drv
             drv/boardtools/pctools 等阶段目标仍可单独调用
drv     -> prepare -> 内核 modules + 外置驱动模块 -> kernel_drv_ko
pctools -> prepare -> 构建 tools/pc 下宿主机工具
boardtools -> 按 RK_ENABLE_* / 启动介质选择性构建 tools/board
```

> `env.img` 由 `project/scripts/lib/build.sh::build_env` 使用 `RK_PARTITION_*` 派生的
> `SYS_BOOTARGS` 直接生成；旧的 `sysdrv/mk/env.mk` 和 `make -C sysdrv env` 已删除。
> 完整构建/打包统一走 `./build.sh --board ... all|firmware`，`sysdrv` 只提供单阶段入口。

`rootfs.mk` 的最终 `rootfs` 目标在 `output/boards/<board>/build/work/sysdrv/rootfs_<libc>_<chip>/`
生成 rootfs 目录（不再生成中间 tar）；随后 `project/scripts/lib/build.sh::build_rootfs`
直接复制到 `output/boards/<board>/stage/rootfs/` 供固件打包。

## 3. `sysdrv/source/`

| 路径 | 内容 |
| --- | --- |
| `source/uboot/u-boot/` | U-Boot 干净 vendor 基线，只读；Luckfox 板级 DTS/defconfig/fragment 在 `project/boards/<soc>/common|board>/uboot/` |
| `source/uboot/rkbin/` | Rockchip 预编译 loader/工具与 `RKBOOT/*.ini`，只读基线；构建复制到板级工作区使用 |
| `source/kernel/` | Linux 5.10 干净 vendor 基线，只读；板级 DTS/DTSI 与 fragment 在 `project/boards/`，项目源码 patch 在 `project/patches/linux/5.10.160/` |
| `source/mcu/` | RT-Thread MCU 工程（`build.sh` + `rt-thread/` + `project/`），由 `./build.sh mcu` 调用；首次需要下载 RISC-V 工具链 |
| `source/buildroot/` | 已删除旧版共享 Buildroot 工作目录/兼容 symlink；Buildroot 只使用 `output/boards/<board>/build/buildroot/buildroot-2025.02.21/` |

> 内核源码工作树在 `output/boards/<board>/build/work/kernel_src/`，内核 out 目录在
> `output/boards/<board>/build/work/objs_kernel/`（recovery 为 `objs_kernel_recovery`）；
> U-Boot 工作树与 `rkbin` 副本在 `output/boards/<board>/build/work/uboot/`。构建通过
> `project/scripts/sync-patched-source.sh` 从 vendor 基线创建板级工作树并应用 patch，
> 不再修改 `sysdrv/source` 树。Buildroot 源码树解压到
> `output/boards/<board>/build/buildroot/buildroot-2025.02.21/`。

## 4. `sysdrv/drv_ko/`

外置内核驱动源码与打包脚本：

| 子目录 | 内容 |
| --- | --- |
| `rockit/` | Rockchip 媒体内核驱动 `rockit-ko`（源码包或 `release_rockit-ko_rv1106_arm_asm/` 等预置发布目录） |
| `kmpp/` | Rockchip MPP 内核驱动 `kmpp`（同理有 release 目录） |
| `wifi/` | 多种 Wi-Fi 芯片驱动分支：`aic8800dc`、`aic8800_netdrv`、`aic8800_usb`、`atbm`、`atbm6441`、`bcmdhd`、`bcmdhd_chipalive`、`hichannel`、`rtl8188ftv`、`rtl8189fs`、`ssv6115`、`ssv6x5x` 等；具体编译哪些由 `RK_ENABLE_WIFI_CHIP` 等配置控制 |
| `motor/` | 步进电机驱动模块及用户态样例/库 |
| `insmod_ko.sh` | 板端顺序加载驱动（摄像头、rk_dvbm、videobuf2、rga/mpp/rknpu、rockit、wifi 等） |
| `out/` | 驱动编译中间结果（后续复制到 `kernel_drv_ko`） |

- `SYSDRV_DRIVER_MODULE` / `RK_ENABLE_FASTBOOT` 决定是否编译外置模块；`drv` 目标先编译
  内核模块，再调用 `sysdrv/drv_ko/Makefile`。
- 当前 fastboot + `rockit/kmpp` 路径仍通过在 kernel `drivers/` 下建立符号链接并在
  `drivers/Makefile` 追加条目来编译（后续计划改为 out-of-tree/staging 方式），这是
  `docs/backlog.md` 中尚未完成的源码树副作用项。
- `kernel_drv_ko` 作为模块汇总输出位于
  `output/boards/<board>/build/work/sysdrv/kernel_drv_ko/`，打包时直接复制到
  `stage/oem/usr/ko/`，不再经过 `out/sysdrv_out` 镜像目录。

## 5. `sysdrv/tools/board/` —— 板端工具与资源

由 `Makefile.tools.board.mk` 聚合，按 `RK_ENABLE_*`、`BOOT_MEDIUM` 选择性构建并安装到
`SYSDRV_DIR_OUT_ROOTFS`：

| 组件 | 作用 | 主要开关/条件 |
| --- | --- | --- |
| `toolkits/` | 板端通用工具（`io`、`rk-reboot` 等）、OpenSSL/zlib 等打包 | 总是构建 |
| `buildroot/` | Buildroot 2025.02.21 源码包、`external/`（BR2_EXTERNAL 定制）、busybox 配置/补丁、字体 | `TARGET_ROOTFS=buildroot` |
| `busybox/` | 旧 busybox 配置/补丁/init（legacy rootfs 和 recovery tiny rootfs 仍使用） | legacy / recovery |
| `eudev/` | udev 设备管理 | `RK_ENABLE_EUDEV=y` |
| `android-tools/` | adb 工具及 USB 配置脚本 | `RK_ENABLE_ADBD=y` |
| `gdb/` | gdbserver/gdb 调试工具 | `RK_ENABLE_GDB=y` |
| `rk_ota/` | OTA 升级工具 | `RK_ENABLE_OTA=y` |
| `rockchip_test/` | DDR/CPU/reboot/flash 压测 | `RK_ENABLE_ROCKCHIP_TEST=y` |
| `memtester/`、`stressapptest/`、`sysstat/`、`fio/`、`strace/` | 性能与调试工具 | 各自开关 |
| `e2fsprogs/` | ext2/3/4 文件系统工具 | `BOOT_MEDIUM=emmc` |
| `mtd-utils/`、`idb_bootconfig/` | jffs2/ubifs/UBI 工具、SPI NOR idb 配置 | `spi_nand/slc_nand/spi_nor`；SPI NOR RV1106 额外构建 `idb_bootconfig` |
| `dosfstools/`、`exfatprogs/`、`i2c-tools/` | FAT/exFAT/I2C 工具 | 默认或开关 |
| `rndis/` | RNDIS USB 网卡脚本 | `RK_ENABLE_RNDIS=y` |
| `emmc/`、`ubuntu/` | 板级脚本/文件系统参考资源 | 作为资源/脚本使用 |
| `mirror_select/` | Buildroot 镜像源探测脚本（当前构建流程不再自动调用） | 仅保留脚本 |

开关映射集中在 `sysdrv/cfg/package.mk`（例如 `RK_ENABLE_EUDEV` -> `ENABLE_EUDEV` 等）。

## 6. `sysdrv/tools/pc/` —— 宿主机工具

由 `Makefile.tools.pc.mk` 聚合，`pctools` 目标构建/复制到
`SYSDRV_DIR_OUT_PC = <SYSDRV_OUT_DIR>/bin/pc`：

- `uboot_tools/`：`mkimage`、`mkenvimage`
- `mksquashfs/`：`mksquashfs`、`unsquashfs`、`mkfs_squashfs.sh`
- `e2fsprogs/`：`mkfs.ext4`、`fsck.ext*`、`mkfs_ext4.sh` 等
- `mtd-utils/`：`mkfs.jffs2`、`mkfs.ubifs`、`ubinize`、`mkfs_ubi.sh`、`mkfs_jffs2.sh`
- `erofs-utils/`：`mkfs.erofs`、`mkfs_erofs.sh`
- `cramfs_tool/`：`mkfs.cramfs`
- `genromfs/`：`genromfs`、`mkfs_romfs.sh`
- `initramfs/`：`mkfs_initramfs.sh`
- `toolkits/`：分区解析 `partition_common.sh`、`get_part_info.sh`、`lz4`、
  `resource_tool`、`repack_bootimg.sh`、`update_dtb_bootargs.sh` 等

这些工具在 `build.sh` 中通过 `RK_PROJECT_PATH_PC_TOOLS` 使用；`sysdrv/Makefile.param`
也会把工具目录加入 `PATH`。

## 7. `sysdrv/cfg/` 与 legacy 路径

- `cfg/cfg.mk`：原厂按芯片/启动介质/工具链的默认配置（evb/emmc 默认 defconfig、分区等）。
  当前由 BoardConfig -> `board.mk` 提供最终配置，`cfg.mk` 仅作为缺失变量的兜底层。
- `cfg/package.mk`：板上工具开关的集中映射。
- `legacy/rootfs.mk`：仅保留旧 `busybox` rootfs 构建路径；Buildroot 模式下不包含，
  以免 legacy rootfs/toolchain runtime 混入 Buildroot 结果。旧 `custom` rootfs 路径
  （无目录/无板级配置引用，且 `custom` 目标在归档缺失时静默生成空 rootfs）已移除，
  非法 `LF_TARGET_ROOTFS` 会由 `sysdrv/mk/config.mk` 直接报错。

### 7.1 legacy busybox / custom rootfs 评估结论

| 路径 | 当前引用 | 处理 |
| --- | --- | --- |
| `custom` rootfs | 无 BoardConfig、无 `tools/board/custom*` 资产；仅残留 `custom` 目标/注释/变量 | **已移除**，不是受支持构建路径 |
| `busybox` rootfs | `BoardConfig-SPI_NAND-Busybox-RV1106_Luckfox_Pico_Pro_Max-IPC_FASTBOOT.mk`、`BoardConfig-EMMC-Busybox-RV1106_Luckfox_Pico_Ultra-IPC_FASTBOOT.mk`；`build_recovery` 通过 `busybox` 目标构建 recovery tiny rootfs | **暂保留为 legacy**，但仅限 `LF_TARGET_ROOTFS=busybox` 时加载 |

> 说明：是 FASTBOOT 板级配置显式选择了 `LF_TARGET_ROOTFS=busybox`，才触发 legacy
> BusyBox 路径；Thunder Boot 本身并不强制要求 BusyBox，也不要求旧 BusyBox 的 10 个补丁。
> `0009-halt-Support-rebooting-with-arg.patch`（`reboot loader` 支持）只是便利补丁，
> 已同时迁移到 Buildroot BusyBox 1.37.0（`0101-halt-Support-rebooting-with-arg.patch`），
> 并且当前又提供了独立工具 `rk-reboot`。

后续归档/移除 busybox 路径的前置条件：

1. 明确两个 FASTBOOT 板型是否退役，或将其 rootfs 迁移到 Buildroot 方案。
2. 为 recovery tiny rootfs 提供独立构建目标（当前 Buildroot + `RK_ENABLE_RECOVERY=y`
   会因未包含 `legacy/rootfs.mk` 而找不到 `busybox` 目标；目前也没有板级配置启用
   `RK_ENABLE_RECOVERY`）。
3. 将 `sysdrv/tools/board/busybox/` 资源、`build_recovery` 及 `project/scripts` 中相关
   条件分支一并归档，避免留下半启用路径。

## 8. 常见直接调用与调试

```bash
# 只生成/使用板级配置后，直接构建 sysdrv 某阶段
make -C sysdrv info
make -C sysdrv kernel
make -C sysdrv uboot
make -C sysdrv rootfs
make -C sysdrv pctools

# 打印 Makefile 解析后的变量（需先有 output/config/board.mk）
make -C sysdrv printvars VARS='SYSDRV_OUT_DIR SYSDRV_KERNEL_OBJS_OUTPUT_DIR BUILDROOT_DIR'

# 清理
make -C sysdrv clean
make -C sysdrv distclean
```

`make -C sysdrv` 不带目标时只打印 `help`；旧 `all`/`env` 组合目标已移除。

注意：直接 `make -C sysdrv` 不会经过 `project/build.sh` 的配置选择与 `__PREPARE_BOARD_CFG`，
因此需要先通过 `./build.sh lunch`（或 `./build.sh <cmd>`）生成 `board.mk` 和目标板输出布局。
