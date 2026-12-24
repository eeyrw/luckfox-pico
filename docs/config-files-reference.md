# 板级配置文件速查

本文只列文件位置、层级职责和当前组合；完整移植步骤见
[porting-new-board.md](porting-new-board.md)，编译与烧写见
[build-and-flash.md](build-and-flash.md)，各阶段输入/输出见
[build-flow.md](build-flow.md)。应用导致 kernel patch/DTS/模块不同时的目录划分与
现状边界见 [application-profiles.md](application-profiles.md)。

## 1. 配置文件放在哪里

| 层级 | 文件 | 职责 |
| --- | --- | --- |
| SoC 公共 | `project/boards/<soc>/common/common.mk` | `RK_ARCH`、`RK_CHIP`、工具链、`RK_MISC` 等 |
| 板级硬件 | `project/boards/<soc>/<board>/board.mk` | DTS 文件名、CMA、sensor IQ/CAC、Wi-Fi 芯片等硬件事实 |
| 存储 profile | `project/profiles/storage.mk` | `emmc`/`sd_card`/`spi_nand` 的启动介质、U-Boot fragment、默认分区表 |
| rootfs/profile | `project/profiles/system.mk` | `buildroot`/`busybox` rootfs 与 `sbc` product |
| feature | `project/profiles/features.mk` | wifi/wifibt/bt/gt911/w_defconfig/rgb/overlay/ppp/nocsi 等可复用能力 |
| 成品组合 | `project/targets/BoardConfig-*.mk` | 唯一入口：只组合 board/storage/rootfs/features/solution，不内联特定配置 |
| 应用方案 | `project/solutions/<name>/` | 全栈方案：kernel patch/config、DTS 增量、Buildroot fragment、rootfs overlay、钩子脚本、模块加载脚本、FIT 模板、应用源码 |
| rootfs 文件 | `project/rootfs/overlays/overlay-*/` | 公共静态 rootfs overlay（`RK_POST_OVERLAY`） |
| 打包钩子 | `project/rootfs/scripts/*.sh` | OEM/userdata pre、board post 钩子 |
| Buildroot | `project/buildroot/` | `BR2_EXTERNAL`：defconfig、`configs/fragments/`（profile/storage 通用包与工具开关）、`package/`（项目 BR2_EXTERNAL package）、`board/luckfox/`、公共 overlay |
| 补丁 | `project/patches/` | 公共 linux/uboot/buildroot/packages patch 仓库（方案专属 kernel patch 在 solution 内） |

旧 `project/cfg/BoardConfig_IPC/` 包装层与配置文件已删除。

加载顺序：SoC common → `board.mk` → storage → rootfs → product → features（按 target
参数顺序）→ `load_solution`（一个或多个方案）→ target 末尾覆盖。`rv1103/common/common.mk`
复用 `rv1106/common/common.mk` 的 arch/chip token/toolchain 默认值（`RK_CHIP` 历史语义
仍为 `rv1106`）。target 示例：

```bash
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifibt wifi
load_solution uvc
```

生成结果位于 `output/boards/<board-id>/config/`：

| 文件 | 内容 |
| --- | --- |
| `inputs.mk` | 稳定配置输入：BoardConfig/board/storage/rootfs/feature/solution 字段 |
| `paths.mk` | 仅包含供 Makefile/子进程读取的派生路径（输出/buildroot/work/staging 等）、分区参数和内部状态；纯 shell 内部路径不再导出写入 |
| `board.mk` | 兼容聚合入口，include `inputs.mk` 与 `paths.mk`，供子 Makefile 使用 |
| `resolved.mk` | 完整配置快照（包含 `inputs.mk` + `paths.mk` 的全部变量），供检查/调试 |
| `linux.fragments` / `uboot.fragments` | 外部 fragment 解析后的实际路径 |
| `rootfs.overlays` | `RK_POST_OVERLAY` 展开列表 |
| `manifest.txt` | target/source、board 组合、DTS、分区表、solution kernel patches/overlays 摘要 |

