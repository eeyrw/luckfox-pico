# 新增一块板子：SDK 移植与配置指南

> **读前提示**：新增板子是进阶任务。请先完成
> [入门指南](../getting-started/README.md)、[编译与烧写](../getting-started/build-and-flash.md) 和 [配置系统入门](configuration.md)，
> 确认你理解 `boards/`、`profiles/`、`targets/`、`solutions/` 的分工再开始。
> 如果只是修改现有板子的配置或设备树，不需要走完整移植流程。

本文面向“要在当前 Luckfox Pico SDK 上增加一块新板/新产品组合”的开发者，说明从硬件
确认、设备树、存储分区、rootfs、驱动/patch 到编译、烧写、板端验证需要**新增、修改、
删除哪些文件**。当前模型以 RV1106/RV1103 + Buildroot SBC 为主，Fastboot/Thunder Boot
作为历史产品形态单独说明。

先记住三条边界：

1. **`sysdrv/source/{kernel,uboot,buildroot}` 是 vendor 源码工作基线**，正常移植只读、
   不直接改；项目源码 delta 放 `project/patches/`，构建时在板级工作区应用。
2. **板和硬件事实放 `project/boards/`，可复用组合放 `project/profiles/`，成品组合放
   `project/targets/`**；不要把某块板的差异写成 `sysdrv/mk/*.mk` 或 shell 脚本里的
   `if board == ...` 分支。
3. **构建产物完全按 target 隔离**到 `output/boards/<board-id>/`，不要把临时产物写进
   `project/` 或 vendor 源码树。

---

## 1. 先判断移植属于哪一类

| 情况 | 工作量 | 需要关注 |
| --- | --- | --- |
| 已有 SoC 支持，只是换一块板子（外设、IO、sensor、flash 容量等） | 小 | `project/boards/<soc>/<board>/`、`project/targets/` |
| 已有板子，换存储介质/分区布局 | 中 | `project/profiles/storage.mk`、target 覆盖 |
| 已有板子，增加/裁剪功能（WiFi、RGB、PPP、定制 rootfs 文件） | 小~中 | `project/profiles/features.mk`、`project/rootfs/` |
| 新增 Linux 驱动/U-Boot 修改 | 中 | `project/patches/linux|uboot/<version>/` |
| 新 SoC/新 vendor 基线、新工具链、新 rkbin | 大 | `sysdrv/source` 基线、`project/boards/<soc>/common/`、Buildroot external toolchain |
| Fastboot/Thunder Boot 产品 | 较大且特殊 | `project/solutions/fastboot/`、`profiles/storage`、fastboot target、MCU 工具链 |

本文以“在现有 RV1106 上增加一块新的 SPI NAND SBC 板 `my-board`”为主线，同时给出
新 SoC、新存储介质和新功能的扩展方法。

---

## 2. 目录与配置模型总览

### 2.1 配置相关目录

```text
project/
├── boards/
│   └── <soc>/                          # 例如 rv1106 / rv1103
│       ├── common/
│       │   ├── common.mk               # SoC/工具链/默认 misc 等公共事实
│       │   ├── dts/                    # 同 SoC 多板共享的 dtsi
│       │   ├── linux/config/           # 共享 kernel config fragment
│       │   └── uboot/
│       │       ├── config/             # U-Boot config fragment
│       │       ├── defconfigs/         # 外部 U-Boot defconfig
│       │       └── dts/                # 外部 U-Boot 板级 DTS
│       └── <board>/
│           ├── board.mk                # 这块板的硬件事实
│           ├── dts/                    # 板级 DTS/DTSI
│           ├── linux/config/           # 板级 kernel config fragment（可选）
│           └── uboot/                  # 板级 U-Boot 覆盖（可选）
├── profiles/
│   ├── storage.mk                      # emmc / sd_card / spi_nand 存储表
│   ├── system.mk                       # rootfs(buildroot/busybox) 与 product(sbc)
│   └── features.mk                     # wifi / rgb / overlay / nocsi 等可组合 feature
├── targets/
│   └── BoardConfig-*.mk                # 成品组合，唯一 BoardConfig 入口
├── rootfs/
│   ├── overlays/overlay-*/             # 静态 rootfs overlay（RK_POST_OVERLAY）
│   └── scripts/                        # OEM/userdata pre 与 board post 打包钩子
├── buildroot/
│   ├── configs/*_defconfig             # BR2_EXTERNAL Buildroot defconfig
│   └── board/luckfox/                  # 公共 rootfs-overlay、post-build.sh、busybox 配置
├── patches/
│   ├── linux/<ver>/                    # kernel 项目 patch（基于 vendor 基线）
│   ├── uboot/<ver>/                    # U-Boot 项目 patch
│   ├── buildroot/<pkg>/<ver>/          # Buildroot 全局 patch
│   └── packages/<pkg>/<ver>/           # sysdrv/tools 板级包 patch
├── scripts/
│   ├── build-dtb.sh                    # 外部 kernel/U-Boot DTS -> dtb
│   ├── sync-patched-source.sh          # 干净基线 + patch -> 板级源码工作树
│   ├── debug/app.sh                    # 单 app 构建/部署/运行
│   └── lib/config_model.sh             # 配置加载器 + set_partition_table
└── mk/                                 # 子 Makefile 共用 board.mk 加载
```

