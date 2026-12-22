# 板级配置、设备树、Patch 与 Overlay 文件参考

本文说明当前 Luckfox Pico SDK 中与“板子”相关的配置、设备树、Kernel/U-Boot
fragment、patch、rootfs overlay 等文件的位置和使用方式。当前配置/构建模型已按 P2 重构落地，
文件位置以本文和 `docs/porting-new-board.md` 为准。

相关文档：

- [新增一块板：SDK 移植与配置指南](porting-new-board.md)
- [设备树与 Overlay](device-tree-overlay.md)
- [UVC app 试跑](uvc-app.md)
- [摄像头链路 / ISP / MPP 调研](camera-isp-mpp-notes.md)
- [构建流程](build-flow.md)
- [工程整理 Backlog](backlog.md)

## 1. 快速总览

```text
project/
├── boards/                         # 板级硬件事实（SoC/board）
│   ├── rv1106/common/{common.mk,linux/config/,uboot/{defconfigs,config,dts}/}
│   ├── rv1106/<board>/{board.mk,dts/,linux/config/}
│   ├── rv1103/common/{common.mk,dts/}
│   └── rv1103/<board>/{board.mk,dts/}
├── profiles/                       # 可复用配置表
│   ├── storage.mk                  # emmc / sd_card / spi_nand 分区与存储配置
│   ├── system.mk                   # rootfs(buildroot/busybox) 与 product(sbc/fastboot)
│   └── features.mk                 # wifi/rgb/overlay 等 feature 开关
├── targets/                        # 成品组合，唯一 BoardConfig 入口
│   └── BoardConfig-*.mk
├── rootfs/
│   ├── overlays/overlay-*          # rootfs 静态 overlay 目录
│   └── scripts/luckfox-*.sh        # pre/post 打包钩子脚本
├── buildroot/                      # BR2_EXTERNAL（defconfigs/board/post-build）
├── patches/                        # 项目 patch 仓库
│   ├── buildroot/<pkg>/<version>/  # Buildroot 全局 patch
│   └── packages/<pkg>/<version>/   # 板级工具包 patch
├── scripts/
│   ├── build-dtb.sh                # 外部板级 DTS -> dtb
│   ├── lib/config_model.sh         # 分层配置加载器 + 分区表函数
│   └── lib/{build,board,common,package,rootfs}.sh
├── app/uvc_app_tiny/               # 独立 UVC app（不进入板级固件）
└── app/archive/                    # 已归档的非 SBC 应用

sysdrv/
├── source/kernel/                  # vendor 5.10 内核基线
│   ├── arch/arm/configs/           # 仅保留 vendor 基线 defconfig（如 luckfox_rv1106_linux_defconfig）
│   └── arch/arm/boot/dts/          # 仅保留 vendor SoC/EVB 公共 dtsi
├── source/uboot/u-boot/            # vendor U-Boot 基线
└── tools/board/                    # 板上辅助工具源码/构建（patch 目录已外置到 project/patches）

project/build.sh                    # 唯一入口（lunch/info/config/kernel/uboot/rootfs/media/firmware...）
```

> 注意：根目录 `build.sh` 是 `project/build.sh` 的入口软链；静态 `rootfs overlay`
> 统一位于 `project/rootfs/overlays/`。

## 2. 分层配置模型

### 2.1 加载顺序

目标文件通过 `project/scripts/lib/config_model.sh::load_board_config_model` 加载：

```text
SoC common
  → board.mk
  → storage profile
  → rootfs profile
  → product profile
  → features（按目标文件中的顺序）
  → 目标文件的显式覆盖（少量差异）
```

- `project/targets/BoardConfig-*.mk` 是唯一的 BoardConfig 入口；旧
  `project/cfg/BoardConfig_IPC/BoardConfig-*.mk` 包装层已删除；
- board/common 是普通 bash 片段；storage/rootfs/product/features 由
  `profiles/{storage,system,features}.mk` 中的表驱动函数加载；
- 后面的层覆盖前面；列表类（如 `RK_POST_OVERLAY`）用 `append_var` 追加；
- target 文件只负责组合和少量差异覆盖。

### 2.2 15 个目标组合

当前 `project/targets/` 下共 15 个组合（与旧 BoardConfig 同名）：

