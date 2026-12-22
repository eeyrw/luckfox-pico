# 应用差异的目录划分与抽象层边界

本文记录“同一块板子跑不同应用，但应用会改变内核 patch、设备树、内核模块加载
集合或 rootfs 脚本”时的目录划分建议，以及当前 SDK 各层能覆盖到哪一层。

> 状态：现状分析 + 目标结构建议；除现状说明外，下面的 `profiles/apps/`、
> 分层 patch 目录和 `modules.list` 尚未实现。

## 1. 先区分两类“应用不同”

1. **只有用户态不同**：应用只改 `/oem/usr` 下的二进制、库和配置，不改变内核
   patch、kernel config、DTS 或 `insmod` 的模块集合。继续放 `project/app/<app>/`，
   用 `project/scripts/debug/app.sh` 独立构建/部署即可，不需要新的固件目标。
2. **固件层不同**：应用依赖不同的内核 patch/config、设备树节点、模块集合或
   启动脚本。这已经不是单个应用包，而是一个**固件变体**，必须有独立的组合入口
   和独立输出目录，否则后一次构建会覆盖前一次的内核、DTS 或模块。

当前实例正好横跨两类：

| 应用 | 内核 | 内核 patch | 模块/启动 | 设备树 |
| --- | --- | --- | --- | --- |
| `fluidsynth_rt` | PREEMPT_RT + `rv1106-preempt-rt.config` | RT 补丁 `0002`/`0003` | 音频相关驱动；`snd-soc-rv1106.ko` | I2S/ACodec 已在 Pro Max IPC dtsi 中 |
| `uvc_app_tiny` | 当前非 RT（RT 需重编全部相机/MPP 模块） | UVC/DWC3 公共修复 + 可选 UVC patch | 相机/ISP/MPP/NPU/RGA/rockit + UVC/NCM/ADB gadget | 相机 CSI/ISP 已在 Pro Max IPC dtsi 中 |

其中 DWC3 的 `0004`/`0005` 属于所有 USB 应用都需要的公共修复；RT 的
`0002`/`0003` 只属于启用 RT 的变体。

## 2. 当前各抽象层能做到什么

| 目录/层级 | 当前职责 | 对“应用差异”的能力 |
| --- | --- | --- |
| `project/targets/BoardConfig-*.mk` | 调用 `load_board_config_model` 并做少量覆盖；文件名决定 `output/boards/<board-id>/` | **能**表达完整固件变体，是现状下唯一能把 kernel fragment、DTS、overlay 组合起来并隔离输出的位置；但每个变体需要一个独立 target/board-id，不是应用级复用抽象 |
| `project/boards/<soc>/<board>/` | 板级硬件事实：基础 DTS、板级 kernel fragment、sensor IQ 等 | **只适合硬件差异**。应用专属 patch/DTS/模块不应堆到这里；否则不同应用互相污染 |
| `project/profiles/features.mk` | 可复用 feature：追加 `RK_POST_OVERLAY`、`RK_UBOOT_DEFCONFIG_FRAGMENT`、导出配置变量 | **部分能**：已能挂 rootfs overlay 和编译开关，是应用 profile 的合适落点；但目前不能选择 kernel patch 目录、应用 DTS 片段或模块清单 |
| `project/patches/linux/5.10.160/` | 一个全局 patch 目录，按文件名/`series` 全部应用 | **不能**按应用分层复用。没有 common + profile 两层，也不能只选择某个应用所需 patch |
| `project/rootfs/overlays/overlay-*/` + `RK_POST_OVERLAY` | 静态 rootfs 覆盖 | **只能覆盖用户态文件/脚本**。现在用 overlay 替换整个 `insmod_ko.sh` 是在绕过缺失的模块 profile，无法表达不同模块构建集合 |
| `project/app/<app>/` + `app.sh` | 用户态应用源码、构建、部署 | **仅用户态**；应用源码本身不携带/决定内核 patch、DTS 和模块配置 |
| `sysdrv/mk/drv.mk`、`sysdrv/drv_ko/` | 编译全部 in-tree 模块及 `rockit`/`kmpp`/`wifi`/`motor`，全部拷入 `/oem/usr/ko` | **不能**按 profile 选择模块。`luckfox-kmod-load.sh` 已支持 `/oem/usr/ko/<uname-r>/` 按内核版本查找，是 RT/non-RT 模块隔离的基础，但打包仍是平铺全量模块 |
| 板级 `insmod_ko.sh` | 手写固定模块顺序和参数 | 可工作但不随 profile 生成；不同应用需要手工维护不同脚本，容易漏模块或 vermagic 失配 |

结论：

- **今天可以做到的最小方式**：为每个固件差异建立独立
  `BoardConfig-*.mk`，在该 target 中覆盖 `RK_KERNEL_DEFCONFIG_FRAGMENT`、
  `RK_KERNEL_DTS`、追加不同的 `RK_POST_OVERLAY`，必要时导出
  `KERNEL_PATCH_DIR`；输出天然按 `<board-id>` 隔离。缺点是 patch 目录仍只有
  一份、DTS 要复制、模块加载靠手工 overlay 脚本。