`inputs.mk` 与 `paths.mk` 分离是为了避免把运行期内部路径继续混进用户配置输入；
`board.mk` 只为直接 `make -C sysdrv/media/app` 保持兼容。stage stamp 的配置列
直接使用 `board_config_fingerprint` 散列整份 `inputs.mk`/`paths.mk`；任何板级配置
变化会使已有 stamp 全部失效（安全优先，避免分散的按阶段变量白名单漏检）。

查看生成配置、最终内核 DTB、`.env.txt`、内核/Buildroot `.config` 与 rootfs staging
的具体命令见 [inspect-build-output.md](inspect-build-output.md)。

Buildroot 目标可同时使用 `RK_BUILDROOT_FRAGMENTS`（profile/storage 通过
`project_add_buildroot_fragment` 追加）与 `RK_SOLUTION_BUILDROOT_FRAGMENTS`（solution
通过 `solution_add_buildroot_fragment` 追加）；两者都会写入 `inputs.mk` 并由
`sysdrv/mk/buildroot.mk` 合并到 defconfig 后执行 `olddefconfig`。

只读命令（`info`/`check` 等）不写这些文件；`--board <path|filename>` 只影响当前调用，
不修改 `.BoardConfig.mk`。

## 2. 当前 16 个目标组合

除特别标注外，所有 target 文件前缀为 `BoardConfig-`、后缀为 `.mk`，位于
`project/targets/`。

| Target（去前后缀） | Board | Storage | Rootfs | Product | Features |
| --- | --- | --- | --- | --- | --- |
| `86panel-emmc` | rv1106/luckfox-pico-86panel | emmc | buildroot | sbc | base_overlay rgb 86panel bt gt911 wifi w_defconfig |
| `pi-emmc` | rv1106/luckfox-pico-pi | emmc | buildroot | sbc | config_overlay base_overlay bt ppp_sim7600g wifi w_defconfig |
| `ultra-emmc` | rv1106/luckfox-pico-ultra | emmc | buildroot | sbc | config_overlay base_overlay rgb wifi bt w_defconfig |
| `zero-emmc` | rv1106/luckfox-pico-zero | emmc | buildroot | sbc | config_overlay base_overlay wifi bt w_defconfig |
| `ultra-emmc-fastboot` | rv1106/luckfox-pico-ultra | emmc | busybox | sbc | load_solution fastboot |
| `pico-sd` | rv1103/luckfox-pico | sd_card | buildroot | sbc | config_overlay base_overlay |
| `mini-sd` | rv1103/luckfox-pico-mini | sd_card_256k | buildroot | sbc | config_overlay base_overlay |
| `plus-sd` | rv1103/luckfox-pico-plus | sd_card_256k | buildroot | sbc | config_overlay base_overlay |
| `webbee-sd` | rv1103/luckfox-pico-webbee | sd_card_256k | buildroot | sbc | base_overlay webbee nocsi |
| `pro-max-sd` | rv1106/luckfox-pico-pro-max | sd_card_256k | buildroot | sbc | config_overlay base_overlay |
| `mini-nand` | rv1103/luckfox-pico-mini | spi_nand | buildroot | sbc | config_overlay base_overlay webbee wifibt wifi |
| `plus-nand` | rv1103/luckfox-pico-plus | spi_nand | buildroot | sbc | config_overlay base_overlay wifibt wifi |
| `webbee-nand` | rv1103/luckfox-pico-webbee | spi_nand | buildroot | sbc | base_overlay webbee wifibt wifi nocsi |
| `pro-max-nand-uvc` | rv1106/luckfox-pico-pro-max | spi_nand | buildroot | sbc | config_overlay base_overlay wifibt wifi（solution: uvc） |
| `pro-max-nand-audio-rt` | rv1106/luckfox-pico-pro-max | spi_nand | buildroot | sbc | config_overlay base_overlay wifibt wifi（solution: audio_rt） |
| `pro-max-nand-fastboot` | rv1106/luckfox-pico-pro-max | spi_nand | busybox | sbc | load_solution fastboot |

去前缀后缀后的完整名称即 `output/boards/<board-id>/` 的 `<board-id>`。当前默认目标：

```text
BoardConfig-pro-max-nand-uvc.mk
```

## 3. 可复用 feature

`project/profiles/features.mk` 的 `load_profile_feature`：

