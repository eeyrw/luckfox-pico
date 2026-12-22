# 应用方案（solution）的全栈目录划分与抽象层边界

本文记录“同一块板子跑不同应用，但应用会改变内核 patch/config、设备树、内核模块
加载集合、启动/USB gadget 行为以及用户态程序”时的目录划分建议，以及当前 SDK
各层能覆盖到哪一层。

> 状态：现状分析 + 目标结构建议；除现状说明外，下面的 `solutions/`、分层 patch
> 目录、`modules.list` 和 `load_solution` 尚未实现。
>
> 重要前提：**不把应用简单等同于“用户态程序”**。应用方案是贯穿 kernel → 设备树 →
> 模块 → 启动脚本/USB gadget 枚举 → 用户态二进制与资源的全栈纵向切片。

## 1. 为什么不能按“用户态/固件”二分

以当前 UVC 方案为例，它远不只是部署一个 `rk_mpi_uvc` 二进制：

- 内核：依赖 DWC3/UVC gadget 相关 patch（公共 DWC3 `0004`/`0005` 以及 UVC 相关
  的 `0001`），可能需要 USB gadget/configfs/UVC 功能的内核配置；
- 设备树：USB 控制器角色/外设、摄像头 CSI/ISP 等节点或参数；
- 模块：`sc3336`、`video_rkisp`、`video_rkcif`、`rga3`、`mpp_vcodec`、
  `rknpu`、`rockit` 等按顺序加载，且必须与运行内核 vermagic 一致；
- 启动与 USB 枚举：`S22luckfox-kmod`、`S50usbdevice`、`/usr/bin/usbdevice`
  占位、`luckfox-usb-gadget.sh` 的复合设备组合与 UVC/NCM/ADB configfs 配置、
  `rkuvc.ini` 等——这些直接决定主机看到的 USB 枚举结果，不是普通用户态配置；
- 用户态：`rk_mpi_uvc`、RockIVA 模型、OSD/MJPEG/H264 配置等。

`fluidsynth_rt` 方案同样横跨多层：PREEMPT_RT patch 与 fragment、音频/I2S 设备树
与驱动、`snd-soc-rv1106` 等模块、实时调度用户态程序；但它与 UVC 方案共享 DWC3 等
公共内核修复。

因此应划分成两大部分：

- **公共平台/BSP**：硬件事实、公共内核 patch、基础 DTS/config、基础 rootfs 与
  启动骨架、公共模块加载机制；
- **应用方案 solution**：某个产品形态所需的全部层差异，作为可复用、可整体选择的
  纵向切片。

## 2. 建议的目录划分

原则：**硬件事实留在 `boards/`，所有方案共享的修复留在 `common/`，某个应用方案
跨层的全部差异集中在 `solutions/<solution>/`，最终由独立 BoardConfig 组合。**

```text
project/
├── boards/rv1106/
│   ├── common/
│   │   ├── dts/                      # SoC 共享 dtsi
│   │   └── linux/config/             # SoC 公共 fragment
│   └── luckfox-pico-pro-max/
│       ├── dts/                      # 板级基础硬件 DTS（只描述硬件）
│       └── linux/config/             # 板级硬件 fragment
├── patches/linux/5.10.160/           # 集中维护内核源码 delta
│   ├── common/                       # 所有方案应用：DWC3 0004/0005 等
│   │   └── series
│   └── solutions/
│       ├── preempt_rt/               # RT 0002/0003
│       │   └── series
│       └── uvc/                      # UVC 专属 patch，如 0001
│           └── series
├── solutions/
│   ├── uvc/
│   │   ├── solution.mk               # 声明本方案组合的所有层输入
│   │   ├── kernel/config/uvc.config  # USB gadget/UVC/camera 相关 fragment
│   │   ├── dts/rv1106/*.dtsi         # 方案需要的 DTS 增量（不复制整份 DTS）
│   │   ├── modules/modules.list      # 模块白名单、顺序、参数
│   │   ├── rootfs/overlay/           # 启动链、gadget/profile、rkuvc.ini 等
│   │   └── app/                      # rk_mpi_uvc/模型/OSD 等用户态源码或引用
│   └── audio_rt/
│       ├── solution.mk
│       ├── kernel/config/rv1106-preempt-rt.config
│       ├── dts/rv1106/*.dtsi
│       ├── modules/modules.list
│       ├── rootfs/overlay/
│       └── app/
├── rootfs/overlays/                  # 只保留公共平台基础 overlay
└── app/                              # 可迁移进 solutions/<name>/app/；此目录不再承担方案职责
```

### 2.1 `solution.mk` 的职责

`solution.mk` 是这个方案的全栈清单，而不是某一个“应用包”的 Makefile。它声明：

- 追加的内核 patch 集和 kernel config fragment；
- 追加的 DTS dtsi；
- 模块清单（加载顺序、参数、是否需要特定内核版本/RT）；
- rootfs overlay（允许覆盖公共平台的 USB gadget/启动脚本）；
- 应用源码/构建入口、部署所需资源；
- 方案要求的兼容约束（例如 RT 需要重建所有 out-of-tree 模块，UVC 需要 UVC
  gadget 配置与对应 patch）。

组合入口仍使用 BoardConfig，但应用差异通过 solution 显式选择：

```bash
# BoardConfig-SPI_NAND-Buildroot-RV1106_ProMax-UVC-IPC.mk
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifi
load_solution uvc

# BoardConfig-SPI_NAND-Buildroot-RV1106_ProMax-AudioRT-IPC.mk
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifi
load_solution audio_rt
```