- **现有抽象里最接近的是**：`targets` 负责完整组合，`profiles/features.mk` 负责
  可复用能力，`output/boards/<board-id>` 负责产物隔离，`/oem/usr/ko/<uname-r>`
  负责模块按内核版本隔离。缺的是把“应用 profile”接入 patch/DTS/模块这三层。

## 3. 建议的目标目录划分

原则：**硬件事实留在 `boards/`，公共改动留在 `common/`，应用引起的固件差异集中在
`profiles/apps/<app>/`，用户态代码仍留在 `app/`。**

```text
project/
├── boards/rv1106/
│   ├── common/
│   │   ├── dts/                      # SoC 共享 dtsi
│   │   └── linux/config/             # SoC 公共 fragment
│   └── luckfox-pico-pro-max/
│       ├── dts/                      # 板级基础 DTS（只描述硬件）
│       └── linux/config/             # 板级硬件 fragment
├── profiles/
│   ├── features.mk
│   └── apps/
│       ├── audio_rt/
│       │   ├── profile.mk            # 声明 kernel fragment/DTS/overlay/模块清单/patch feature
│       │   ├── linux/config/rv1106-preempt-rt.config
│       │   ├── dts/<soc>/<board>/*.dtsi   # 如应用确实需要额外节点
│       │   └── modules.list          # 有序模块名及参数（如 snd-soc-rv1106）
│       └── uvc_ipc/
│           ├── profile.mk
│           ├── linux/config/*.config
│           ├── dts/<soc>/<board>/*.dtsi
│           └── modules.list          # sc3336/video_rkisp/mpp_vcodec/rockit/...
├── patches/linux/5.10.160/
│   ├── common/                       # 所有变体都应用：DWC3 0004/0005 等
│   │   └── series
│   └── features/
│       ├── preempt_rt/               # RT 0002/0003
│       │   └── series
│       └── uvc/                      # 仅 UVC 变体需要的 patch（如 0001）
│           └── series
├── rootfs/overlays/                  # 用户态 overlay 仍集中放这里
└── app/
    └── uvc_app_tiny/                 # 仍只放用户态应用源码
```

组合入口保持现有 `targets` 模型，例如：

```bash
# BoardConfig-SPI_NAND-Buildroot-RV1106_ProMax-UVC-IPC.mk
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifi
load_app_profile uvc_ipc

# BoardConfig-SPI_NAND-Buildroot-RV1106_ProMax-AudioRT-IPC.mk
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc \
    config_overlay base_overlay wifi
load_app_profile audio_rt
```

每个固件变体使用不同的 target 文件名，从而得到不同的 `<board-id>` 输出目录；
后续也可以把 `--app <profile>` 纳入 board-id，但那是第二阶段，优先复用现有隔离。

### 3.1 内核 patch 分层

- `common/` 无条件先应用，按自身 `series` 排序；
- 应用 profile 通过引用的 feature 依次追加 patch 目录（如 `preempt_rt`、`uvc`）；
- 同一 patch 不能重复出现，冲突或顺序失败应直接报错；
- `kernel_patches.list` 记录实际应用顺序和 SHA-256，stage fingerprint 只纳入本次
  选中的 patch 目录，避免无关应用改动触发内核重编。

### 3.2 设备树分层

- `boards/.../dts/` 只保留板级基础硬件描述；
- profile 只提供小型 `dtsi` 增量（节点使能、引脚/外设参数），不复制整份板级 DTS；
- 构建时由 `build-dtb.sh` 将选中的 profile dtsi 与板级基础 DTS 组合后交给 dtc，
  或把板级基础拆成 `.dtsi` 后由变体 wrapper DTS 包含。

### 3.3 模块分层

- 板级 common 模块清单描述 USB/存储等基础模块；
- 应用 profile 的 `modules.list` 描述应用需要的模块、加载顺序和参数；
- `insmod` 脚本由清单生成或按清单执行，不再由 overlay 手写整张全量模块列表；
- 产物按 `/oem/usr/ko/<uname-r>/` 分目录，内核与模块必须成对构建/部署；加载前
  继续做 vermagic 校验，失败时明确报“内核与模块不匹配”；
- 模块集合可以不裁剪编译（初期仍全量编译更简单），但**加载集合和打包目录**必须
  按变体区分，并且 RT 内核必须配套重建 `rockit.ko`/`mpp_vcodec.ko` 等
  out-of-tree 模块，不能复用非 RT 预编译模块。

## 4. 选择规则

- 只改应用逻辑和用户态配置 → `project/app/<app>/` + `app.sh`，不动板级固件；
- 改 kernel patch/config、DTS、模块加载集合或启动脚本 → 新建/复用应用 profile +
  独立 BoardConfig 固件变体，不复用同一个 `<board-id>`；
- 公共内核修复（如 DWC3）放 `patches/linux/5.10.160/common/`；只有特定应用需要
  的 RT/UVC/外设 patch 放对应 feature 目录；
- 不要在 `boards/<board>` 中堆应用差异，也不要用整份手写 `insmod_ko.sh` overlay
  代替模块 profile。