| Target | Board | Storage | Rootfs | Product | 主要 features |
| --- | --- | --- | --- | --- | --- |
| EMMC-Buildroot-RV1106_86Panel | rv1106/luckfox-pico-86panel | emmc | buildroot | sbc | base_overlay rgb 86panel wifi |
| EMMC-Buildroot-RV1106_Pi | rv1106/luckfox-pico-pi | emmc | buildroot | sbc | config_overlay base_overlay ppp_sim7600g wifi |
| EMMC-Buildroot-RV1106_Ultra | rv1106/luckfox-pico-ultra | emmc | buildroot | sbc | config_overlay base_overlay rgb wifi |
| EMMC-Buildroot-RV1106_Zero | rv1106/luckfox-pico-zero | emmc | buildroot | sbc | config_overlay base_overlay wifi |
| EMMC-Busybox-RV1106_Ultra_FASTBOOT | rv1106/luckfox-pico-ultra | emmc | busybox | fastboot | —（大量旧 fastboot 覆盖） |
| SD_CARD-Buildroot-RV1103_Pico | rv1103/luckfox-pico | sd_card | buildroot | sbc | config_overlay base_overlay |
| SD_CARD-Buildroot-RV1103_Mini | rv1103/luckfox-pico-mini | sd_card | buildroot | sbc | config_overlay base_overlay |
| SD_CARD-Buildroot-RV1103_Plus | rv1103/luckfox-pico-plus | sd_card | buildroot | sbc | config_overlay base_overlay |
| SD_CARD-Buildroot-RV1103_WebBee | rv1103/luckfox-pico-webbee | sd_card | buildroot | sbc | base_overlay webbee nocsi |
| SD_CARD-Buildroot-RV1106_ProMax | rv1106/luckfox-pico-pro-max | sd_card | buildroot | sbc | config_overlay base_overlay |
| SPI_NAND-Buildroot-RV1103_Mini | rv1103/luckfox-pico-mini | spi_nand | buildroot | sbc | config_overlay base_overlay webbee wifibt wifi |
| SPI_NAND-Buildroot-RV1103_Plus | rv1103/luckfox-pico-plus | spi_nand | buildroot | sbc | config_overlay base_overlay wifibt wifi |
| SPI_NAND-Buildroot-RV1103_WebBee | rv1103/luckfox-pico-webbee | spi_nand | buildroot | sbc | base_overlay webbee wifibt wifi nocsi |
| SPI_NAND-Buildroot-RV1106_ProMax | rv1106/luckfox-pico-pro-max | spi_nand | buildroot | sbc | config_overlay base_overlay wifibt wifi |
| SPI_NAND-Busybox-RV1106_ProMax_FASTBOOT | rv1106/luckfox-pico-pro-max | spi_nand | busybox | fastboot | —（旧 fastboot 覆盖） |

当前实际使用目标：`SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk`。

## 3. 各类参数放在哪里

### 3.1 SoC/公共基线：`project/boards/<soc>/common/common.mk`

当前设置：

- `RK_ARCH=arm`
- `RK_CHIP=rv1106`（RV1103 板沿用当前 SDK 的 `rv1106` media/chip token）
- `RK_TOOLCHAIN_CROSS=arm-rockchip830-linux-uclibcgnueabihf`
- `RK_MISC=wipe_all-misc.img`

修改影响所有同 SoC 目标。

### 3.2 板级硬件事实：`project/boards/<soc>/<board>/board.mk`

存放只属于硬件板卡的事实：

| 参数 | 说明 | 例（Pico Pro Max） |
| --- | --- | --- |
| `RK_KERNEL_DTS` | 板级 DTS 文件名 | `rv1106g-luckfox-pico-pro-max.dts` |
| `RK_BOOTARGS_CMA_SIZE` | CMA 大小 | `66M` |
| `RK_CAMERA_SENSOR_IQFILES` | 支持的 sensor IQ JSON | `sc4336_... sc3336_... mis5001_...` |
| `RK_CAMERA_SENSOR_CAC_BIN` | CAC 校准文件名 | `CAC_sc4336_OT01_40IRC_F16` |
| `RK_ENABLE_WIFI_CHIP` | Wi-Fi 芯片分支 | EMMC 板为 `AIC8800DC`；Pro Max SPI 目前没有单独设置 |

