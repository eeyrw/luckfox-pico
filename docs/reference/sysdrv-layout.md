# `sysdrv/` 目录说明

> **读前提示**：这是 `sysdrv/` 的目录与阶段参考，第一次使用建议先看
> [入门指南](../getting-started/README.md)。记住 `sysdrv/source/` 是 vendor 只读基线，
> 项目差异应放在 `project/boards/`、`project/patches/` 或 `project/solutions/`。

`sysdrv/` 负责底层系统驱动栈的构建：U-Boot、Linux 内核、Buildroot/busybox rootfs、
内核模块/外置驱动、板上工具和宿主机镜像工具。它既可以通过 `./build.sh` 调用，也可以
在 `output/config/board.mk` 已生成后直接用 `make -C sysdrv` 调用。

## 1. 顶层入口与配置

```text
sysdrv/
├── Makefile                 # 顶层入口，只包含 mk/*.mk，提供单阶段目标与 clean/info/help
├── Makefile.param           # 平台/工具链/公共变量与拷贝宏
├── cfg/
│   ├── cfg.mk               # 仅 chip/toolchain 名称兜底；板级配置来自 board.mk
│   └── package.mk           # 板上工具包的 RK_ENABLE_* 开关映射
├── mk/                      # 拆分后的各阶段 Makefile
├── legacy/
│   └── rootfs.mk            # 旧 busybox rootfs 构建路径（仅 busybox 模式加载；custom 已移除）
├── drv_ko/                  # 外置内核驱动（rockit/kmpp/wifi/motor）
├── source/                  # vendor 内核/U-Boot/MCU 基线与 rkbin（只读）
├── tools/
│   ├── board/               # 运行在单板上的工具源码与预置资源
│   └── pc/                  # 运行在宿主机上的镜像/打包工具
├── out/                     # 旧版共享中间输出，迁移到板级输出后不再作为主输出使用
└── readme_cn.txt / readme_en.txt  # 原厂 sysdrv 说明（部分路径已过时）
```

### 1.1 配置加载顺序

`sysdrv/Makefile` 首先通过 `project/mk/board_config.mk` 加载
`output/config/board.mk`（由 `project/build.sh` 生成，内部 include `inputs.mk`/`paths.mk`），随后：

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
| `RK_LIBC_TYPE` / `SYSDRV_LIB_TYPE` | `uclibc` / `glibc` |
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
| `config.mk` | 板级配置到 `SYSDRV_*` 的映射、编译落盘路径、驱动模块路径（不再计算分区大小/生成 rootfs 镜像） |
| `prepare.mk` | `prepare`：创建 `SYSDRV_DIR_OUT_{IMAGE,BOARD,PC,ROOTFS}` |
| `uboot.mk` | `uboot_prepare_src`（建板级 `build/work/uboot/u-boot` 与 `rkbin`，应用 `project/patches/uboot/`）、`uboot`：调用工作树 `make.sh`，复制 `uboot.img`、`idblock.img`、`download.bin` |
| `kernel.mk` | `kernel_prepare_src`（从 vendor 基线建板级 `build/work/kernel_src` 并应用 `project/patches/linux/`）、`kernel`、`kernel_menuconfig`、`kernel_savedefconfig`、`kernel_clean` |
| `buildroot.mk` | `rootfs_prepare`、`buildroot_create`、`buildroot`、`buildroot_menuconfig`、`buildroot_savedefconfig`、`buildroot_clean` |
| `rootfs.mk` | `rootfs`：在 `build/work/sysdrv/rootfs_<libc>_<chip>/` 生成 rootfs 树（Buildroot 前置 `rootfs_prepare pctools buildroot`；legacy 前置 `rootfs_prepare pctools legacy_rootfs_base busybox boardtools`，不再包含 `drv`）、`strip`；分区镜像统一由 `project/scripts/lib/mkimg.sh` 生成 |
| `tools.mk` | `pctools`、`boardtools` 及其 clean；包含 `tools/pc`、`tools/board` 的聚合 Makefile |
| `drv.mk` | `drv`：编译内核模块并安装外置驱动到 `SYSDRV_KERNEL_MOD_PATH`、`drv_clean` |
| `clean.mk` | `out_clean`、`printvars`（调试变量打印） |
| `legacy/rootfs.mk` | 旧 busybox rootfs：`busybox`、`busybox_menuconfig`、`busybox_clean`（`custom` 已移除） |

