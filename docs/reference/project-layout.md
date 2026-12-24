# `project/` 目录说明

> **读前提示**：这是目录结构参考，第一次使用建议先看 [入门指南](../getting-started/README.md)。
> 换到本项目时最常混淆的是：`project/` 放项目配置/脚本/方案，`sysdrv/` 放底层内核/U-Boot/驱动，
> `media/` 放 Rockchip 媒体库，`output/` 放构建结果。

`project/` 是 SDK 的入口、板级配置和打包脚本中心。根目录 `build.sh`、`rkflash.sh`
指向这里。各阶段输入/输出和输出目录见 [构建流程详解](build-flow.md)，配置文件层级见
[配置系统入门](../customization/configuration.md)，应用见
[应用开发与部署](../customization/applications.md)，应用差异的目录划分建议见
[应用方案（solution）](../customization/solutions.md)。

## 1. 目录总览

```text
project/
├── build.sh                    # 顶层构建入口（根目录 build.sh 指向它）
├── rkflash.sh                  # 烧写脚本（根目录 rkflash.sh 指向它）
├── targets/                    # 16 个 BoardConfig 成品组合（唯一入口）
├── profiles/                   # storage/system/features 可复用配置表
├── solutions/                  # 全栈应用方案（kernel patch/config、DTS、构建配置、模块、overlay、钩子、应用源码）
├── boards/                     # SoC/board 硬件事实、DTS、fragment、U-Boot 配置
├── rootfs/                     # 公共 rootfs overlays 与 pre/post 打包钩子
├── patches/                    # 公共 linux/uboot/buildroot/packages patch 仓库
├── buildroot/                  # BR2_EXTERNAL（defconfig、公共 overlay、post-build）
├── cfg-all-items-introduction.txt  # 当前 BoardConfig/solution 配置项速查（兼容旧文件名）
├── mk/                         # 子 Makefile 共享的配置加载与公共定义
├── scripts/                    # 构建库、模板、打包工具与静态资源
├── make_meta/                  # meta 分区工具与 sensor IQ/初始化数据
└── app/                        # 公共 Makefile.param、rve_demo/rk_smart_door 等独立应用与 archive（正式方案应用在 solutions/<name>/app）
```

> 构建产物统一在根目录 `output/boards/<board-id>/`，不写入 `project/`。

## 2. 顶层入口：`project/build.sh`

1. 解析 `--board <path|filename>`、`lunch`、`info`、`check`、`all` 等命令；
2. source 目标 BoardConfig 并加载分层配置；
3. 计算板级输出路径（`RK_OUTPUT_ROOT` 等），维护 `output/{out,image,config,current}`
   兼容符号链接；
4. 调用 `project/scripts/lib/*.sh` 执行构建/打包；
5. 生成 `output/boards/<board-id>/config/{inputs,paths}.mk`，并写兼容聚合入口
   `board.mk` 供子 Makefile 加载。

```bash
./build.sh lunch
./build.sh info
./build.sh all
./build.sh --board BoardConfig-pro-max-nand-uvc.mk kernel
```

`--board` 只影响本次调用，不修改 `.BoardConfig.mk`。

## 3. `project/scripts/lib/`

| 文件 | 主要内容 |
| --- | --- |
| `common.sh` | 配置清理、日志、stage stamp、输出路径、`inputs.mk`/`paths.mk`/`board.mk` 生成 |
| `board.sh` | `lunch`、`usage`、`info`、依赖检查、`kernelconfig`/`buildrootconfig` |
| `hooks.sh` | solution/board hook 查找与最小上下文执行（`run_hook_script`/`run_solution_hook`） |
| `partitions.sh` | 分区表解析、bootargs、`__PREPARE_BOARD_CFG` |
| `rootfs.sh` | rootfs/oem/userdata 资源组装与 staging |
| `mkimg.sh` | 分区镜像生成（`build_mkimg`）与 solution boot 镜像 hook 调用 |
| `package.sh` | `update.img`、OTA、SD/tftp 更新包、factory 解包/打包 |
| `stages/bootloader.sh` | U-Boot、MCU/rkbin overlay 与 env 镜像阶段 |
| `stages/kernel.sh` | kernel、modules/driver、recovery 阶段 |
| `stages/rootfs.sh` | rootfs staging 与 overlay 再应用 |
| `stages/payload.sh` | media 与 meta 载荷阶段 |
| `stages/release.sh` | `sysdrv`/`all` 组合、`clean`、`save`、`allsave` |
| `build.sh` | 宿主机工具清单与同步辅助（`sync_pc_scripts`/`ensure_pc_tools`/`build_tool`） |

关键约定：