板级文件位置：

```text
project/boards/rv1106/luckfox-pico-pro-max/
├── board.mk
├── dts/
│   ├── rv1106g-luckfox-pico-pro-max.dts
│   ├── rv1106-luckfox-pico-pro-max-ipc.dtsi
│   └── rv1106g-luckfox-pico-pro-max-fastboot.dts
└── linux/config/                 # 可选板级 fragment
```

### 3.3 存储与分区：`project/profiles/storage.mk`

`load_storage_profile` 按 `emmc` / `sd_card` / `spi_nand` 分支返回三组事实：

1. `RK_BOOT_MEDIUM`
2. 默认 U-Boot fragment（EMMC/SD 用 `rk-emmc.config`，SPI NAND 用 `rk-sfc.config`）
3. 分区表和文件系统表，通过 `set_partition_table` 定义（存储差异本质上就是这三项；
   fastboot/TB 的 meta/boot/ramdisk 等特殊布局仍由 fastboot target 覆盖）：

```bash
PARTITION_FS_ORDER="rootfs oem userdata"
set_partition_table \
    env:256K:raw \
    idblock:256K@256K:raw \
    uboot:512K:raw \
    boot:4M:fit \
    oem:30M:ubifs:/oem \
    userdata:6M:ubifs:/userdata \
    rootfs:85M:ubifs:IGNORE
```

`set_partition_table` 自动派生：

- `RK_PARTITION_CMD_IN_ENV`（`256K(env),...`）
- `RK_PARTITION_FS_TYPE_CFG`（`rootfs@IGNORE@ubifs,...`，按 `PARTITION_FS_ORDER`）
- `RK_PARTITION_TABLE`（原始结构化定义，写入 manifest）

板级差异（例如 Pro Max 210M rootfs、fastboot 的 meta/boot/userdata 布局）在
`project/targets/BoardConfig-*.mk` 末尾再次调用 `set_partition_table` 覆盖。
`RK_PARTITION_CMD_IN_ENV` / `RK_PARTITION_FS_TYPE_CFG` 当前仅作为打包脚本的过渡兼容输出，
后续 P2.6 会直接消费结构化表。

### 3.4 rootfs 与产品形态：`project/profiles/system.mk`

`load_rootfs_profile`：

- `buildroot`：`LF_TARGET_ROOTFS=buildroot`、默认 kernel/U-Boot defconfig、
  `RK_ENABLE_ROCKCHIP_TEST=y`、`RK_PRE_BUILD_USERDATA_SCRIPT`、
  默认 `RK_BUILDROOT_DEFCONFIG=luckfox_pico_defconfig`
- `busybox`：`LF_TARGET_ROOTFS=busybox`（仅旧 fastboot/recovery 路径使用）

`load_product_profile`：

- `sbc`：`RK_BUILD_APP_TO_OEM_PARTITION=y`、`RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh`
- `fastboot`（历史 fastboot/TB 产品）：
  - `RK_ENABLE_FASTBOOT=y`、`RK_ENABLE_RNDIS=y`、`RK_TINY_META=n`
  - `RK_META_SIZE=393216`、`RK_UBOOT_RKBIN_MCU_CFG=rv1106_evb-SC3338-ADC`
  - `RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_tb_defconfig`
  - `RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT=...`、`RK_POST_OVERLAY=overlay-luckfox-fastboot`
  - `RK_PRE_BUILD_OEM_SCRIPT=luckfox-rv1106-tb-pre-oem.sh`

Buildroot defconfig 覆盖（如 EMMC 板使用 `luckfox_pico_w_defconfig`）放在 target 的
少量覆盖里。

### 3.5 可组合 feature：`project/profiles/features.mk`

`load_profile_feature` 表：

| feature | 作用 |
| --- | --- |
| `config_overlay` | 追加 `overlay-luckfox-config` |
| `base_overlay` | 追加 `overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow` |
| `wifi` | `RK_ENABLE_WIFI=y` |
| `wifibt` | 追加 `overlay-luckfox-wifibt-firmware` |
| `rgb` | 追加 `overlay-luckfox-buildroot-rgb` 和 U-Boot fragment `rv1106-luckfox-rgb-reset.config` |
| `webbee` | 追加 `overlay-luckfox-buildroot-webbee` |
| `86panel` | 追加 `overlay-luckfox-buildroot-86panel` |
| `ppp_sim7600g` | 追加 `overlay-luckfox-ppp overlay-luckfox-buildroot-sim7600g` |
| `nocsi` | 设置 `RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-nocsi-oem-pre.sh` |

