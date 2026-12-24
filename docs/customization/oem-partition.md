# `oem` 分区与 `/oem` 目录说明

> **读前提示**：如果你疑惑“为什么 `/oem` 里有驱动和媒体库”“应用和 IQ 文件为什么不在
> `/` 里”，看这篇即可。它不涉及编译步骤；分区表见 [配置系统入门](configuration.md)。

记录当前 SDK 中反复出现的 `oem` 概念：它是什么、实际装了什么、为什么存在，以及
当前保留的决定。

## 1. 名称含义

这里的 **OEM 不是硬件厂商身份、授权或校准数据概念**，而是 Rockchip SDK 沿用的
“应用/扩展文件层”命名。基础系统放在 `rootfs`，可替换的驱动、媒体库、算法数据、
应用和样例放在 `oem`，板端路径为 `/oem`。

## 2. 控制变量与打包流程

| 变量/路径 | 作用 |
| --- | --- |
| `RK_BUILD_APP_TO_OEM_PARTITION` | `y`：生成独立 `oem.img` 分区并挂载 `/oem`；`n`/未设置：不生成 `oem.img`，把 `stage/oem/` 合并进 rootfs 的 `/oem` 子目录 |
| `RK_PROJECT_PACKAGE_OEM_DIR` | OEM staging：`output/boards/<board-id>/stage/oem/` |
| `RK_PRE_BUILD_OEM_SCRIPT` | 生成 OEM 镜像前的裁剪钩子；SBC 使用 `luckfox-buildroot-oem-pre.sh` 删除未使用的媒体库、VQE 等（solution 也可用 `hooks/pre-oem.sh` 约定） |
| `RK_PROJECT_PACKAGE_ROOTFS_DIR` | rootfs staging：`output/boards/<board-id>/stage/rootfs/` |
| `project/scripts/lib/rootfs.sh` `__PACKAGE_RESOURCES` | 把 `kernel_drv_ko`、media `bin/lib/share/usr`、sensor IQ/CAC 等安装到 `stage/oem/` |
| `project/scripts/lib/package.sh` / `mkimg.sh` | 根据 `RK_BUILD_APP_TO_OEM_PARTITION` 生成 `oem.img` 或把 `stage/oem/` 合并到 `rootfs/oem/` |

当前 `system.mk` 中：

- `sbc` profile 的非 SD 卡方案（EMMC / SPI NAND）设置
  `RK_BUILD_APP_TO_OEM_PARTITION=y`；
- SD 卡方案 `unset RK_BUILD_APP_TO_OEM_PARTITION`（无独立 `oem.img`，合并到
  rootfs `/oem`）；
- `fastboot` solution 设置 `RK_BUILD_APP_TO_OEM_PARTITION=n`。

## 3. `/oem` 当前实际装的内容

`stage/oem/` 中主要有：

```text
usr/ko/                 # 内核模块、insmod_ko.sh、Wi-Fi 固件/脚本
usr/lib/                # RKAIQ/MPP/Rockit/RockIVA/RGA 等媒体与算法库
usr/bin/                # rkaiq_3A_server、MPI 测试/样例工具等
usr/share/iqfiles/      # 摄像头 IQ 标定文件
usr/share/vqefiles/     # 音频/图像算法配置与模型
usr/share/avs_calib/    # AVS 标定数据
usr/share/rockiva/      # 人脸检测等模型
```

当前 UVC solution 在 `firmware` 阶段通过 `solutions/uvc/hooks/pre-oem.sh` 把
`rk_mpi_uvc`、`rkuvc.ini`、`uvc_mpi_cfg.conf` 和 RockIVA 模型安装到
`/oem/usr/{bin,share}`，并由 `/etc/init.d/S99uvc` 开机自启；其他应用仍可由
`project/scripts/debug/app.sh` 部署到 `/oem/usr/{bin,lib,share,etc}`。
其他引用：

- `project/buildroot/board/luckfox/rootfs-overlay/etc/profile.d/RkEnv.sh`：
  `HOME=/oem`
- rootfs 中 `/etc/iqfiles -> ../oem/usr/share/iqfiles`
- UVC/AudioRT solution 的 `luckfox-kmod-load.sh` 默认从
  `/oem/usr/ko`（及 `/oem/usr/ko/<uname-r>/` 若存在）加载模块
- `update-rootfs.sh --oem-only` 单独同步 `stage/oem/ -> /oem/`

## 4. Pro Max SPI NAND 实测数据（2026-12-23，UVC solution 构建）

当前 `uvc`/`audio_rt` solution 声明的分区表（`solution_set_partition_table`）：

```text
env       256K
idblock   256K @ 256K
uboot     512K
boot      4M
oem       30M   ubifs -> /oem       (/dev/mtd4, ubi4:0)
userdata  10M   ubifs -> /userdata  (/dev/mtd5, ubi5:0)
rootfs    210M  ubifs -> /          (/dev/mtd6, ubi0:0)
```

主机 staging 大小：

```text
stage/oem  约 28M
  usr/ko     13M
  usr/lib     9M
  usr/bin     5M   （94 个文件，含测试/样例工具）
  usr/share 1.5M

stage/rootfs 约 59M
```

板端 `df`（当前非 RT `5.10.160 #10`）：

```text
/dev/ubi4_0 (/oem)       20.2M 可用, 已用 17.6M, 剩 2.5M (87%)
ubi0:rootfs (/)         181.3M 可用, 已用 132.7M, 剩 48.6M (73%)
/dev/ubi5_0 (/userdata)
```

结论：`/oem` 空间比较紧（约 87%），但当前构建仍可容纳驱动、媒体库和测试工具。

## 5. 是否有必要保留

### 不是架构硬需求

Buildroot/Linux 可以只用一个 rootfs：SD 卡和 fastboot 方案已经使用
`RK_BUILD_APP_TO_OEM_PARTITION=n/unset`，没有独立 `oem.img`，`/oem` 只是 rootfs
里的目录。删除独立分区在技术上可行。

### 当前保留的理由

- `/oem` 路径被 solution 脚本、模块加载、IQ/模型路径、`app.sh`、文档和 vendor
  样例大量引用，直接删除或改名会牵动很大范围；
- 独立 30M `oem` 分区支持只更新模块/媒体库/应用/IQ 而不重写 210M rootfs，
  与“只更新内核 + 匹配 `/oem` 模块”的调试流程配合方便；
- `update-rootfs.sh --oem-only` 依赖独立挂载的 `/oem` 做快速文件级同步；
- 当前没有 Rockchip recovery/A-B OTA 流程，独立分区收益主要是开发调试便利，
  不是生产启动必需品。

### 决定

**本次不删除 OEM 分区，也不改 `/oem` 路径**，只在此记录现状和边界。

后续如要简化，建议按以下顺序评估，而不是直接删 `/oem`：

1. 先保留 `/oem` 路径，把 Pro Max SPI NAND 改为
   `RK_BUILD_APP_TO_OEM_PARTITION=n`，移除分区表中的 `oem` 并把空间并入 rootfs，
   同时调整 `update-rootfs.sh` 对 rootfs 内 `/oem` 目录的同步逻辑；
2. 再评估把 `/oem/usr/*` 迁移到 `/usr`，同步修改 IQ/模型/库路径、模块加载器、
   overlay 和全部文档；
3. 在此之前可以独立清理 `stage/oem/usr/bin` 里未使用的测试/样例程序以缓解 `/oem`
   空间紧张，不影响 OEM 分区机制。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