- 输出按 target 隔离在 `output/boards/<board-id>/{config,build,stage,image}`；
- `info`/`check` 等只读命令不写生成的 config 文件、`.env.txt`、启动脚本或输出目录；
- 各阶段成功后写 stage stamp（板级配置快照摘要 + 阶段输入文件摘要），`firmware` 打包前
  逐阶段校验 `uboot/kernel/driver/rootfs/media`（启用 recovery 时加 `recovery`），
  详见 [构建流程详解](build-flow.md#6-stage-stamp-机制)；
- `clean <stage>` 会同步删除对应 stamp，避免清理后继续通过校验；
- `clean all` 会删除 `.BoardConfig.mk` 与整个 `output/`，是重置操作；
- 完整审计结果、系统性问题重构和已知限制见
  [编译系统审计与修复记录](../history/build-system-audit.md)。

## 4. `project/scripts/{templates,debug}` 与静态资源

`templates/` 存放生成到 rootfs/recovery 的静态脚本骨架：`S20linkmount_*`、
`enable_coredump.sh`、`coredump2sdcard.sh`、`ota_update_*`、`erase_misc_*`、
`S99lunch_recovery.sh`。

`scripts/` 其他文件：

| 文件 | 说明 |
| --- | --- |
| `mk-fitimage.sh`、`compress_tool`、`mk-tftp_sd_update.sh` | FIT/压缩/更新描述打包工具（含 SPI NAND fastboot） |
| `debug/app.sh` | 单应用构建/部署/运行（[应用开发与部署](../customization/applications.md)） |
| `debug/update-kernel.sh`、`update-rootfs.sh`、`enter-loader.sh` | 在线更新与进入 Loader（[在线调试与更新](../getting-started/debug-update.md)） |
| `sync-patched-source.sh` | 从干净 vendor 基线创建板级源码工作树，按 common + solution 顺序应用 patch，并应用 solution kernel source overlay |
| `merge-buildroot-fragments.sh` | 将 solution 的 Buildroot config fragment 合并到 defconfig 生成的 `.config` |
| `build-dtb.sh` | 外部板级 DTS 组合 solution DTS 增量 -> 板级工作区 dtb |
| `RkLunch-recovery.sh`、`boot4recovery.its` | 通用 recovery 启动资源；fastboot `*-boot-tb*.its` 位于 `solutions/fastboot/scripts/` |
| `blank-misc.img`、`recovery-misc.img` | misc 分区辅助镜像 |
| `build-depend-tools.txt` | 宿主机依赖清单（`./build.sh check`） |

## 5. `project/mk/`

- `board_config.mk`：各子 Makefile 统一加载 `output/config/board.mk`（内部 include
  `inputs.mk`/`paths.mk`）；缺失且未设置 `RK_CHIP` 时直接报错，并把交叉工具链加入 `PATH`。
- `common.mk`：统一颜色变量、`RK_JOBS` 默认值（`CPU 数 - 1`，可由环境变量覆盖）、
  `RK_MAKE_JOBS_FLAG`（已有 GNU Make jobserver 时为空，独立 `make` 时兜底
  `-j$(RK_JOBS)`），以及 `PROJECT_SUPPORTED_CHIPS`/`PROJECT_SUPPORTED_BOOT_MEDIA` 共享
  白名单。
- `versions.mk`：单一版本清单（`PROJECT_KERNEL_VERSION`、`PROJECT_UBOOT_VERSION`、
  `BUILDROOT_VERSION`），既可被 bash `source` 也可被 Make `include`。
- `toolchain.mk`：交叉工具链前缀到 libc/ARCH/CFLAGS 的单一映射表；sysdrv、media、app
  三个 `Makefile.param` 只设置 `TOOLCHAIN_PREFIX` 并读取映射结果。
- `macros.mk`：sysdrv/media/app 共用的拷贝、release prebuilt 检查、strip 等 Make
  宏，避免三份重复实现漂移；各子系统仍保留原有宏名作为薄包装。

## 6. `project/make_meta/`

用于带独立 `meta` 分区的方案（fastboot / 电池 IPC 等）：

| 路径 | 说明 |
| --- | --- |
| `build_meta.sh` | 编译 host/板端 meta 工具并生成 `meta.img`（支持 `--export`） |
| `make_meta/` | 板端读写 meta 分区的 C 工具 |
| `mtd_updateEngeen/` | mtd 读写/libmtd 封装 |
| `sensor_ae_awb_table/`、`sensor_init/` | sensor 标定/初始化数据 |
| `include/`、`zlib/` | 头文件与 zlib 构建依赖 |

## 7. `project/rkflash.sh`

烧写脚本入口，参数与烧写流程见 [编译与烧写](../getting-started/build-and-flash.md#5-烧写)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