新增 feature：在 `features.mk` 的 case 中加一个分支，并在目标组合的 features
列表末尾加入名称；需要追加 overlay 使用 `append_var RK_POST_OVERLAY "..."`。

### 3.7 成品目标：`project/targets/BoardConfig-*.mk`

典型内容：

```bash
#!/bin/bash
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifibt wifi

# 仅该目标需要的少量覆盖
PARTITION_FS_ORDER="rootfs oem userdata"
set_partition_table \
    env:256K:raw idblock:256K@256K:raw uboot:512K:raw \
    boot:4M:fit oem:30M:ubifs:/oem userdata:10M:ubifs:/userdata rootfs:210M:ubifs:IGNORE
```

修改目标差异时优先放回 board/storage/product/feature 层；只有同时跨多层且仅该组合
需要时才写在 target 覆盖区。

### 3.8 配置外置结果（生成的只读参考）

运行任意会写配置的命令（如 `./build.sh --board ... config`、`kernel`、`firmware`）后：

```text
output/boards/<board-id>/config/
├── board.mk            # Make 读取的主配置（向后兼容）
├── resolved.mk         # 与 board.mk 相同，方便直接查看最终值
├── linux.fragments     # kernel 外部 fragment 实际路径列表
├── uboot.fragments     # U-Boot 外部 fragment 实际路径列表
├── rootfs.overlays     # RK_POST_OVERLAY 展开后的列表
└── manifest.txt        # target/source/board 组合、DTS、分区表等摘要
```

只读命令 `info` 不写文件；`--board` 临时选择不改 `.BoardConfig.mk`。

## 4. 设备树（DTS/DTSI）

### 4.1 存放位置

- 板级 DTS/DTSI：`project/boards/<soc>/<board>/dts/`
- 同 SoC 共享板级 DTSI：`project/boards/<soc>/common/dts/`
  - 例：`project/boards/rv1103/common/dts/rv1103-luckfox-pico-ipc.dtsi`
- U-Boot 板级 DTS：`project/boards/rv1106/common/uboot/dts/`
- vendor 公共 SoC/EVB dtsi：仍在
  `sysdrv/source/kernel/arch/arm/boot/dts/{rv1106.dtsi,rv1106-evb.dtsi,rv1106-amp.dtsi,...}`
  和 `sysdrv/source/uboot/u-boot/arch/arm/dts/`

### 4.2 kernel DTS 如何编译

`sysdrv/mk/kernel.mk` 不再调用 vendor 的 `%.dtb` kbuild 规则，而是：

1. 根据 `KERNEL_DTS` 在 `project/boards/*/*/dts/` 或 vendor dts 目录找到源文件；
2. 正常编译 `zImage Image.gz`，生成 `scripts/dtc/dtc`；
3. 调用 `project/scripts/build-dtb.sh kernel ...`：
   - 预处理 include 顺序：板级 `dts/` → `common/dts/` → vendor `arch/arm/boot/dts/`
     → kernel `scripts/dtc/include-prefixes`
   - 使用 kernel 自己的 `scripts/dtc/dtc`，`CONFIG_DTC_SYMBOLS=y` 时加 `-@`
   - 输出到 `output/boards/<target>/build/work/objs_kernel/arch/arm/boot/dts/<dts>.dtb`
   - 随后由 kernel `scripts/mkimg` 生成 `resource.img` 和 `boot.img`
4. 不向 vendor kernel 树复制/软链板级文件。

### 4.3 U-Boot DTS 如何编译

- 默认 Buildroot 板使用 vendor `rv1106-evb`，不需要外部 DTS；
- fastboot 板 `CONFIG_DEFAULT_DEVICE_TREE` 为 `rv1106-luckfox-spi-nand-tb` 等时，
  `sysdrv/mk/uboot.mk` 在 `project/boards/*/common/uboot/dts` 找到外部 DTS，
  用 `build-dtb.sh uboot` 编译，再通过 `EXT_DTB` 传给 `make.sh` 和 U-Boot 打包；
