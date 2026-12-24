# 应用方案（solution）与 BoardConfig 组合

> **读前提示**：如果你还没理解“配置分层”，先看 [配置系统入门](configuration.md)。
> 一句话理解 solution：**它是围绕一个产品的纵向切片**，把内核 patch/配置、DTS、模块加载、
> rootfs overlay、打包钩子和应用源码放在同一个目录管理；`BoardConfig-*.mk` 只负责选择它。

`project/solutions/<name>/` 是按产品形态划分的全栈方案目录，BoardConfig 负责把
硬件平台和方案组合成最终固件变体。方案不是单一“用户态应用包”，而是从内核 patch、
配置、设备树、模块加载到启动/USB 枚举和用户态应用打包的完整纵向切片。当前 `uvc`
方案会在 `firmware` 阶段编译 `rk_mpi_uvc` 到 `/oem/usr`，并通过 `S99uvc` 开机自启。

## 1. 目录结构

```text
project/
├── targets/
│   ├── BoardConfig-pro-max-nand-uvc.mk
│   │   # 默认 UVC 方案（非 RT），load_solution uvc
│   └── BoardConfig-pro-max-nand-audio-rt.mk
│       # RT 音频方案，load_solution audio_rt
├── boards/rv1106/...                 # 硬件事实、基础 DTS、板级 fragment
├── patches/linux/5.10.160/           # 所有方案共用的 kernel patch（DWC3 0004/0005）
├── solutions/
│   ├── uvc/
│   │   ├── solution.mk
│   │   ├── kernel/patches/           # UVC 专属 patch（0001）
│   │   ├── hooks/pre-oem.sh          # 编译 rk_mpi_uvc->/oem/usr、rk_webrtc->rootfs
│   │   ├── modules/insmod_ko.sh      # 相机/ISP/MPP/NPU/RGA/rockit 加载顺序
│   │   ├── rootfs/overlay/           # S22/S50/S99uvc/S99webrtc、gadget 脚本
│   │   └── app/                      # rk_mpi_uvc 源码与 rk_webrtc Go 前端
│   ├── audio_rt/
│   │   ├── solution.mk
│   │   ├── kernel/patches/           # RT 0002/0003
│   │   ├── kernel/config/            # rv1106-preempt-rt.config
│   │   ├── buildroot/libglib2.config # fluidsynth_rt 的 GLib 依赖
│   │   ├── modules/insmod_ko.sh      # 音频方案模块加载
│   │   ├── rootfs/overlay/           # S22 kmod 启动脚本
│   │   └── app/                      # fluidsynth_rt 源码
│   └── fastboot/
│       ├── solution.mk               # Thunder Boot 全栈配置
│       ├── kernel/config/            # TB/recovery/smart-door/rndis/nand fragments
│       ├── kernel/patches/           # drivers/Makefile 内置驱动 Kbuild 条目
│       ├── kernel/prebuilt/          # 内置 rockit-ko/kmpp 预置 .S 源码（kernel source overlay）
│       ├── rootfs/overlay/           # busybox fastboot fstab/inittab/rz/sz
│       ├── hooks/                    # bootargs/mkimg-boot/build-recovery/pre-oem/post-build 钩子
│       └── scripts/                  # *-boot-tb*.its FIT 模板
├── rootfs/overlays/                  # 公共 platform overlay
├── profiles/                         # storage/system/features 组合项
└── app/                              # 公共 Makefile.param、archive 与调研应用
```

`project/solutions/<name>/solution.mk` 在 `load_solution <name>` 时被 source，可调用：

| helper | 作用 |
| --- | --- |
| `solution_add_kernel_fragment <rel>` | 追加本方案 kernel config fragment |
| `solution_add_kernel_source_overlay <rel>` | 追加本方案 kernel source overlay 目录（按 kernel 树相对路径复制进板级源码工作树，用于预置内置驱动等） |
| `solution_add_kernel_patch_dir <rel>` | 追加本方案 kernel patch 目录（公共 patch 之后应用） |
| `solution_add_dts_fragment <rel>` | 追加本方案 DTS dtsi 增量（由 `build-dtb.sh` 合并） |
| `solution_add_buildroot_fragment <rel>` | 追加本方案 Buildroot config fragment（defconfig 后合并） |
| `solution_add_rootfs_overlay <rel>` | 追加本方案 rootfs overlay（公共 overlay 之后） |
| `solution_set_module_loader <rel>` | 指定安装到 `/oem/usr/ko/insmod_ko.sh` 的模块加载脚本 |
| `solution_set_partition_table <fs-order> <entries...>` | 声明本方案的产品分区表，覆盖 storage profile 默认布局 |
| `solution_set_hook <phase> <rel>` | 指定本方案的钩子；支持 `pre-oem`/`post-build`/`pre-userdata`/`bootargs-extra`/`mkimg-boot`/`build-recovery`，未显式声明时核心按 `hooks/<phase>-<medium>.sh`、`hooks/<phase>.sh` 自动发现 |
| `solution_add_app <rel>` | 记录本方案使用的应用源码目录 |