阶段依赖和每阶段输入/输出清单统一见 [构建流程详解](build-flow.md)；`rootfs` 目标按
`LF_TARGET_ROOTFS` 选择 Buildroot 或 legacy busybox 前置目标，其余阶段可单独调用。
`rootfs_<libc>_<chip>/` 生成在 `build/work/sysdrv/`，由 `build_rootfs` 直接复制到板级
`stage/rootfs/`（不再生成中间 tar 往返）。

> `env.img` 由 `project/scripts/lib/stages/bootloader.sh::build_env` 使用 `RK_PARTITION_*` 派生的
> `SYS_BOOTARGS` 直接生成；旧的 `sysdrv/mk/env.mk` 和 `make -C sysdrv env` 已删除。
> 完整构建/打包统一走 `./build.sh --board ... all|firmware`，`sysdrv` 只提供单阶段入口；
> 模块构建独立为 `./build.sh modules`（`driver` = kernel + modules），`rootfs` 不再触发 `drv`。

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
| `rockit/` | Rockchip 媒体内核驱动 `rockit.ko` 预置模块与构建包装（fastboot 内置 `.S` 版本已迁到 `project/solutions/fastboot/kernel/prebuilt/`） |
| `kmpp/` | Rockchip MPP 内核驱动 `mpp_vcodec.ko` 预置模块与构建包装（fastboot 内置 `.S` 版本同上） |
| `wifi/` | 多种 Wi-Fi 芯片驱动分支：`aic8800dc`、`aic8800_netdrv`、`aic8800_usb`、`atbm`、`atbm6441`、`bcmdhd`、`bcmdhd_chipalive`、`hichannel`、`rtl8188ftv`、`rtl8189fs`、`ssv6115`、`ssv6x5x` 等；具体编译哪些由 `RK_ENABLE_WIFI_CHIP` 等配置控制 |
| `motor/` | 步进电机驱动模块及用户态样例/库 |
| `insmod_ko.sh` | 板端顺序加载驱动（摄像头、rk_dvbm、videobuf2、rga/mpp/rknpu、rockit、wifi 等） |
| `out/` | 驱动编译中间结果（后续复制到 `kernel_drv_ko`） |

- `drv` 目标只负责编译/收集可加载模块（Wi-Fi、motor、普通 rockit/kmpp 等），不参与
  kernel 主构建。
- fastboot 需要内置到 vmlinux 的 rockit/kmpp 驱动归 fastboot solution：其 `.S` 源码通过
  `solution_add_kernel_source_overlay "kernel/prebuilt"` 在 `sync-patched-source.sh`
  阶段复制进板级 kernel 工作树，`drivers/Makefile` 的 Kbuild 条目由 solution kernel
  patch 提供；不再创建 `drivers/` 符号链接或修改 vendor kernel 树。
- `kernel_drv_ko` 作为模块汇总输出位于
  `output/boards/<board>/build/work/sysdrv/kernel_drv_ko/`，打包时直接复制到
  `stage/oem/usr/ko/`，不再经过 `out/sysdrv_out` 镜像目录。

## 5. `sysdrv/tools/board/` —— 板端工具与资源

由 `Makefile.tools.board.mk` 聚合，按 `RK_ENABLE_*`、`BOOT_MEDIUM` 选择性构建并安装到
`SYSDRV_DIR_OUT_ROOTFS`：