- 编译生成的 `.dtb` 位于 U-Boot 构建输出目录，`uboot_clean` 会清理
  `arch/arm/dts/rv1106-luckfox*.dtb`。

### 4.4 修改/新增板级 DTS

- 改现有板级文件直接在 `project/boards/.../dts/` 修改；
- 新增独立 DTS：复制到同板 `dts/` 下，修改 target/board 的 `RK_KERNEL_DTS`；
- 自动按文件名发现，不需要改 vendor `arch/arm/boot/dts/Makefile`；
- 注意不要覆盖 vendor 公共 SoC/EVB dtsi；`#include "rv1106.dtsi"` 由 include 路径解析；
- 不要硬编码 `root=/dev/...`，root/rootfstype 由分区配置推导。

## 5. Kernel / U-Boot 配置与 fragment

### 5.1 基线 defconfig 与外部 fragment

- Kernel 基线 defconfig 仍在 vendor：
  `sysdrv/source/kernel/arch/arm/configs/*_defconfig`（如 `luckfox_rv1106_linux_defconfig`）
- U-Boot 基线 defconfig 在 vendor：
  `sysdrv/source/uboot/u-boot/configs/rv1106-evb...` 等；Luckfox board defconfig 已移到
  `project/boards/rv1106/common/uboot/defconfigs/`
- 板级/复用 kernel fragment 位置：
  - `project/boards/<soc>/common/linux/config/*.config`
  - `project/boards/<soc>/<board>/linux/config/*.config`
  - 当前示例：`rv1106-bt.config`、`rv1106-nand.config`、`rv1106-rndis.config`、
    `rv1106-smart-door.config`、`rv1106-recovery.config`、`luckfox_rv1106-tb.config` 等
- U-Boot fragment 位置：
  - `project/boards/rv1106/common/uboot/config/*.config`（`rk-emmc.config`、`rk-sfc.config`、
    `rv1106-luckfox-rgb-reset.config`）

### 5.2 合并方式

- `sysdrv/mk/config.mk` 解析 fragment 名称到实际路径，生成
  `KERNEL_CFG_FRAGMENT_PATHS` / `UBOOT_CFG_FRAGMENT_PATHS`；
- Kernel：先 `make <defconfig>` 生成 `.config`，再在 `objs_kernel/` 工作区运行
  `scripts/kconfig/merge_config.sh -m .config <paths>`，再 `olddefconfig`；
- U-Boot：通过 `scripts/kconfig/conf --defconfig=<path> Kconfig` 加载外部 defconfig，
  再 `merge_config.sh -m .config <paths>` + `conf --olddefconfig Kconfig`；
- vendor 源码树中的 configs 文件不被修改。

### 5.3 修改方法

- 板级/产品 kconfig 差量：新增或修改 `project/.../linux/config/*.config` 或
  `.../uboot/config/*.config`，在对应 layer 或 target 的
  `RK_KERNEL_DEFCONFIG_FRAGMENT` / `RK_UBOOT_DEFCONFIG_FRAGMENT` 中引用；
- U-Boot defconfig：放 `project/boards/rv1106/common/uboot/defconfigs/`，target 中用
  `RK_UBOOT_DEFCONFIG=<name>_defconfig` 指定；
- 基线 defconfig 若要升级/调整，项目源码 delta 提取到 `project/patches/{linux,uboot}/`。

## 6. Patch

### 6.1 当前已迁移到 `project/patches/`

```text
project/patches/
├── README.md
├── linux/5.10.160/               # kernel 项目 patch
├── uboot/2017.09/                # U-Boot 项目 patch（当前为空）
├── buildroot/                    # Buildroot 全局 patch
├── media/{alsa-lib/1.1.5,libv4l/1.16.5,argp/1.3}/
└── packages/
    ├── android-tools/4.2.2/
    ├── eudev/3.2.7/
    ├── kmod/29/
    ├── util-linux/2.37.2/
    ├── openssl/1.1.1h/
    └── busybox/1.27.2/
```

