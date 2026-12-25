# 配置系统入门与速查

这一篇回答两个问题：

1. **“我想改一个配置，应该改哪个文件？”**
2. **“改完之后怎么确认真的生效了？”**

本项目采用“**分层组合**”的方式：板级硬件、存储介质、rootfs、功能开关和产品方案分别
写在可以复用的文件里，最后由一个 `BoardConfig-*.mk` 组合成具体固件。

> 第一次使用请先读 [入门指南](../getting-started/README.md)。
> 本文只讲配置系统；新增一块新板的完整步骤见
> [板级移植指南](porting-new-board.md)，编译和烧写见
> [编译与烧写](../getting-started/build-and-flash.md)，构建阶段内部细节见
> [构建流程详解](../reference/build-flow.md)。

## 0. 第一次改配置：先记住这 4 步

1. **找到当前 target**：默认是 `BoardConfig-pro-max-nand-uvc.mk`，先用
   `./build.sh --board BoardConfig-pro-max-nand-uvc.mk info` 看当前配置。
2. **判断要改哪一层**（见下一节表格）：
   - 只影响一块板/一颗芯片的硬件事实 → `project/boards/<soc>/<board>/board.mk`
   - 存储介质/默认分区 → `project/profiles/storage.mk` 或 solution 的分区表
   - 所有板通用的小功能 → `project/profiles/features.mk`
   - 某产品方案（UVC、音频、Fastboot）的内核/DTS/配置/应用 → `project/solutions/<name>/`
   - 最终固件由哪些层组合 → `project/targets/BoardConfig-*.mk`
3. **不要直接改 `sysdrv/source/` 或解压出来的 Buildroot 树**。需要改内核/U-Boot 源码
   时使用 `project/patches/` 或 solution 的 `kernel/patches/`。
4. **重新生成配置并验证**：

   ```bash
   ./build.sh --board BoardConfig-pro-max-nand-uvc.mk config
   cat output/boards/pro-max-nand-uvc/config/manifest.txt
   # 详细检查方法见 ../getting-started/inspect-build-output.md
   ```

   修改配置后，已有 stage stamp 会失效；按 `firmware` 的提示重建对应阶段后再打包。

## 1. 配置文件放在哪里

| 层级 | 文件 | 职责 | 修改影响范围 |
| --- | --- | --- | --- |
| SoC 公共 | `project/boards/<soc>/common/common.mk` | `RK_ARCH`、`RK_CHIP`、工具链、`RK_MISC` 等 | 同 SoC 所有板 |
| 板级硬件 | `project/boards/<soc>/<board>/board.mk` | DTS 文件名、CMA、sensor IQ/CAC、Wi-Fi 芯片等硬件事实 | 单块板 |
| 存储 profile | `project/profiles/storage.mk` | `emmc`/`sd_card`/`spi_nand` 的启动介质、U-Boot fragment、默认分区表 | 使用该存储 profile 的所有 target |
| rootfs/profile | `project/profiles/system.mk` | `buildroot`/`busybox` rootfs 与 `sbc` product | 使用该 rootfs/product 的所有 target |
| feature | `project/profiles/features.mk` | wifi/wifibt/bt/gt911/w_defconfig/rgb/overlay/ppp/nocsi/st7565 等可复用能力 | 选择该 feature 的 target |
| 成品组合 | `project/targets/BoardConfig-*.mk` | **唯一入口**：只组合 board/storage/rootfs/features/solution，不内联具体参数 | 单个 target |
| 应用方案 | `project/solutions/<name>/` | 全栈方案：kernel patch/config、DTS 增量、Buildroot fragment、rootfs overlay、钩子、模块加载、FIT 模板、应用源码 | 加载该 solution 的 target |
| rootfs 文件 | `project/rootfs/overlays/overlay-*/` | 公共静态 rootfs overlay（`RK_POST_OVERLAY`） | 使用该 overlay 的 target |
| 打包钩子 | `project/rootfs/scripts/*.sh` | OEM/userdata pre、board post 钩子 | 配置了对应变量的 target |
| Buildroot | `project/buildroot/` | `BR2_EXTERNAL`：defconfig、`configs/fragments/`、`package/`、`board/luckfox/`、公共 overlay | Buildroot target |
| 补丁 | `project/patches/` | 公共 linux/uboot/buildroot/packages patch；方案专属 kernel patch 放在 `project/solutions/<name>/kernel/patches/` | 对应源码构建 |

旧 `project/cfg/BoardConfig_IPC/` 包装层已删除，不要再去那里找配置。

### 1.1 加载顺序

`BoardConfig-*.mk` 通过 `load_board_config_model` 依次加载（后面的覆盖前面的）：