### 2.2 配置加载顺序

`project/targets/BoardConfig-*.mk` 调用：

```bash
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model <board> <storage> <rootfs> <product> [features...]
```

加载顺序（后面的覆盖前面的）：

```text
boards/<soc>/common/common.mk
  → boards/<board>/board.mk
  → profiles/storage.mk 中 <storage> 分支
  → profiles/system.mk 中 <rootfs> 分支
  → profiles/system.mk 中 <product> 分支
  → profiles/features.mk 中各 feature（按 target 参数顺序）
  → target 文件末尾的显式覆盖（尽量少）
```

- 硬件参数不要写进 `profiles/`；软件形态/可选能力不要写进 `board.mk`。
- 列表类（例如 `RK_POST_OVERLAY`、`RK_KERNEL_DEFCONFIG_FRAGMENT`）追加用
  `append_var <VAR> "<value>"`，不要覆盖已有列表。
- target 文件只在“同一组合，其他组合都不需要”时做少量 `export`、`unset` 或
  `set_partition_table` 覆盖。

---

## 3. 新增一块板（已有 SoC）的完整步骤

下面以 RV1106 SPI NAND Buildroot SBC 新板 `my-board` 为例。若你的板子是 EMMC 或
SD_CARD，只需选择对应 storage profile。

### 3.1 创建硬件目录与 `board.mk`

新增：

```text
project/boards/rv1106/my-board/board.mk
project/boards/rv1106/my-board/dts/
```

`board.mk` 只放这块板卡本身的硬件事实，例如：

```bash
# project/boards/rv1106/my-board/board.mk
export RK_KERNEL_DTS=rv1106g-my-board.dts
export RK_BOOTARGS_CMA_SIZE="66M"
export RK_ENABLE_WIFI_CHIP=AIC8800DC        # 有对应 WiFi 芯片时
export RK_CAMERA_SENSOR_IQFILES="sc3336_CMK-OT2119-PC1_30IRC-F16.json"
export RK_CAMERA_SENSOR_CAC_BIN="CAC_sc4336_OT01_40IRC_F16"
```

常用硬件事实字段：

| 变量 | 说明 |
| --- | --- |
| `RK_KERNEL_DTS` | 板级 DTS 文件名（不是完整路径） |
| `RK_BOOTARGS_CMA_SIZE` | CMA 大小，如 `66M`、`100M` |
| `RK_ENABLE_WIFI_CHIP` | 板载 WiFi/蓝牙芯片型号（驱动选择） |
| `RK_CAMERA_SENSOR_IQFILES` | 需要打包到 `/oem/usr/share/iqfiles` 的 IQ 文件名列表 |
| `RK_CAMERA_SENSOR_CAC_BIN` | CAC 标定目录名（位于 media 输出） |
| `RK_AVS_CALIB` / `RK_AVS_LUT` | 如使用 AVS 标定/查找表则指定 |
| `RK_MISC` | 默认已在 `boards/<soc>/common/common.mk` 设置，一般不改 |

如果你的板子是新的 SoC 家族：

1. 新建 `project/boards/<soc>/common/common.mk`（参考 `rv1103/rv1106`，设置
   `RK_ARCH`、`RK_CHIP`、`RK_TOOLCHAIN_CROSS`、`RK_MISC`）；
2. 同步准备 `sysdrv/source/kernel`、`sysdrv/source/uboot/u-boot`、`rkbin` 的
   vendor SoC 基线；
3. 确认工具链和 rkbin 路径；参考 `docs/reference/sysdrv-layout.md` 与 `docs/customization/buildroot-config.md`。

### 3.2 创建板级 DTS

将板级 DTS 放在：

```text
project/boards/rv1106/my-board/dts/rv1106g-my-board.dts
```

同 SoC 公共 dtsi 放在：

```text
project/boards/rv1106/common/dts/
```

板级 DTS 中按已有写法 `#include "rv1106.dtsi"` 引用 vendor 公共 SoC/EVB dtsi，并
通过 `project/scripts/build-dtb.sh` 直接编译到板级工作区：

```text
output/boards/<board-id>/build/work/objs_kernel/arch/arm/boot/dts/<dts>.dtb
```

不需要修改 `sysdrv/source/kernel/arch/arm/boot/dts/Makefile`，也不要向 vendor 内核树
复制或软链板级 DTS。

DTS 检查点：

- `chosen { bootargs = ...; }` 中**不要硬编码** `root=/dev/...`；root/rootfstype 由
  分区配置和打包脚本生成；