对应 Makefile 使用相对/绝对路径引用这些 patch 目录，统一复制到包构建工作区后应用；
源码树中因解包产生的 patch 副本属于 ignored 构建残留，不是仓库维护来源。

### 6.2 kernel / U-Boot 与第三方包 patch 位置

- Buildroot 全局 patch：`project/patches/buildroot/<pkg>/<ver>/*.patch`
  - BR2_EXTERNAL 根目录：`project/buildroot/`
  - defconfig 中 `BR2_GLOBAL_PATCH_DIR="$(BR2_EXTERNAL_LUCKFOX_PATH)/../patches/buildroot"`
- media 第三方包 patch：`project/patches/media/{alsa-lib/1.1.5,libv4l/1.16.5,argp/1.3}/`
  - 对应 Makefile 通过相对路径引用，不再放在 media 包源码目录旁
- kernel 项目 patch：`project/patches/linux/5.10.160/`
  - `sync-patched-source.sh` 在 `<RK_WORK_DIR>/kernel_src/` 创建干净 vendor 基线
    的板级工作树并应用 patch，列表写入 `build/work/sysdrv/kernel_patches.list`
- U-Boot 项目 patch：`project/patches/uboot/2017.09/`
  - 当前无项目自有源码 delta；构建时在 `<RK_WORK_DIR>/uboot/u-boot/` 工作树应用，
    列表写入 `build/work/sysdrv/uboot_patches.list`
- kernel/U-Boot 的 vendor 源码树 `sysdrv/source/...` 保持只读；若存在旧解包/构建残留，
  先清理未跟踪文件再构建（如 `git clean -fdx sysdrv/source/uboot`）。

### 6.3 新增 patch 的方法

- 板级工具包 patch：放 `project/patches/packages/<pkg>/<version>/`，编号命名，
  同步更新对应 `sysdrv/tools/board/.../Makefile` 的 patch 目录变量；
- kernel 项目 patch：放 `project/patches/linux/5.10.160/*.patch`（`patch -p1`，
  路径相对 kernel 源码根）；构建时在 `<RK_WORK_DIR>/kernel_src/` 创建干净
  vendor 基线的板级硬链接工作树并应用，vendor 树只读；
- U-Boot 项目 patch：放 `project/patches/uboot/2017.09/*.patch`（`patch -p1`，
  路径相对 U-Boot 源码根）；构建时在 `<RK_WORK_DIR>/uboot/u-boot/` 工作树应用；
- 实际应用列表与 SHA-256 记录到
  `output/boards/<board-id>/build/work/sysdrv/{kernel,uboot}_patches.list`；
- 不建议直接修改 vendor `sysdrv/source/...` 树。

## 7. Rootfs overlay 与启动脚本

### 7.1 静态 rootfs overlay 目录

当前仍位于：

```text
project/rootfs/overlays/
├── overlay-luckfox-config/               # luckfox-config、iomux、运行时 dtbo 工具等
├── overlay-luckfox-buildroot-init/       # 网络、profile、S02/99 初始化脚本
├── overlay-luckfox-buildroot-shadow/     # shadow/ssh/samba 配置
├── overlay-luckfox-buildroot-rgb/        # RGB 相关脚本
├── overlay-luckfox-buildroot-86panel/    # 86Panel 专属脚本/程序
├── overlay-luckfox-buildroot-webbee/     # WebBee 专属库/脚本
├── overlay-luckfox-buildroot-sim7600g/   # modem 相关
├── overlay-luckfox-ppp/                  # PPP peers 配置
├── overlay-luckfox-wifibt-firmware/      # Wi-Fi/BT firmware
├── overlay-luckfox-fastboot/             # fastboot 板 rootfs 配置
├── overlay-luckfox-buildroot-tiny/       # legacy tiny rootfs
├── overlay-luckfox-glibc*/               # legacy glibc 配置
```

### 7.2 如何选用

- 由 `RK_POST_OVERLAY` 控制，feature profile 使用 `append_var` 追加：
  ```bash
  append_var RK_POST_OVERLAY "overlay-luckfox-wifibt-firmware"
  ```
- Buildroot 构建时通过 `BR2_ROOTFS_POST_BUILD_SCRIPT` 调用
  `project/buildroot/board/luckfox/post-build.sh`，
  按 `RK_POST_OVERLAY` 列表 rsync overlay 到 Buildroot `TARGET_DIR`。