```text
SoC common
  → 板级 board.mk
  → storage profile（存储介质、默认分区、U-Boot fragment）
  → rootfs profile（buildroot / busybox）
  → product profile（sbc）
  → features（按 BoardConfig 中列出的顺序）
  → load_solution（一个或多个方案）
  → target 文件末尾的少量显式覆盖（尽量少）
```

示例（`BoardConfig-pro-max-nand-uvc.mk`）：

```bash
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifibt wifi st7565
load_solution uvc
```

`rv1103/common/common.mk` 复用 `rv1106/common/common.mk` 的 arch/chip token/toolchain
默认值；RV1103 板子的 `RK_CHIP` 在 SDK 中仍保持历史语义 `rv1106`。

### 1.2 生成的配置文件

每次 `./build.sh config` 或构建命令都会在 `output/boards/<board-id>/config/` 生成：

| 文件 | 内容 | 适合谁看 |
| --- | --- | --- |
| `manifest.txt` | target/source、板级组合、DTS、fragment、solution、overlay、分区表摘要 | **首选**，快速确认有没有选错 |
| `resolved.mk` | 完整有效变量快照（输入 + 派生路径） | 查某个 `RK_*`/`LF_*` 变量最终值 |
| `inputs.mk` | 稳定配置输入（BoardConfig/board/storage/rootfs/feature/solution 字段） | 了解配置来源 |
| `paths.mk` | 派生路径、分区参数、内部构建状态 | 排查输出目录或路径问题 |
| `board.mk` | 兼容聚合入口，include `inputs.mk` + `paths.mk`，供直接 `make -C sysdrv/media/app` 使用 | 直接调用 Makefile 时 |
| `linux.fragments` / `uboot.fragments` | 实际参与内核/U-Boot 配置的 fragment 路径 | 确认 fragment 是否被选中 |
| `rootfs.overlays` | 最终 rootfs overlay 列表（按应用顺序） | 确认 overlay 是否生效 |

说明：

- `inputs.mk` 与 `paths.mk` 分离，是为了避免把运行期内部路径混进用户配置输入；
- `board.mk` 只作为直接 make 的兼容入口；通过 `./build.sh` 时以生成的快照和
  board/profile/solution 源文件为准；
- stage stamp 的配置列直接散列整份 `inputs.mk` + `paths.mk`，因此**任何板级配置变化
  都会使已有 stage stamp 全部失效**；重建对应阶段即可；
- 查看最终 DTB、内核/Buildroot `.config`、`.env.txt`、rootfs staging 的命令见
  [检查最终设备树与配置](../getting-started/inspect-build-output.md)；
- `info`/`check` 等只读命令不写这些文件；`--board <path|filename>` 只影响当前调用，
  不修改 `.BoardConfig.mk`。

Buildroot 配置 fragment 的来源：profile/storage 通过 `project_add_buildroot_fragment`
追加到 `RK_BUILDROOT_FRAGMENTS`，solution 通过 `solution_add_buildroot_fragment` 追加到
`RK_SOLUTION_BUILDROOT_FRAGMENTS`。两者都会写入 `inputs.mk`，并在 `sysdrv/mk/buildroot.mk`
中合并到 defconfig 后执行 `olddefconfig`。

## 2. 当前 16 个目标组合

所有 target 文件都为 `project/targets/BoardConfig-<id>.mk`，`<id>` 即
`output/boards/<id>/` 的目录名。去掉 `BoardConfig-` 前缀和 `.mk` 后缀就是短名。

| Target（短名） | Board | Storage | Rootfs | Product | Features / Solution |
| --- | --- | --- | --- | --- | --- |
| `86panel-emmc` | rv1106/luckfox-pico-86panel | emmc | buildroot | sbc | base_overlay rgb 86panel bt gt911 wifi w_defconfig |
| `pi-emmc` | rv1106/luckfox-pico-pi | emmc | buildroot | sbc | config_overlay base_overlay bt ppp_sim7600g wifi w_defconfig |
| `ultra-emmc` | rv1106/luckfox-pico-ultra | emmc | buildroot | sbc | config_overlay base_overlay rgb wifi bt w_defconfig |
| `zero-emmc` | rv1106/luckfox-pico-zero | emmc | buildroot | sbc | config_overlay base_overlay wifi bt w_defconfig |
| `ultra-emmc-fastboot` | rv1106/luckfox-pico-ultra | emmc | busybox | sbc | solution: fastboot |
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
| `pro-max-nand-fastboot` | rv1106/luckfox-pico-pro-max | spi_nand | busybox | sbc | solution: fastboot |

当前默认 target：`BoardConfig-pro-max-nand-uvc.mk`。

## 3. 可复用 feature 与 profile