- SPI NAND 板子根据硬件需要保留 `&sfc { ... rockchip,sfc-no-dma; ... }` 和经过验证
  的 `spi-max-frequency`；
- 外设（I2C/SPI/UART/PWM/ADC/GPIO/电源域 `pmu_io_domains`）与硬件原理图一致；
- 修改 DTS 后必须重新编译 kernel 再打包固件（stage stamp 会检查输入摘要）。

更详细的 DTS/DTBO 用法见 [修改设备树](device-tree.md)。

### 3.3 内核配置 fragment（可选）

如果板子需要额外内核选项，在以下位置新增 `.config` fragment：

```text
project/boards/rv1106/common/linux/config/<fragment>.config
project/boards/rv1106/my-board/linux/config/<fragment>.config
```

在 target 或 board 中声明（多个用空格分隔，按顺序合并）：

```bash
export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_defconfig
export RK_KERNEL_DEFCONFIG_FRAGMENT="my-board.config"
```

合并流程由 `sysdrv/mk/kernel.mk` 调用 `merge_config.sh` 完成，不会修改 vendor
defconfig（除非你显式运行 `./build.sh kernelconfig` 保存）。

### 3.4 U-Boot 配置（默认 SBC 通常不需要改）

默认 Buildroot SBC profile 会设置：

```bash
export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_defconfig
```

如果新板需要不同 U-Boot defconfig、fragment 或板级 DTS：

- defconfig 放 `project/boards/rv1106/common/uboot/defconfigs/`（或板级
  `.../my-board/uboot/defconfigs/`）；
- fragment 放 `.../common/uboot/config/`（如 `rk-sfc.config`、`rk-emmc.config`、
  `rv1106-luckfox-rgb-reset.config`）；
- 外部 U-Boot DTS 放 `.../common/uboot/dts/`，文件名需匹配 U-Boot `.config` 中的
  `CONFIG_DEFAULT_DEVICE_TREE`；构建时用 `EXT_DTB` 传入。

在 target 覆盖：

```bash
export RK_UBOOT_DEFCONFIG=my_uboot_defconfig
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-emmc.config my_fragment.config"
```

U-Boot 构建在板级工作树进行：

```text
output/boards/<board-id>/build/work/uboot/u-boot/
output/boards/<board-id>/build/work/uboot/rkbin/
```

不会修改 `sysdrv/source/uboot/u-boot` 和 vendor `rkbin`。

### 3.5 选择或新增存储/分区配置

现有 storage profile 在 `project/profiles/storage.mk`：

- `emmc`：`RK_BOOT_MEDIUM=emmc`，`rk-emmc.config`，ext4 oem/userdata/rootfs；
- `sd_card`：`RK_BOOT_MEDIUM=sd_card`，`rk-emmc.config`，ext4 userdata/growup rootfs；
- `spi_nand`：`RK_BOOT_MEDIUM=spi_nand`，`rk-sfc.config`，UBIFS oem/userdata/rootfs。

如果新板沿用 `spi_nand` 默认分区表，target 只需选 `spi_nand`。如果分区大小/偏移不同，
优先在 target 末尾覆盖（同一个存储介质只有这一块板特殊时）：

```bash
PARTITION_FS_ORDER="rootfs oem userdata"
set_partition_table \
    env:256K:raw \
    idblock:256K@256K:raw \
    uboot:512K:raw \
    boot:4M:fit \
    oem:30M:ubifs:/oem \
    userdata:10M:ubifs:/userdata \
    rootfs:210M:ubifs:IGNORE
```

如果是一种**全新的存储形态**（例如 `spi_nor`），在 `project/profiles/storage.mk` 的
`load_storage_profile` 中增加一个 case：

```bash
spi_nor)
    export RK_BOOT_MEDIUM=spi_nor
    export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-sfc.config"
    PARTITION_FS_ORDER="rootfs oem userdata"
    set_partition_table \
        env:256K:raw \
        idblock:256K@256K:raw \
        uboot:512K:raw \
        boot:4M:fit \
        oem:30M:jffs2:/oem \
        userdata:6M:jffs2:/userdata \
        rootfs:85M:jffs2:IGNORE
    ;;
```

分区表语法：

```text
name:size[@offset]:fs[:mount]
```

- `size` 支持 `K/M/G` 后缀；`-` 表示 growup（当前打包器支持 ext4 growup）；
- `fs` 可为 `raw`、`fit`、`ext4`、`ubifs`、`jffs2`、`squashfs`、`erofs`、
  `romfs`、`initramfs`；
- `raw`/`fit` 不进入文件系统挂载配置；
- `mount` 是分区挂载点（`IGNORE` 表示不自动挂载；rootfs 由内核启动参数挂载）。

`set_partition_table` 会自动派生：