| feature | 作用 |
| --- | --- |
| `config_overlay` | 追加 `overlay-luckfox-config` |
| `base_overlay` | 追加 `overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow` |
| `wifi` | `RK_ENABLE_WIFI=y` |
| `wifibt` | 追加 `overlay-luckfox-wifibt-firmware` |
| `bt` | 追加 `rv1106-bt.config` kernel fragment |
| `gt911` | 追加 `rv1106-gt911-module.config` kernel fragment |
| `w_defconfig` | 选择 `RK_BUILDROOT_DEFCONFIG=luckfox_pico_w_defconfig` |
| `rgb` | 追加 RGB overlay 与 U-Boot fragment `rv1106-luckfox-rgb-reset.config` |
| `webbee` | 追加 `overlay-luckfox-buildroot-webbee` |
| `86panel` | 追加 `overlay-luckfox-buildroot-86panel` |
| `ppp_sim7600g` | 追加 PPP / sim7600g overlay 与 `luckfox_rv1106-wwan-ndis-ppp.config` |
| `nocsi` | 设置 `RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-nocsi-oem-pre.sh` |
| `st7565` | Pro Max 双 ST7565 LCD：追加 `rv1106-st7565-dual.config` kernel fragment 与 `overlay-luckfox-buildroot-pro-max-st7565`（tty1 副终端） |

product/profile 要点：

- `buildroot`：`LF_TARGET_ROOTFS=buildroot`，默认 `luckfox_pico_defconfig`；
- `busybox`：legacy，仅两个 FASTBOOT target 和 recovery tiny rootfs 使用；
- `sbc`：非 SD 卡方案 `RK_BUILD_APP_TO_OEM_PARTITION=y`，SD 卡自动禁用 OEM 分区；
- fastboot 产品模式不再属于 product profile，而是 `project/solutions/fastboot/`：
  包含 TB/recovery kernel fragments、DTS 变体、sensor IQ、meta、U-Boot defconfig、
  post-build/pre-oem 钩子、rootfs overlay、FIT 模板和按 `emmc`/`spi_nand` 选择的分区表；