`project/profiles/features.mk` 中可选的 feature：

| feature | 作用 |
| --- | --- |
| `config_overlay` | 追加 `overlay-luckfox-config` |
| `base_overlay` | 追加 `overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow` |
| `wifi` | 设置 `RK_ENABLE_WIFI=y` |
| `wifibt` | 追加 `overlay-luckfox-wifibt-firmware` |
| `bt` | 追加 `rv1106-bt.config` kernel fragment |
| `gt911` | 追加 `rv1106-gt911-module.config` kernel fragment |
| `w_defconfig` | 选择 `RK_BUILDROOT_DEFCONFIG=luckfox_pico_w_defconfig` |
| `rgb` | 追加 RGB overlay 与 U-Boot fragment `rv1106-luckfox-rgb-reset.config` |
| `webbee` | 追加 `overlay-luckfox-buildroot-webbee` |
| `86panel` | 追加 `overlay-luckfox-buildroot-86panel` |
| `ppp_sim7600g` | 追加 PPP/sim7600g overlay 与 `luckfox_rv1106-wwan-ndis-ppp.config` |
| `nocsi` | 设置 `RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-nocsi-oem-pre.sh` |
| `st7565` | Pro Max 双 ST7565 LCD：追加 `rv1106-st7565-dual.config` 与 `overlay-luckfox-buildroot-pro-max-st7565`（关闭 fbcon/fbdev 控制台、DRM KMS 直出摄像头预览自启） |

profile 要点：

- `buildroot`：`LF_TARGET_ROOTFS=buildroot`，默认 `luckfox_pico_defconfig`；
- `busybox`：legacy，仅两个 FASTBOOT target 和 recovery tiny rootfs 使用；
- `sbc`：非 SD 卡方案设置 `RK_BUILD_APP_TO_OEM_PARTITION=y`，SD 卡自动禁用 OEM 分区；
- fastboot 产品模式不是 product profile，而是 `project/solutions/fastboot/`：包含内核
  fragment、DTS 变体、sensor IQ、meta、U-Boot defconfig、钩子、rootfs overlay、FIT 模板
  和按 `emmc`/`spi_nand` 选择的分区表；
- 分区使用 `set_partition_table` 单表定义，语法和示例见
  [板级移植指南](porting-new-board.md#35-选择或新增存储分区配置)；
- `profiles/storage.mk` 中 `sd_card_256k` 是 Mini/Plus/WebBee/ProMax 的 256K U-Boot
  SD 卡布局；产品/方案专属分区表（如 Pro Max IPC 的 30M oem / 10M userdata / 210M rootfs）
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
`arch/arm/boot/dts/Makefile`；用法和验证见 [修改设备树](device-tree.md)。
fragment 在板级工作区与 defconfig 合并，不修改 vendor configs；修改方法见
[修改内核配置](kernel-config.md) 和 [修改 Buildroot 配置](buildroot-config.md)。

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
dtsi、rootfs overlay、模块加载脚本和应用引用。详见 [应用方案 solution](solutions.md)。

IQ/CAC/AVS 等媒体资源的最终选择由 solution 声明（UVC 显式列出 IQ/CAC，audio_rt 清空），
打包时 rootfs 脚本按 `RK_CAMERA_SENSOR_IQFILES`/`RK_CAMERA_SENSOR_CAC_BIN` 复制。

通用用户态库（alsa-lib、libdrm、libv4l 等）由 Buildroot package 提供到 staging sysroot，
`media/` 不再维护重复副本或 media patch；`media/Makefile.param` 自动使用 Buildroot
staging。详见 [media/README.md](../../media/README.md) 与
[音频栈与 ALSA](../topics/audio.md)。

各 patch 是否保留、原因及已清理清单见 [project/patches/README.md](../../project/patches/README.md)；
音频相关分析与后续建议见 [音频栈与 ALSA](../topics/audio.md)。

- kernel patch 应用清单：`build/work/sysdrv/kernel_patches.list`；
- U-Boot patch 应用清单：`build/work/sysdrv/uboot_patches.list`；
- 不要修改 vendor `sysdrv/source/...`；新增/提取 patch 的流程见
  [板级移植指南](porting-new-board.md#4-驱动内核u-boot-源码修改与-patch-规则)。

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
  显式声明的 hook 文件缺失会直接使打包失败；
- `LF_WIFI_SSID`/`LF_WIFI_PSK` 从本地环境传入时不会写入 `output/.../config/*.mk`；
  `unset_board_config` 也会保留这两项，避免构建过程中丢失。

下一步：需要改内核配置看 [修改内核配置](kernel-config.md)，改设备树看
[修改设备树](device-tree.md)，新增一块板看 [板级移植指南](porting-new-board.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