- `RK_PARTITION_CMD_IN_ENV`（用于 mtdparts/blkdevparts）
- `RK_PARTITION_FS_TYPE_CFG`（用于 `S20linkmount` 和挂载脚本）
- `RK_PARTITION_TABLE`（写入 `config/manifest.txt` 供 review）
- 对应存储的 kernel cmdline（`root=... rootfstype=... ubi.mtd=...`）

分区表变更由 `build.sh firmware` 使用当前 `board.mk` 重新生成 env/分区镜像；
不相关阶段无需重建，但需确认分区容量与镜像大小匹配。

### 3.6 选择 rootfs 与 product

在 `project/profiles/system.mk` 中已有：

- rootfs：`buildroot`、`busybox`（legacy）
- product：`sbc`（Thunder Boot 由 `solutions/fastboot/` 提供）

普通 SBC 使用：

```text
buildroot + sbc
```

模板 `sbc` 会设置：

- `RK_BUILD_APP_TO_OEM_PARTITION=y`：oem 作为独立分区/镜像；
- `RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh`：OEM 打包前裁剪脚本；
- OEM 分区与 `/oem` 目录的实际内容、占用和保留决定见
  [OEM 分区与 /oem](oem-partition.md)。

如果新 product 与 SBC 差异很大，在 `system.mk` 的
`load_product_profile` 增加 case；不要按板名硬编码到 `board.mk`。

### 3.7 创建/选择 rootfs overlay 与功能 feature

#### 公共静态 rootfs overlay

`project/rootfs/overlays/overlay-*/` 是通过 `RK_POST_OVERLAY` 叠加到 rootfs 的静态
文件目录。例如新板需要默认网络配置、启动脚本或额外配置文件，新增：

```text
project/rootfs/overlays/overlay-my-board/
└── etc/
    ├── init.d/S99my-board
    └── network/interfaces
```

在 target 或 feature 中把 overlay 名加入 `RK_POST_OVERLAY`：

```bash
append_var RK_POST_OVERLAY "overlay-my-board"
```

Buildroot 构建时由：

```text
project/buildroot/board/luckfox/post-build.sh
```

按 `RK_POST_OVERLAY` 列表 rsync 到 Buildroot `TARGET_DIR`。基础 BSP rootfs 不内置应用；
方案可以选择打包并注册开机自启（例如 UVC solution 的 `hooks/pre-oem.sh` + `S99uvc`），
其他单独应用仍通过 `project/scripts/debug/app.sh` 按需构建/部署。

#### 可复用 feature

如果某功能（WiFi、RGB、自定义 overlay、OEM 裁剪脚本等）会被多块板复用，在
`project/profiles/features.mk` 的 `load_profile_feature` 中增加 case：

```bash
my_feature)
    export RK_ENABLE_WIFI=y
    append_var RK_POST_OVERLAY "overlay-my-board"
    append_var RK_UBOOT_DEFCONFIG_FRAGMENT "my-board.config"
    ;;
```

然后在 target 的 feature 列表中使用名字 `my_feature`。**不要**再为每个 feature 新建
单独 `.mk` 文件。

#### Buildroot 包/defconfig 定制

如果新板需要不同的 Buildroot defconfig：

```text
project/buildroot/configs/my_board_defconfig
```

在 target 覆盖：

```bash
export RK_BUILDROOT_DEFCONFIG=my_board_defconfig
```

注意：

- `BR2_TOOLCHAIN_EXTERNAL_PATH` 必须写成
  `"$(BR2_EXTERNAL_LUCKFOX_PATH)/../../tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf"`
  这类锚定表达式，不要写成依赖 Buildroot 树深度的相对路径；
- 公共 rootfs overlay 在 `project/buildroot/board/luckfox/rootfs-overlay/`；
- 公共构建后脚本在 `project/buildroot/board/luckfox/post-build.sh`；
- uClibc/旧工具链下若新包编译失败，优先在 `project/patches/buildroot/<pkg>/<ver>/`
  加兼容 patch，不要修改 vendor 解压树。

### 3.8 打包钩子脚本（必要时）

板级/公共钩子脚本放在 `project/rootfs/scripts/<hook>.sh`，通过旧变量引用：

```bash
export RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh
export RK_POST_BUILD_SCRIPT=my-board-post.sh
export RK_PRE_BUILD_USERDATA_SCRIPT=luckfox-userdata-pre.sh
```

solution 钩子放在 `project/solutions/<name>/hooks/`：

```text
hooks/bootargs-extra.sh        # stdout 追加到 kernel cmdline
hooks/mkimg-boot.sh            # erofs/romfs boot/ramdisk FIT 打包
hooks/build-recovery.sh        # 覆盖 recovery.img 组装方式
hooks/pre-oem.sh
hooks/post-build.sh            # 或按介质 post-build-<medium>.sh
hooks/pre-userdata.sh
```