路径参数相对 solution 目录；导出的 `RK_SOLUTION_*` 变量使用相对 `project/` 的路径，
并写入 `output/boards/<board-id>/config/board.mk` 与 `manifest.txt`。

除 helper 外，`solution.mk` 还可声明一个通用能力字段：

- `RK_SOLUTION_KERNEL_OUTPUT_DIR=<subdir>`：把内核构建的 ramdisk/FIT 输入输出到
  `build/out/<subdir>`（fastboot 使用 `fastboot`）。

`RK_ENABLE_FASTBOOT` 仍作为 fastboot solution 对外导出给应用侧（如 UVC 应用编译宏），
通用 `build.sh` / `rootfs.sh` / `package.sh` 不再按该标志分支。

## 2. 当前方案

`uvc/solution.mk`：

```bash
solution_add_kernel_patch_dir "kernel/patches"
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_add_app "app"
solution_set_partition_table "rootfs oem userdata" \
    env:256K:raw idblock:256K@256K:raw uboot:512K:raw boot:4M:fit \
    oem:30M:ubifs:/oem userdata:10M:ubifs:/userdata rootfs:210M:ubifs:IGNORE
```

- 默认 `BoardConfig-pro-max-nand-uvc.mk` 调用 `load_solution uvc`，生成非 RT 内核上的 UVC +
  CDC-NCM + ADB 方案；
- USB 枚举策略、configfs 脚本、相机/ISP 模块加载和 UVC 专属 patch 都归该方案；
- 公共 patch `patches/linux/5.10.160/0004/0005` 仍对所有方案生效。

`audio_rt/solution.mk`：

```bash
solution_add_kernel_patch_dir "kernel/patches"
solution_add_kernel_fragment "kernel/config/rv1106-preempt-rt.config"
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_add_app "app"
solution_add_buildroot_fragment "buildroot/libglib2.config"
solution_set_partition_table "rootfs oem userdata" \
    env:256K:raw idblock:256K@256K:raw uboot:512K:raw boot:4M:fit \
    oem:30M:ubifs:/oem userdata:10M:ubifs:/userdata rootfs:210M:ubifs:IGNORE
```

- 使用独立目标
  `BoardConfig-pro-max-nand-audio-rt.mk`；
- 与 UVC 方案共享公共 DWC3 patch，但保留自己的 RT patch、config、模块加载、
  Buildroot fragment 和输出目录 `output/boards/pro-max-nand-audio-rt/`；
- 不打包摄像头 IQ/CAC 资源。

`fastboot/solution.mk`：

- 两个 Thunder Boot / Fastboot 目标
  `BoardConfig-ultra-emmc-fastboot.mk`、`BoardConfig-pro-max-nand-fastboot.mk`
  都使用 `load_board_config_model ... busybox sbc` + `load_solution fastboot`；
- solution 管快启 kernel/U-Boot defconfig 与 fragments、DTS 后缀选择、MCU/meta、
  分区表、rootfs overlay、pre-OEM/post-build 钩子及 `*-boot-tb*.its` 模板；
- `profiles/system.mk` 只保留通用 `sbc` product，不再承载 fastboot 特定配置。

## 3. 构建组合流程

1. **BoardConfig**：`load_board_config_model` 加载 SoC/board/storage/rootfs/features，
   然后 `load_solution <name>` 追加方案输入。普通 target 全部使用 profile/feature/
   solution 组合，不再在 BoardConfig 中内联分区表、fragment 或 overlay 列表。
2. **Kernel patch / overlay**：`sync-patched-source.sh` 先应用公共
   `project/patches/linux/5.10.160/`，再按 `load_solution` 顺序应用各方案的
   `kernel/patches/`，最后把 solution 的 `kernel/` source overlay 目录复制进板级
   kernel 工作树（只改板级工作树，不触碰 vendor 基线）；实际顺序与 SHA-256 写入
   `kernel_patches.list`。
3. **Kernel config**：板级 fragment 与 solution fragment 统一经由
   `resolve_board_config_file` 解析并合并。
4. **DTS**：板级基础 DTS 由 `build-dtb.sh` 组合 `RK_SOLUTION_DTS_FRAGMENTS`；
   方案只写增量 dtsi，不复制整份板级 DTS。
5. **Buildroot**：基础 defconfig 之后由 `merge-buildroot-fragments.sh` 先合并
   `RK_BUILDROOT_FRAGMENTS`（storage/rootfs 通用包）再合并 solution fragment，执行
   `olddefconfig`。基础 `luckfox_pico_defconfig` /
   `luckfox_pico_w_defconfig` 不再包含 Python；需要 Python 的方案在
   `solutions/<name>/buildroot/` 下放 fragment 并调用
   `solution_add_buildroot_fragment`。