| 组件 | 作用 | 主要开关/条件 |
| --- | --- | --- |
| `toolkits/` | legacy 最小工具：`io`/`rk-reboot`（直接编译 `project/buildroot/package/luckfox-toolkits/src/`）及 legacy 静态 adbd 依赖的 OpenSSL/zlib 归档 | legacy |
| `buildroot/` | Buildroot 2025.02.21 源码包（BR2_EXTERNAL 定制在 `project/buildroot/`） | `TARGET_ROOTFS=buildroot` |
| `busybox/` | 旧 busybox 配置/init（legacy rootfs 和 recovery tiny rootfs 共用 `legacy_rootfs_base` 解压 rootfs_script.tar） | legacy / recovery |
| `eudev/` | udev 设备管理（legacy only；rules/usbdevice 复用 `project/buildroot/board/luckfox/rootfs-overlay/`） | `RK_ENABLE_EUDEV=y` |
| `android-tools/` | 静态 adbd（legacy only；复用 Buildroot 行为 patch 0018-0020 与 canonical `S50usbdevice`/`S99usb0config`） | `RK_ENABLE_ADBD=y` |
| `gdb/` | gdbserver/gdb 调试工具（legacy only） | `RK_ENABLE_GDB=y` |
| `e2fsprogs/` | ext2/3/4 文件系统工具（legacy emmc only） | `BOOT_MEDIUM=emmc` |
| `mtd-utils/` | jffs2/ubifs/UBI 工具（legacy NAND/NOR only） | `spi_nand/slc_nand/spi_nor` |
| `dosfstools/` | FAT 工具（legacy only） | legacy |
| `rndis/` | RNDIS USB 网卡脚本（当前方案使用 CDC-NCM，仅 legacy 残留，待清理） | `RK_ENABLE_RNDIS=y` |
| `emmc/`、`ubuntu/` | 板级脚本/文件系统参考资源 | 作为资源/脚本使用 |
| `mirror_select/` | Buildroot 镜像源探测脚本（当前构建流程不再自动调用） | 仅保留脚本 |

开关映射集中在 `sysdrv/cfg/package.mk`（例如 `RK_ENABLE_EUDEV` -> `ENABLE_EUDEV` 等）。

> 迁移状态：Buildroot 目标的通用工具均由 Buildroot package 或
> `project/buildroot/package/`（BR2_EXTERNAL）安装，fragment 映射位于
> `project/buildroot/configs/fragments/`；自定义 udev rules/usbdevice、
> `S50usbdevice`、`flash_eraseall` 包装位于
> `project/buildroot/board/luckfox/rootfs-overlay/`。`sysdrv/tools/board/` 已删除
> 其余已迁 Buildroot 或 legacy 不用的工具源码/归档（`memtester`/`stressapptest`/
> `sysstat`/`fio`/`strace`/`i2c-tools`/`exfatprogs`/`rk_ota`/`rockchip_test`/
> `idb_bootconfig`），只保留 legacy BusyBox/fastboot/recovery 需要的最小
> `boardtools`；不要把通用包再加回 `boardtools` 覆盖 Buildroot rootfs。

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
- `toolkits/`：分区解析 `partition_common.sh`、`lz4`、
  `resource_tool`、`repack_bootimg.sh`、`update_dtb_bootargs.sh` 等

这些工具在 `build.sh` 中通过 `RK_PROJECT_PATH_PC_TOOLS` 使用；`sysdrv/Makefile.param`
也会把工具目录加入 `PATH`。`project/scripts/lib/build.sh` 维护
`PC_MANAGED_SCRIPTS` 单一清单（`PC_REQUIRED_TOOLS` 由其文件名派生），`ensure_pc_tools` 会在打包/镜像生成前
检查缺失并同步内容变化后的 `mk-fitimage.sh`、`compress_tool`、`mk-tftp_sd_update.sh`、
`mkimage`、`mkenvimage` 与各 `mkfs_*.sh`，避免继续使用板级 `pc/` 中的旧副本。
修改这些脚本后不需要手工清理 `build/work/sysdrv/bin/pc/`。

## 7. `sysdrv/cfg/` 与 legacy 路径

- `cfg/cfg.mk`：仅保留 `CONFIG_SYSDRV_CHIP/CROSS` 名称兜底；原厂的 EVB kernel/
  U-Boot/分区默认值已移除，避免与 BoardConfig 冲突。当前最终配置由 BoardConfig ->
  `inputs.mk`/`paths.mk` -> 兼容聚合 `board.mk` 提供；缺失 `RK_BOOT_MEDIUM` 或
  `LF_TARGET_ROOTFS` 时 `sysdrv/mk/config.mk` 明确报错，不再静默回退。