未设置对应 `RK_*_SCRIPT` 变量时，核心会按 `hooks/<phase>-<RK_BOOT_MEDIUM>.sh` 再
`hooks/<phase>.sh` 顺序在各 solution 中自动发现；需要覆盖 profile 默认钩子时在
`solution.mk` 中调用 `solution_set_hook <phase> <rel>`。钩子由
`run_hook_script` / `run_solution_hook`（`project/scripts/lib/hooks.sh`）用 `env -i`
隔离环境后调用：会继承已导出的 `RK_*`/`LF_*` 配置，并叠加以下基础上下文变量：

- `HOOK_PHASE`：`pre-oem` / `post-build` / `pre-userdata` / `bootargs-extra` /
  `mkimg-boot` / `build-recovery`
- `HOOK_STAGE_ROOTFS` / `HOOK_STAGE_OEM` / `HOOK_STAGE_USERDATA` / `HOOK_STAGE_BOOT`
- `HOOK_OUTPUT_DIR` / `HOOK_OUTPUT_IMAGE`
- `HOOK_BOARD_ID` / `HOOK_BOOT_MEDIUM` / `HOOK_CHIP` / `HOOK_ARCH` /
  `HOOK_KERNEL_DTS` / `HOOK_BUILD_APP_TO_OEM_PARTITION`
- `HOOK_PC_TOOLS_DIR` / `HOOK_MEDIA_DIR` / `HOOK_SYSDRV_WORK_DIR` /
  `HOOK_FASTBOOT_DIR` / `HOOK_RAMDISK_DIR` / `HOOK_RAMDISK_TINY_ROOTFS`
- 按阶段追加的上下文（例如 `mkimg-boot` 的 `HOOK_FS_TYPE`、`HOOK_SOURCE_DIR`、
  `HOOK_DST_IMAGE`、`HOOK_FIT_OPTIONAL_PARAM`、`HOOK_RAMDISK_PARTITION`，
  `bootargs-extra` 的 `HOOK_PARTITION_ARGS`）
- 兼容旧钩子的 `RK_PROJECT_PACKAGE_*`、`RK_PROJECT_OUTPUT_IMAGE`、
  `RK_PROJECT_PATH_MEDIA`、`RK_PROJECT_PATH_SYSDRV`、`RK_BOARD_ID`、`RK_BOOT_MEDIUM`
- 显式配置了 hook 路径但文件不存在时会直接报错（不再静默跳过）；未配置时仍按约定
  查找/无钩子跳过。

新钩子优先使用 `HOOK_*` 变量操作 staging，不要修改 vendor 源码或 SDK 配置目录。
公共删除 helper `lf_rm`/`lf_rm_link` 在 `project/rootfs/scripts/hook-common.sh`，可 source 复用。

### 3.9 创建 target 文件

在 `project/targets/` 新建：

```text
project/targets/BoardConfig-my-board-nand.mk
```

参考模板：

```bash
#!/bin/bash
# Layered board configuration.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/my-board spi_nand buildroot sbc \
    config_overlay base_overlay wifi my_feature

# 只有这块组合需要的少量覆盖
# unset RK_CAMERA_SENSOR_CAC_BIN
# export RK_KERNEL_DEFCONFIG_FRAGMENT="my-board-extra.config"
# set_partition_table ...
```

命名约定：

- 文件名以 `BoardConfig-` 开头、`.mk` 结尾；
- `board-id` = 去掉 `BoardConfig-` 前缀和 `.mk` 后缀（用于 `output/boards/<board-id>/`）；
- 使用短名：`<硬件>-<存储>[-<方案/模式>]`，如 `my-board-nand`、`pro-max-nand-uvc`、`ultra-emmc-fastboot`；
  存储用 `nand`/`sd`/`emmc`，方案后缀用于区分同一硬件的固件变体；
- `lunch` 和 `--board <filename>` 直接读取 `project/targets/`，不再有旧
  `project/cfg/BoardConfig_IPC/BoardConfig-*.mk` 包装层。

生成配置并检查：

```bash
./build.sh --board BoardConfig-my-board-nand.mk config
cat output/boards/my-board-nand/config/manifest.txt
```

确认 manifest 中的 board/model、kernel/U-Boot defconfig 与 fragment、rootfs overlay、
分区表和 `load_board_config_model` 组合符合预期。

---

## 4. 驱动/内核/U-Boot 源码修改与 patch 规则

### 4.1 kernel/U-Boot 项目 patch

**不要直接修改**：

```text
sysdrv/source/kernel/...
sysdrv/source/uboot/u-boot/...
```

需要修改内核/U-Boot 时：

1. 在板级工作区准备源码：

   ```bash
   # 可直接通过一次构建触发，或手工调用：
   project/scripts/sync-patched-source.sh kernel \
     sysdrv/source/kernel \
     output/boards/<board-id>/build/work/kernel_src \
     project/patches/linux/5.10.160 \
     output/boards/<board-id>/build/work/sysdrv/kernel_patches.list
   ```

   U-Boot 类似，patch 目录为 `project/patches/uboot/2017.09/`；实际由
   `sysdrv/mk/kernel.mk` / `uboot.mk` 自动准备。