每个固件变体使用独立 target 文件名，从而得到不同的 `<board-id>` 输出目录；
`output/boards/<board-id>/` 必须能区分同一硬件上的不同 solution。

### 2.2 分层组合规则

1. **内核 patch**：先应用 `patches/linux/5.10.160/common/`，再按 solution 引用顺序
   应用 `patches/linux/5.10.160/solutions/<name>/`；实际顺序和 SHA-256 写入
   `kernel_patches.list`，stage fingerprint 只纳入本次选中的目录。
2. **kernel config**：板级基础 fragment → solution fragment（如 RT/UVC）。
3. **DTS**：板级基础 DTS 由 `build-dtb.sh` 组合 solution dtsi，方案只写增量，
   不复制整份板级 DTS。
4. **模块**：板级公共模块 + solution 模块清单；按清单生成/执行加载脚本，按
   `/oem/usr/ko/<uname-r>/` 隔离构建产物，并保留 vermagic 校验。公共模块 loader
   提供机制，solution 只提供清单，不再靠整份手写 `insmod_ko.sh` overlay。
5. **rootfs/启动/USB 枚举**：公共基础 overlay 先应用，solution overlay 后应用，
   允许 UVC 方案整体接管 `S50usbdevice`、`usbdevice`、`luckfox-usb-gadget.sh` 等
   枚举相关脚本，而不是把它当普通应用配置。
6. **用户态应用**：由 solution 引用或包含源码、模型、库和运行配置，纳入同一方案
   版本和部署流程。

## 3. 当前哪个抽象级别能做到

| 当前层 | 当前职责 | 对全栈方案差异的能力 |
| --- | --- | --- |
| `project/targets/BoardConfig-*.mk` | 调用 `load_board_config_model` 并做少量覆盖；文件名决定 `output/boards/<board-id>/` | **目前唯一能完整表达固件变体的层**：能组合 kernel fragment、DTS、overlay，并天然隔离输出；但需要每个变体新建 target，手动覆盖，且没有 solution 级复用 |
| `project/boards/<soc>/<board>/` | 板级硬件事实、基础 DTS、板级 fragment | 只适合硬件；不应承载 UVC/音频等方案差异 |
| `project/profiles/features.mk` | 追加 overlay、U-Boot fragment、导出部分配置开关 | **部分能**：适合作为公共 feature 组合机制，但当前不能选择 kernel patch 目录、应用 DTS、模块清单和全栈应用源码；也没有 solution 概念 |
| `project/patches/linux/5.10.160/` | 全局单目录，按文件名/`series` 全量应用 | **不能**区分公共 DWC3 patch 与仅 UVC/RT 需要的 patch；需要 common + solution 分层 |
| `project/rootfs/overlays/overlay-*/` | 静态 rootfs 覆盖，通过 `RK_POST_OVERLAY` 应用 | **只能覆盖其中一层**：UVC 方案的 USB 枚举脚本确实放这里，但它无法同时描述对应 kernel patch、DTS、模块和编译配置 |
| `project/app/<app>/` + `app.sh` | 用户态源码构建与部署 | 只是全栈方案的用户态片段，不能表达 USB 枚举、内核、DTS、模块依赖；不应作为“应用”的唯一边界 |
| `sysdrv/drv_ko/`、`sysdrv/mk/drv.mk` | 全量编译并平铺拷贝所有模块，手写 `insmod_ko.sh` | 无方案级模块清单；`/oem/usr/ko/<uname-r>/` 的版本目录支持是模块隔离基础，但尚未按 solution 打包/加载 |
| `output/boards/<board-id>/` | 板级输出隔离、stage stamp、patch manifest | 隔离机制可复用；只要每个 solution 固件变体有自己的 target/board-id，就能保留独立 boot/image 和模块 |

当前最接近可用的是：**`BoardConfig` 负责全栈组合 + 独立 `board-id` 隔离**。如果今天
必须实现，可以新建 target，手动覆盖 fragment/DTS/KERNEL_PATCH_DIR/overlay 并使用
手写 gadget/kmod 脚本；但这不是好的复用抽象。

要成为清晰的可复用方案层，需要在现有机制上补：

1. `load_solution` 作为全栈组合入口（或把现有 `load_profile_feature` 升级为
   solution 层）；
2. 多目录 kernel patch 顺序选择与 manifest/fingerprint 记录；
3. solution kernel config/DTS 的搜索与组合；
4. solution 模块清单驱动打包和 `insmod` 脚本生成；
5. solution overlay 在公共平台 overlay 之后应用，并纳入 manifest/stamp；
6. 应用源码迁移或引用到 solution 内，target/board-id 体现 solution 名称。

## 4. 两个当前方案的映射

- **公共平台/common**：DWC3 `0004`/`0005`、基础 USB/ADB/NCM 骨架、板级基础
  DTS/config、公共加载器机制。
- **`solutions/uvc/`**：UVC 专属 patch（`0001` 等）、USB gadget/UVC kernel
  fragment、相机相关 DTS 增量、相机/ISP/MPP/NPU/RGA/rockit 模块清单、USB 枚举
  全套 overlay 脚本（`S50usbdevice`、`usbdevice`、`luckfox-usb-gadget.sh` 等）、
  `rk_mpi_uvc` 及其模型/OSD 资源。
- **`solutions/audio_rt/`**：PREEMPT_RT patch `0002`/`0003` 与 RT fragment、音频
  相关 DTS/模块、实时合成器源码及配置；与 UVC 方案共享公共 DWC3 修复，但各自
  拥有独立内核/模块构建和输出目录。

这样 UVC 对 USB 枚举的大幅调整、RT 对内核调度和模块的要求，都在各自 solution
内完整可见，同时公共修复只维护一份。