- 分区使用 `set_partition_table` 单表定义，具体语法和示例见
  [porting-new-board.md#35-选择或新增存储分区配置](porting-new-board.md#35-选择或新增存储分区配置)；
- `profiles/storage.mk` 中 `sd_card_256k` 对应 Mini/Plus/WebBee/ProMax 的 256K U-Boot
  SD 卡布局；存储 profile 负责启动介质、U-Boot fragment 和该介质默认分区表。
  产品/方案专属分区表（例如 Pro Max IPC 的 30M oem / 10M userdata / 210M rootfs）
  由 solution 的 `solution_set_partition_table` 声明并覆盖默认布局；target 不写分区表。

## 4. DTS 与 fragment

| 类型 | 位置 |
| --- | --- |
| 板级 kernel DTS/DTSI | `project/boards/<soc>/<board>/dts/` |
| SoC 共享 board dtsi | `project/boards/<soc>/common/dts/` |
| 板级/共享 kernel fragment | `project/boards/<soc>/<board>/linux/config/`、`.../common/linux/config/` |
| solution kernel/Buildroot fragment | `project/solutions/<name>/kernel/config/`、`.../buildroot/` |
| solution kernel patch / source overlay | `project/solutions/<name>/kernel/patches/`、`.../kernel/prebuilt/`（按 kernel 源树相对路径覆盖） |
| U-Boot 外部 defconfig | `project/boards/<soc>/common|board>/uboot/defconfigs/` |
| U-Boot fragment | `project/boards/<soc>/common|board>/uboot/config/` |
| U-Boot 外部 DTS | `project/boards/<soc>/common|board>/uboot/dts/` |
| vendor kernel/U-Boot 公共基线 | `sysdrv/source/{kernel,uboot/u-boot}/`（只读） |

板级 DTS 按文件名自动发现并编译到板级工作区，不需要改 vendor kernel 的
`arch/arm/boot/dts/Makefile`；用法见 [device-tree-overlay.md](device-tree-overlay.md)。
fragment 在板级工作区与 defconfig 合并，不修改 vendor configs。

## 5. Patch、overlay 与打包钩子

`project/patches/`：

```text
project/patches/
├── linux/5.10.160/               # 公共 kernel patch（所有方案先应用）
├── uboot/2017.09/                # U-Boot 项目 patch（当前无 delta）
├── buildroot/<pkg>/<ver>/        # Buildroot 全局 patch（必要 uClibc 兼容 + android-tools 行为 patch 0018-0020）
└── packages/android-tools/4.2.2/ # legacy 静态 adbd 兼容 patch（行为 patch 复用 buildroot/）
```

方案专属 kernel patch 位于 `project/solutions/<name>/kernel/patches/`，方案专属 kernel
源码 overlay 位于 `project/solutions/<name>/kernel/prebuilt/`（按 kernel 源树相对路径
复制进板级工作树）；方案还可以通过 `solution.mk` 提供 kernel/Buildroot fragment、DTS
dtsi、rootfs overlay、模块加载脚本和应用引用。详见
[application-profiles.md](application-profiles.md)。

IQ/CAC/AVS 等媒体资源的最终选择由 solution 声明（UVC 显式列出 IQ/CAC，audio_rt 清空），
打包时 rootfs 脚本按 `RK_CAMERA_SENSOR_IQFILES`/`RK_CAMERA_SENSOR_CAC_BIN` 复制。

通用用户态库（alsa-lib、libdrm、libv4l 等）由 Buildroot package 提供到 staging sysroot，
`media/` 不再维护重复副本或 media patch；`media/Makefile.param` 自动使用 Buildroot
staging。详见 [media/README.md](../media/README.md) 与 [audio-notes.md](audio-notes.md)。

各 patch 是否保留、原因及已清理清单见 [project/patches/README.md](../project/patches/README.md)；
音频相关分析与后续建议见 [audio-notes.md](audio-notes.md)。

- kernel patch 应用清单：`build/work/sysdrv/kernel_patches.list`；
- U-Boot patch 应用清单：`build/work/sysdrv/uboot_patches.list`；
- 不要修改 vendor `sysdrv/source/...`；新增/提取 patch 的流程见
  [porting-new-board.md#4-驱动内核u-boot-源码修改与-patch-规则](porting-new-board.md#4-驱动内核u-boot-源码修改与-patch-规则)。

`project/rootfs/`：

- `overlays/overlay-*/`：公共静态 rootfs overlay，由 Buildroot post-build 脚本按
  `RK_POST_OVERLAY` 应用；方案 overlay 路径（如 `solutions/uvc/rootfs/overlay`）也
  通过 `RK_POST_OVERLAY` 应用，且 `build_rootfs` 在 sysdrv boardtools 完成后会对
  staged rootfs 再次应用，确保方案文件覆盖 vendor 同名文件；
- fastboot 专用 overlay 已归入 `project/solutions/fastboot/rootfs/overlay/`；
- `scripts/luckfox-buildroot-oem-pre.sh`、`luckfox-buildroot-nocsi-oem-pre.sh`：
  SBC OEM 前裁剪；
- `scripts/luckfox-userdata-pre.sh`：userdata 预处理；
- fastboot 专用的 `bootargs-extra.sh`、`mkimg-boot.sh`、`build-recovery.sh`、
  `pre-oem.sh`、共用 `post-build.sh` 位于 `solutions/fastboot/hooks/`，FIT 模板位于
  `solutions/fastboot/scripts/`；
- solution 钩子未显式声明时按 `hooks/<phase>-<boot_medium>.sh` 再
  `hooks/<phase>.sh` 自动发现；调用时使用 `env -i` 隔离环境，自动继承已导出的
  `RK_*`/`LF_*` 配置（包括 Wi-Fi 凭据，但凭据不写入 `inputs.mk`），并叠加
  `HOOK_*` 显式上下文（stage 目录、输出目录、board id、boot medium 等）及旧兼容变量；
  显式声明的 hook 文件缺失会直接使打包失败。
- `LF_WIFI_SSID`/`LF_WIFI_PSK` 从本地环境传入时不会写入 `output/.../config/*.mk`；
  `unset_board_config` 也会保留这两项，避免构建过程中丢失。