2. 在板级工作树中修改并生成 patch（相对 kernel/U-Boot 源码根的 `-p1` 格式），放入：

   ```text
   project/patches/linux/5.10.160/0001-xxx.patch       # 所有方案共用的公共 patch
   project/solutions/<name>/kernel/patches/0001-xxx.patch # 仅某个 solution 使用的 patch
   project/patches/uboot/2017.09/0001-xxx.patch
   ```

   构建时公共 `patches/linux/5.10.160/` 先应用，再按 `load_solution` 顺序追加
   各方案的 `kernel/patches/`，最后复制 solution 的 `kernel/` source overlay；

3. 如果同时存在 vendor 本地修改，先恢复 vendor 树，保证
   `sync-patched-source.sh` 从干净基线应用 patch；不要留两份 patch 副本。
4. 重新编译对应阶段：

   ```bash
   ./build.sh --board <target>.mk kernel
   ./build.sh --board <target>.mk uboot
   ```

构建会输出实际应用清单及 SHA-256：

```text
output/boards/<board-id>/build/work/sysdrv/kernel_patches.list
output/boards/<board-id>/build/work/sysdrv/uboot_patches.list
```

### 4.2 板级工具包 patch

sysdrv legacy 板级工具包（Buildroot 目标已全面迁到 Buildroot package / BR2_EXTERNAL）
目前仅保留 `android-tools/4.2.2` 的静态 adbd 构建兼容 patch，统一在：

```text
project/patches/packages/<pkg>/<version>/
```

其中与 Buildroot 共用的 3 个 adbd 行为 patch（SIGINT、abstract socket、login shell）
唯一保存在 `project/patches/buildroot/android-tools/4.2.2+git20130218/0018-0020`，
legacy Makefile 复制并复用，不再维护第二份副本。对应 Makefile 通过 `PKG_PATCHES_*`
引用，构建时复制到包工作区应用；不要放回 `sysdrv/tools/board/<pkg>/` 源码目录。
能用新版本或标准配置解决的（如 BusyBox 中文显示改用 `CONFIG_UNICODE_SUPPORT`、
`reboot loader` 改用独立 `rk-reboot`）不再保留 patch。完整清点见
`project/patches/README.md`。

### 4.3 Buildroot / media patch

- Buildroot 全局 patch：`project/patches/buildroot/<pkg>/<version>/*.patch`
  - 通过 `BR2_GLOBAL_PATCH_DIR` 生效；当前保留 uClibc/旧工具链无法绕过的最小兼容
    patch（bluez5_utils、mpv、pppd、procps-ng）以及 android-tools adbd 行为 patch
    （0018-0020，legacy 静态 adbd 复用同一份）；
- media/ 公共库与 patch 策略：通用库（`alsa-lib`/`libdrm`/`libv4l` 等）由 Buildroot
  package 提供，media 构建通过 Buildroot staging sysroot 获取依赖，不再维护
  `media/alsa-lib`、`media/libdrm`、`media/libv4l` 或 `project/patches/media`。详见
  [media/README.md](../../media/README.md) 与 [音频栈与 ALSA](../topics/audio.md)。

### 4.4 设备驱动加载与媒体/IQ 数据

- 板端驱动模块由 product/storage 配置与 `sysdrv/drv_ko/` 编译，打包进入 OEM
  `/oem/usr/ko`；`insmod_ko.sh` 负责板端顺序加载；
- sensor IQ 文件名由 `RK_CAMERA_SENSOR_IQFILES` 指定，由 media 输出目录提供并复制到
  `/oem/usr/share/iqfiles`；
- 新 sensor/ISP 调优通常改 media 配置、IQ 文件选择或 board.mk 的 sensor 列表，不需要
  改板级核心脚本。

---

## 5. 编译、输出与增量顺序

### 5.1 首次编译

```bash
cd /home/yuan/luckfox-pico
./build.sh --board <target>.mk config
./build.sh --board <target>.mk check      # 检查宿主机依赖
./build.sh --board <target>.mk uboot
./build.sh --board <target>.mk kernel
./build.sh --board <target>.mk modules
./build.sh --board <target>.mk rootfs
./build.sh --board <target>.mk media
./build.sh --board <target>.mk firmware
```

也可以 `./build.sh --board <target>.mk all`（等价于 uboot + kernel + modules + rootfs
+ recovery + media + firmware）。
编译前确保交叉工具链已按 `./build.sh info` 提示安装并出现在
`tools/linux/toolchain/<toolchain>/`。

### 5.2 输出目录