- `cfg/package.mk`：板上工具开关的集中映射。
- `legacy/rootfs.mk`：仅保留旧 `busybox` rootfs 构建路径；Buildroot 模式下不包含，
  以免 legacy rootfs/toolchain runtime 混入 Buildroot 结果。旧 `custom` rootfs 路径
  （无目录/无板级配置引用，且 `custom` 目标在归档缺失时静默生成空 rootfs）已移除，
  非法 `LF_TARGET_ROOTFS` 会由 `sysdrv/mk/config.mk` 直接报错。

### 7.1 legacy busybox / custom rootfs 评估结论

- `custom` rootfs 无配置/资产引用且实现残缺，**已移除**；非法 `LF_TARGET_ROOTFS` 由
  `sysdrv/mk/config.mk` 直接报错。
- `busybox` 仅限 `LF_TARGET_ROOTFS=busybox` 时加载，当前只被两个 FASTBOOT 板级组合和
  `build_recovery` 的 recovery tiny rootfs 使用；Thunder Boot 本身不强制要求 BusyBox。
- legacy BusyBox 1.27.2 与 Buildroot BusyBox 1.37.0 均按标准上游源码构建，不再打
  vendor 补丁；`reboot loader` 能力由独立 `rk-reboot` 提供。是否废弃 FASTBOOT legacy
  组合见 [在线调试与更新：Fastboot 是什么](../getting-started/debug-update.md#5-fastboot-到底是什么)。

归档/移除 busybox 路径的前置条件：

1. 明确两个 FASTBOOT 板型退役或迁移到 Buildroot；
2. 为 recovery tiny rootfs 提供不依赖 legacy `busybox` 目标的独立构建入口
   （当前无板级配置默认启用 `RK_ENABLE_RECOVERY`）；
3. 一并归档 `sysdrv/tools/board/busybox/`、`build_recovery` 和 `project/scripts` 相关分支。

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

注意：

- `make -C sysdrv` 不带目标时只打印 `help`；旧 `all`/`env` 组合目标已移除。
- 直接 `make -C sysdrv` 不会经过 `project/build.sh` 的配置选择与 `__PREPARE_BOARD_CFG`，
  因此需要先通过 `./build.sh lunch`（或 `./build.sh <cmd>`）生成 config 文件和目标板输出布局。
- `uboot` 在 `scripts/kconfig/conf` 不存在时（例如刚执行过 `clean uboot`）会自动用
  `sandbox_defconfig` 引导生成该宿主配置工具，再加载项目外部 defconfig/fragment；
  U-Boot 2017.09 顶层没有单独的 `scripts/kconfig/conf` 目标，旧写法在清理后会失败。
- `kernel_menuconfig`/`kernel_savedefconfig` 使用 `arch/$(ARCH)/configs`；kernel DTB/
  镜像名与 `build-dtb.sh` 的 rockchip DTS include 已按 arm/arm64 分支统一，U-Boot
  2017.09 路径仍面向当前 ARM32 板型。
- 分区校验/镜像大小：统一由 `project/scripts/lib/{partitions,mkimg}.sh` 处理；
  `sysdrv/mk/config.mk` 不再查询分区大小、维护 rootfs 打包目标或保留历史 `rootfs_*` 辅助目标。
- 单一来源：Buildroot/kernel/U-Boot 版本在 `project/mk/versions.mk`；toolchain 前缀到
  libc/ARCH/CFLAGS 的映射在 `project/mk/toolchain.mk`；启动参数唯一来源是
  `partitions.sh` 生成的 `SYS_BOOTARGS`（`config.mk` 不再重复拼 root= cmdline）。
- 各阶段依赖/清理与版本清单见 [构建流程详解](build-flow.md) 和
  [编译系统审计与修复记录](../history/build-system-audit.md)。
- 清理会由 `./build.sh clean <stage>` 同时失效对应 stage stamp；为验证 Makefile 变量
  请不要使用 `make -n -C sysdrv clean`（GNU Make 在 `-n` 下仍会执行含 `$(MAKE)` 的
  递归清理行），改用 `printvars` 或 `./build.sh info`。
- 审计记录与系统性问题修复见 [编译系统审计与修复记录](../history/build-system-audit.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
