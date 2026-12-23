# 应用方案（solution）目录与 BoardConfig 组合

`project/solutions/<name>/` 是按产品形态划分的全栈方案目录，BoardConfig 负责把
硬件平台和方案组合成最终固件变体。方案不是“用户态应用包”，而是从内核 patch、配置、
设备树、模块加载到启动/USB 枚举和用户态源码引用的完整纵向切片。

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
│   │   ├── modules/insmod_ko.sh      # 相机/ISP/MPP/NPU/RGA/rockit 加载顺序
│   │   └── rootfs/overlay/           # S22/S50/S99、gadget 脚本、usbdevice stub
│   └── audio_rt/
│       ├── solution.mk
│       ├── kernel/patches/           # RT 0002/0003
│       ├── kernel/config/            # rv1106-preempt-rt.config
│       ├── modules/insmod_ko.sh      # 音频方案模块加载
│       └── rootfs/overlay/           # S22 kmod 启动脚本
├── rootfs/overlays/                  # 公共 platform overlay
├── profiles/                         # storage/system/features 组合项
└── app/                              # 应用源码；solution.mk 通过 solution_add_app 引用
```

`project/solutions/<name>/solution.mk` 在 `load_solution <name>` 时被 source，可调用：

| helper | 作用 |
| --- | --- |
| `solution_add_kernel_fragment <rel>` | 追加本方案 kernel config fragment |
| `solution_add_kernel_patch_dir <rel>` | 追加本方案 kernel patch 目录（公共 patch 之后应用） |
| `solution_add_dts_fragment <rel>` | 追加本方案 DTS dtsi 增量（由 `build-dtb.sh` 合并） |
| `solution_add_buildroot_fragment <rel>` | 追加本方案 Buildroot config fragment（defconfig 后合并） |
| `solution_add_rootfs_overlay <rel>` | 追加本方案 rootfs overlay（公共 overlay 之后） |
| `solution_set_module_loader <rel>` | 指定安装到 `/oem/usr/ko/insmod_ko.sh` 的模块加载脚本 |
| `solution_set_partition_table <fs-order> <entries...>` | 声明本方案的产品分区表，覆盖 storage profile 默认布局 |
| `solution_add_app <rel>` | 记录本方案使用的应用源码目录 |

路径参数相对 solution 目录；导出的 `RK_SOLUTION_*` 变量使用相对 `project/` 的路径，
并写入 `output/boards/<board-id>/config/board.mk` 与 `manifest.txt`。

## 2. 当前两个方案

`uvc/solution.mk`：

```bash
solution_add_kernel_patch_dir "kernel/patches"
solution_add_rootfs_overlay "rootfs/overlay"
solution_set_module_loader "modules/insmod_ko.sh"
solution_add_app "app/uvc_app_tiny"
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
solution_add_app "app/fluidsynth_rt"
solution_set_partition_table "rootfs oem userdata" \
    env:256K:raw idblock:256K@256K:raw uboot:512K:raw boot:4M:fit \
    oem:30M:ubifs:/oem userdata:10M:ubifs:/userdata rootfs:210M:ubifs:IGNORE
```

- 使用独立目标
  `BoardConfig-pro-max-nand-audio-rt.mk`；
- 与 UVC 方案共享公共 DWC3 patch，但保留自己的 RT patch、config、模块加载和输出
  目录 `output/boards/pro-max-nand-audio-rt/`。

## 3. 构建组合流程

1. **BoardConfig**：`load_board_config_model` 加载 SoC/board/storage/rootfs/features，
   然后 `load_solution <name>` 追加方案输入。普通 target 全部使用 profile/feature/
   solution 组合，不再在 BoardConfig 中内联分区表、fragment 或 overlay 列表。
2. **Kernel patch**：`sync-patched-source.sh` 先应用公共
   `project/patches/linux/5.10.160/`，再按 `load_solution` 顺序应用各方案的
   `kernel/patches/`；实际顺序与 SHA-256 写入 `kernel_patches.list`。
3. **Kernel config**：板级 fragment 与 solution fragment 统一经由
   `resolve_board_config_file` 解析并合并。
4. **DTS**：板级基础 DTS 由 `build-dtb.sh` 组合 `RK_SOLUTION_DTS_FRAGMENTS`；
   方案只写增量 dtsi，不复制整份板级 DTS。
5. **Buildroot**：基础 defconfig 之后由 `merge-buildroot-fragments.sh` 合并 solution
   fragment，再执行 `olddefconfig`。基础 `luckfox_pico_defconfig` /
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
   目录，board.mk 纳入 `RK_SOLUTION_*` 变量。

## 4. 当前边界

- 一个固件变体只能安装一个 solution 模块加载脚本；多个 solution 同时设置会在
  `solution_set_module_loader` 报错；
- 应用源码当前仍放在 `project/app/*`，由 `solution_add_app` 引用并在 manifest 中
  声明，尚未物理迁移进 `solutions/<name>/app/`；
- 方案可以覆盖公共 rootfs overlay 的文件，但应避免无必要地复制公共初始化脚本；
- 修改公共 kernel patch、solution patch、fragment、DTS 或模块加载脚本后，按
  [build-and-flash.md](build-and-flash.md) 与 [debug-update.md](debug-update.md)
  重新构建对应 BoardConfig。