6. **Rootfs overlay**：Buildroot post-build 先应用公共与 solution overlay；
   `build_rootfs` 在 sysdrv boardtools 完成后对 staged rootfs 再应用一次，确保方案
   overlay 覆盖 vendor 文件（例如 UVC 的 `S50usbdevice`）。
7. **模块**：`__PACKAGE_RESOURCES` 将 sysdrv 构建的 `kernel_drv_ko` 放入
   `/oem/usr/ko`，再用 `RK_SOLUTION_MODULE_LOADER` 覆盖 `insmod_ko.sh`。内核与模块
   必须使用同一方案/内核配置构建。
8. **输出隔离与重编检测**：每个固件方案使用独立 BoardConfig/board-id；stage
   fingerprint 纳入所选 solution 的 `kernel/`、`rootfs/`、`modules/`、`buildroot/`
   目录，stage 配置指纹按阶段纳入对应的 `RK_SOLUTION_*` 变量（如 kernel patch/overlay
   只影响 kernel/driver，rootfs overlay/buildroot fragment 只影响 rootfs）。
9. **Solution 专属资源**：UVC 显式选择摄像头 IQ/CAC；audio_rt 清空 IQ/CAC，避免
   音频固件打包无关摄像头资源。需要裁剪 media/示例工具时可在 solution 内提供
   `pre-oem` 钩子。

## 4. 当前边界

- 一个固件变体只能安装一个 solution 模块加载脚本；多个 solution 同时设置会在
  `solution_set_module_loader` 报错；
- UVC/AudioRT 应用源码已迁入 `solutions/<name>/app/` 并由 `solution_add_app "app"`
  记录；`project/app/` 仅保留公共 `Makefile.param`、archive 和调研应用；
- fastboot 的 FIT 模板、prebuilt 内置驱动、kernel patch/config、hooks 均在
  `solutions/fastboot/` 下；通用 build/rootfs/mkimg/package 脚本不包含 fastboot 固定路径，
  通用 recovery 资源仍在 `project/scripts/`；
- 方案可以覆盖公共 rootfs overlay 的文件，但应避免无必要地复制公共初始化脚本；
- 修改公共 kernel patch、solution patch、fragment、DTS 或模块加载脚本后，按
  [编译与烧写](../getting-started/build-and-flash.md) 与 [在线调试与更新](../getting-started/debug-update.md)
  重新构建对应 BoardConfig。


## 5. 构建流程环境变量的边界思考

当前 `solution.mk` 既可以调用 helper 也可以直接 `export RK_*`。这些变量本质上是
历史脚本流程的传递通道，不代表 solution 的全部语义，需要区分：

1. **构建输入/产物描述**（适合留在 solution 接口中）：kernel patch/config/DTS
   fragment、Buildroot fragment、rootfs overlay、分区表、模块加载脚本、应用目录。
2. **模式开关**（如 `RK_ENABLE_FASTBOOT`、`RK_ENABLE_RNDIS`、`RK_TINY_META`）：
   fastboot 专属的 bootargs、boot FIT、recovery FIT 和 post-build 行为已迁入
   `solutions/fastboot/hooks/`；通用 build/rootfs/package 脚本不再读取
   `RK_ENABLE_FASTBOOT` 做产品分支，`RK_ENABLE_FASTBOOT` 仅保留给应用侧编译特性；
   `LF_ENABLE_SPI_NAND_FAST_BOOT` 已删除，`RK_ENABLE_RAMDISK_PARTITION` 作为通用
   ramdisk 启动能力保留。
3. **钩子路径变量**（`RK_PRE_BUILD_OEM_SCRIPT`、`RK_POST_BUILD_SCRIPT`、
   `RK_POST_OVERLAY`）：已由 solution helper 接管并改为项目相对路径；solution
   钩子支持 `hooks/<phase>.sh` 约定自动发现，核心以 `HOOK_*` 最小上下文调用，
   旧变量仅作为兼容/需要覆盖 profile 默认钩子时的显式入口。
4. **工具参数**（`RK_META_PARAM`、`RK_META_SIZE`、`RK_UBOOT_RKBIN_MCU_CFG`）：
   只服务 meta/MCU 能力，由对应通用阶段读取，fastboot solution 集中声明；`meta`
   构建由分区/RK_META_SIZE 触发，MCU overlay 由 RK_UBOOT_RKBIN_MCU_CFG 触发。

结论：solution 化解决的是“配置/资源归谁所有”，不等于所有历史 shell 变量都要继续
暴增；下一步应收缩通用构建脚本的模式分支和路径变量，而不是把更多变量塞进
BoardConfig。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