所有产物按 target 隔离在 `output/boards/<board-id>/`：`config/`（解析配置）、
`build/{work,buildroot,out}/`（源码工作树/构建树/stamps）、
`stage/{rootfs,oem,userdata,boot,recovery_rootfs}/`（最终组装区）和 `image/`（最终固件）。
完整目录树见 [构建流程详解](../reference/build-flow.md#4-最终输出目录)，由 `build.sh` 创建，不要手写。

### 5.3 修改后如何只重跑必要阶段

按修改内容选择最短重建路径见
[编译与烧写](../getting-started/build-and-flash.md#3-编译) 的“按修改内容重跑必要阶段”表。

`firmware` 打包前检查 `uboot`/`kernel`/`driver`/`rootfs`/`media`（启用 recovery 时再加
`recovery`）的 stage stamp：板级配置快照摘要或阶段输入摘要（DTS、fragment、overlay、
patch、模块源码等）不一致会直接失败，不会静默打包旧产物；无改动时只重新打包镜像。
配置变化会使已有 stamp 全部失效（简单保守）；只改 DTS/U-Boot fragment/overlay 等源文件时按阶段输入摘要定位受影响阶段。清理
命令会同步删除对应 stamp；谨慎使用 `clean all`，它会删除 `.BoardConfig.mk`、输出和
生成文件。完整审计见 [编译系统审计与修复记录](../history/build-system-audit.md)。

---

## 6. 烧写与板端 bring-up 验证

### 6.1 进入 Loader 并烧写

- 编译、环境检查、完整烧写与单分区烧写命令统一见
  [编译与烧写](../getting-started/build-and-flash.md#5-烧写)。
- 系统可启动且能 SSH 时用 `./project/scripts/debug/enter-loader.sh --wait` 进入 Loader，
  无需按 BOOT 键；系统无法启动时按住 BOOT 重新上电/连接 USB。
- 正常系统在线更新内核/rootfs 见 [在线调试与更新](../getting-started/debug-update.md)。

### 6.2 新板启动验收清单

- [ ] 串口/`earlycon`、U-Boot 版本、内核启动日志正常；
- [ ] `/proc/device-tree/model`、`/proc/device-tree/...` 外设节点正确；
- [ ] `/proc/mtd` / `/proc/partitions` 与 manifest 分区表一致；
- [ ] `/proc/cmdline` 中 root/rootfstype/ubi.mtd/partitions 正确；
- [ ] 根文件系统挂载为可写（或预期只读），`/oem`、`/userdata` 挂载正常；
- [ ] 网络：eth0、USB CDC-NCM/ADB 或产品要求的网络接口能通；
- [ ] 存储压测/重启/断电后重启能稳定启动；
- [ ] 驱动模块、媒体库、IQ 文件路径存在；sensor 初始化正常；
- [ ] 摄像头应用（如 UVC）按文档手动部署后可推流；
- [ ] 串口/SSH 登录、root 密码、USB gadget 复合配置符合产品要求。

默认 SBC 参考网络配置（当前 Pro Max overlay）：

- eth0：`192.168.10.93/24`
- USB CDC-NCM：板端 `172.32.0.93`，主机侧 `172.32.0.50/24`
- root 密码由 Buildroot defconfig 的 `BR2_TARGET_GENERIC_ROOT_PASSWD` 决定，当前为
  `luckfox`

---

## 7. 新增/修改/删除文件速查表

### 新增（典型新板）

| 路径 | 说明 |
| --- | --- |
| `project/boards/<soc>/<board>/board.mk` | 新板硬件事实 |
| `project/boards/<soc>/<board>/dts/*.dts`、`*.dtsi` | 板级设备树 |
| `project/boards/<soc>/<board>/linux/config/*.config` | 可选板级 kernel fragment |
| `project/boards/<soc>/<board>/uboot/...` | 可选板级 U-Boot 配置/DTS |
| `project/targets/BoardConfig-<组合>.mk` | 新板成品组合入口 |
| `project/rootfs/overlays/overlay-<name>/` | 新板静态 rootfs 文件 |
| `project/rootfs/scripts/<hook>.sh` | 新板 OEM/userdata/post 打包钩子 |
| `project/buildroot/configs/<name>_defconfig` | 新板 Buildroot 配置 |
| `project/patches/{linux,uboot,buildroot,media,packages}/...` | 项目源码 delta |

### 修改（复用层）

| 路径 | 何时修改 |
| --- | --- |
| `project/profiles/storage.mk` | 新存储介质或存储默认分区策略 |
| `project/profiles/system.mk` | 新 rootfs/product 形态 |
| `project/profiles/features.mk` | 新增可复用 feature |
| `project/boards/<soc>/common/common.mk` | 新 SoC/公共工具链默认值 |
| `project/boards/<soc>/common/dts/` | 同 SoC 多板共享 dtsi |
| `project/boards/<soc>/common/linux/config/` | 同 SoC 共享 kernel fragment |
| `project/boards/<soc>/common/uboot/` | 同 SoC 共享 U-Boot 配置 |
| `project/scripts/lib/config_model.sh` | 仅加载器/分区语法等框架级改动，不写板名特判 |

### 不应新增/修改（边界）

- 不要修改 `sysdrv/source/kernel/`、`sysdrv/source/uboot/u-boot/` 里的 vendor 源文件；
  源码 delta 用 `project/patches/`。
- 不要重新引入 `project/cfg/BoardConfig_IPC/BoardConfig-*.mk` 旧包装；target 直接放
  `project/targets/`。
- 不要把板级分支写进 `sysdrv/mk/*.mk`、`project/scripts/lib/{rootfs,mkimg,package}.sh`；配置差异用 profile/target 表达。
- 不要在 `project/boards/<soc>/<board>/dts/` 里修改 vendor 公共 SoC/EVB dtsi；
  公共 dtsi 留在 vendor 树，板级包含/覆盖即可。
- 基础 BSP rootfs 不内置应用；方案可选择打包并自启（例如 UVC solution），其他应用用 `project/scripts/debug/app.sh` 构建部署。

### 删除（退役板/功能时）

- 删除 `project/targets/BoardConfig-<选中的新板>.mk`；
- 若无其他 target 引用，删除 `project/boards/<soc>/<board>/`；
- 删除只被该板使用的 `project/rootfs/overlays/overlay-<name>/`、hook 脚本、
  Buildroot defconfig、feature case；
- 如果删除的是 feature/storage/profile 的最后引用，清理 `project/profiles/*.mk`
  对应分支；
- 不要删除 `project/profiles/{storage,system,features}.mk` 框架文件或其他板共用目录；
- 清理旧输出只在确认不再需要历史镜像时进行：`rm -rf output/boards/<board-id>`。

---

## 8. Fastboot / Thunder Boot 补充

仓库当前保留两个 legacy Fastboot 目标作为历史组合：

```text
pro-max-nand-fastboot
ultra-emmc-fastboot
```

它们的 `RK_ENABLE_FASTBOOT=y` 指 Rockchip Thunder Boot（不是 Android USB fastboot）：

- rootfs profile 用 `busybox`（legacy 路径，仍加载 `sysdrv/legacy/rootfs.mk`）；
- product profile 使用 `sbc`，由 `load_solution fastboot` 提供 `RK_META_SIZE`、
  `RK_UBOOT_RKBIN_MCU_CFG`、`RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT`、kernel
  patch/prebuilt overlay、bootargs/mkimg-boot/build-recovery/pre-oem/post-build hooks、
  rootfs overlay 与 fragments 等；
- 分区布局由 `solutions/fastboot/solution.mk` 的
  `solution_set_partition_table` 覆盖为 `meta/boot(erofs)/userdata` 等特殊布局；
- U-Boot 侧还需要 MCU 固件/`rkbin` overlay 和 MCU 工具链（可能依赖 `scons`）；
- recovery tiny rootfs 由 `build_recovery` 使用 `stage/recovery_rootfs`，和普通 rootfs
  共用 staging helper；
- legacy busybox fastboot rootfs 受 fastboot DTS 的 `ramdisk_r`（当前 20M）限制：
  `solutions/fastboot/hooks/pre-oem.sh` 会裁剪 gdb/gdbserver/adbd 和 VQE 模型，`firmware`
  合并前会先清理旧 `rootfs/oem`，避免上次打包残留；
- 验证 recovery 时可临时在 target 增加 `RK_ENABLE_RECOVERY=y` 执行
  `./build.sh --board ... recovery`，测完恢复 target/config；不要把它写进 SBC target。

如果新板不是 Thunder Boot，**不要**引入这些变量；按普通 `sbc + buildroot` 组合即可。

---

## 9. 常见问题索引

- **配置改了但固件仍是旧的**：`firmware` 的 stage stamp 校验失败，按提示先重建对应阶段；
  见 [构建流程详解](../reference/build-flow.md#6-stage-stamp-机制)。
- **Buildroot 包在 uClibc/GCC 8.3 下编不过**：按 [修改 Buildroot 配置](buildroot-config.md)
  在 `project/patches/buildroot/<pkg>/<version>/` 加最小 patch；常见问题见
  [常见问题与排错](../reference/troubleshooting.md)。
- **新板启动后分区不对**：先看 `output/boards/<board-id>/config/manifest.txt`、`strings
  output/boards/<board-id>/image/env.img` 和板端 `/proc/cmdline`、`/proc/mtd`、
  `/proc/partitions`，核对 [3.5 分区表](#35-选择或新增存储分区配置)。
- **新增存储介质要改什么**：先在 [3.5](#35-选择或新增存储分区配置) 给
  `profiles/storage.mk` 增加分支；若引入全新 `RK_BOOT_MEDIUM` token，还需补齐
  `project/scripts/lib/partitions.sh`、`mkimg.sh`、`package.sh` 中的启动参数/镜像/升级包分支并更新文档。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