- 展开后的 overlay 列表写入
  `output/boards/<target>/config/rootfs.overlays`。
- 新增 overlay：在 `project/rootfs/overlays/` 建 `overlay-<name>/`，在对应
  feature 或 target 中追加 `overlay-<name>`；`project/rootfs/overlays/` 是唯一 overlay 位置。

### 7.3 pre/post 打包脚本与分区挂载脚本

位于 `project/rootfs/scripts/`：

- `luckfox-buildroot-oem-pre.sh`、`luckfox-buildroot-nocsi-oem-pre.sh`
- `luckfox-rv1106-tb-pre-oem.sh`（裁剪 legacy busybox rootfs 以适配 fastboot ramdisk）
- `luckfox-rv1106-tb-emmc-post.sh`、`luckfox-rv1106-tb-spi_nand-post.sh`
- `luckfox-userdata-pre.sh`

由 `RK_PRE_BUILD_OEM_SCRIPT`、`RK_POST_BUILD_SCRIPT`、
`RK_PRE_BUILD_USERDATA_SCRIPT` 指定；均为项目脚本，构建打包时从
`project/rootfs/scripts/<script>` 执行。

### 7.4 运行时设备树 overlay（与构建期 rootfs overlay 区分）

- `overlay-luckfox-config` 中的 `S99luckfoxcustomoverlay` 和 `luckfox-config` 支持在
  板端加载 `/mnt/cfg/dtb` 下的 DTS/DTBO（如 `/mnt/cfg/fdt_overlay/*.dts`、`dtbo/*.dts`）；
- 这属于运行时动态 overlay，不是 Buildroot rootfs overlay；
- 对于启动早期必须生效的改动，仍应直接修改板级静态 DTS（`project/boards/.../dts/`），
  详见 [device-tree-overlay.md](device-tree-overlay.md)。

## 8. 当前配置生成与使用命令

```bash
# 查看当前组合及解析后的路径
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk info

# 生成/刷新 output/boards/<id>/config/*
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk config

# 只编 kernel（外部 DTS + 外部 fragments）
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk kernel

# 只编 U-Boot（外部 defconfig/fragment/DTS）
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk uboot

# 完整板级/固件
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk all
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk firmware

# 单独应用实验（不进固件）
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy/run/status/stop
```

## 9. 新增一块板/一个组合的最小步骤

完整的移植流程、各层文件增删改、patch 规则和 bring-up 验收清单见
[porting-new-board.md](porting-new-board.md)；下面是最小校验步骤。

1. 在 `project/boards/<soc>/<board>/` 放置 `board.mk` 和 `dts/` 文件（复杂共享 dtsi 放到
   `project/boards/<soc>/common/dts/`）；
2. 在 `project/targets/` 新建 `BoardConfig-<组合>.mk`，调用
   `load_board_config_model <board> <storage> <rootfs> <product> [features]`；
3. 硬件/存储/rootfs/product/feature 复用差异优先修改
   `project/profiles/{storage,system,features}.mk` 中对应表项；
4. 若只有该组合需要，在 target 末尾写少量 `export` 或 `set_partition_table` 覆盖；
5. 运行 `./build.sh --board <target>.mk config` 检查 `resolved.mk/manifest.txt`，再构建
   `kernel`、`uboot`、`firmware`。

## 10. 当前迁移状态与注意点

- 板级配置、DTS、U-Boot/内核 fragment、Buildroot external、patch、rootfs overlay、
  pre/post 脚本均已迁到项目目录；旧 BoardConfig 包装层和旧 `project/cfg/BoardConfig_IPC/`
  配置文件已删除；
- 配置文件已收敛为 board/common + `profiles/{storage,system,features}.mk` + 15 个
  `project/targets/BoardConfig-*.mk`；
- 分区表已用 `set_partition_table` 单表维护，旧的两个变量仍由它派生供当前打包脚本使用；
- fastboot/Thunder Boot 与 legacy busybox 仍保留为历史组合，其特殊布局/打包由
  fastboot target 覆盖，MCU 打包需要 `scons`/MCU 工具链；
- 旧的 fastboot BoardConfig 应用特化已清理，但旧板型是否退役归档仍待确认。
