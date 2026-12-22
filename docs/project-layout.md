# `project/` 目录说明

`project/` 是 Luckfox Pico SDK 的入口与板级配置中心。根目录的 `build.sh`、`rkflash.sh`
只是指向这里的符号链接；实际编译编排、板级配置、打包脚本和元数据工具都在本目录。

## 1. 目录总览

```text
project/
├── build.sh                    # 顶层构建入口（根目录 build.sh 指向它）
├── rkflash.sh                  # 烧写脚本（根目录 rkflash.sh 指向它）
├── targets/                    # 15 个 BoardConfig 成品组合（唯一 BoardConfig 入口）
├── profiles/                   # storage/system/features 可复用配置表
├── boards/                     # SoC/board 硬件事实、DTS、fragment、U-Boot 配置
├── rootfs/                     # rootfs overlays 与 pre/post 构建钩子脚本
├── patches/                    # linux/uboot/buildroot/media/packages 统一 patch 仓库
├── buildroot/                  # BR2_EXTERNAL（defconfig、公共 overlay、post-build）
├── cfg-all-items-introduction.txt  # BoardConfig 变量说明（原始厂商文档）
├── mk/                         # 各子 Makefile 共享的配置加载与公共定义
├── scripts/                    # 构建脚本库、模板、打包工具与静态资源
│   ├── lib/                    # build.sh 拆分后的 shell 函数库
│   └── templates/              # 生成到 rootfs/recovery 的静态脚本模板
├── make_meta/                  # meta 分区工具与 sensor IQ/初始化数据
├── app/                        # 用户态应用参考实现（详见 docs/applications.md）
└── output/                     # 注意：不是正式输出目录；构建输出统一在根目录 output/
```

> 构建产物统一放在根目录 `output/`，不写入 `project/`。`project/output/` 不是正式输出目录。

## 2. 顶层入口：`project/build.sh`

`project/build.sh` 负责：

1. 解析 `--board <path|filename>`、`lunch`、`info`、`check`、`all` 等命令。
2. 选择 BoardConfig（默认使用根目录 `.BoardConfig.mk` 符号链接）并 `source` 它。
3. 设置板级输出路径（`RK_OUTPUT_ROOT` / `RK_WORK_DIR` 等），并让
   `output/{out,image,config}` 兼容符号链接指向当前板目录。
4. 通过 `project/scripts/lib/*.sh` 调用各阶段构建与打包。
5. 为直接执行 `make -C sysdrv` / `make -C media` / `make -C project/app` 生成
   `output/config/board.mk`。

常用命令：

```bash
./build.sh lunch
./build.sh info
./build.sh all
./build.sh media
./build.sh firmware
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk kernel
```

`--board` 只影响本次调用，不修改 `.BoardConfig.mk`。

## 3. `project/scripts/lib/`

`build.sh` 拆出的函数按职责划分：

| 文件 | 主要内容 |
| --- | --- |
| `common.sh` | 配置变量清理、日志、stage stamp、板级输出布局迁移、`board.mk` 生成、`check_config` |
| `board.sh` | 交互式选板 `lunch`、`usage`、`info`、依赖检查、`kernelconfig`、`buildrootconfig` |
| `build.sh` | `tool`、`uboot`、`kernel`、`driver`、`rootfs`、`media`、`app`、`env`、`meta`、`recovery`、`mcu`、`all`、`clean`、`save` 等构建阶段 |
| `rootfs.sh` | 分区解析、rootfs/oem/userdata 组装、启动/linkmount 脚本生成、前后处理脚本调用 |
| `package.sh` | 分区镜像打包、`update.img`、OTA、SD 卡/tftp 升级包、factory 镜像解包/打包 |

几个关键约定：

- **板级输出隔离**：输出位于 `output/boards/<board-id>/`：
  - `build/`：全部中间构建（`build/work/` 的 sysdrv/内核/驱动/媒体/应用目录、
    `build/buildroot/` Buildroot 树、`build/out/` stamps/打包输入）；
  - `stage/`：最终组装区（`rootfs/`、`oem/`、`userdata/`、`boot/` 调试安装物）；
  - `image/`：最终固件；`config/board.mk`：解析配置。
  - 板根目录 `work`/`out`/`buildroot` 保留为指向 `build/*` 的兼容符号链接；
    顶层 `output/out`、`output/image`、`output/config` 指向最近一次构建的板。
- **只读命令无副作用**：`info`、`check`、`usage` 不创建/迁移输出目录，也不写
  `.env.txt`、启动脚本或 `board.mk`。
- **stage stamp**：每个构建阶段成功后写入
  `output/boards/<board-id>/build/out/stamps/<stage>.stamp`（兼容路径
  `output/out/stamps/<stage>.stamp`），内容为当前 `board.mk` MD5 + 阶段输入摘要；
  `firmware` 打包前检查 `uboot`/`kernel`/`rootfs`/`media` 缺失、配置或输入变化并直接失败。
- **公共配置**：`project/mk/board_config.mk` 让各子 Makefile 读取同一份
  `board.mk`；`project/mk/common.mk` 提供颜色和 `RK_JOBS` 默认值。

## 4. `project/scripts/templates/`

从 shell heredoc 中抽出的静态脚本模板，避免在 `rootfs.sh` 里拼接大段脚本：

- `S20linkmount_mount_part.sh` / `S20linkmount_sd_unmount.sh`：挂载分区与 SD 卡卸载
- `enable_coredump.sh` / `coredump2sdcard.sh`：coredump 配置
- `ota_update_block.sh` / `ota_update_nand.sh`：OTA 升级脚本
- `erase_misc_block.sh` / `erase_misc_nand.sh`：擦除 misc 分区
- `S99lunch_recovery.sh`：recovery 启动入口

## 5. `project/scripts/` 其他脚本

| 文件 | 说明 |
| --- | --- |
| `mk-fitimage.sh` | 生成 FIT 启动镜像，优先使用同目录或 `sysdrv/tools/pc/uboot_tools/mkimage` |
| `debug/app.sh` | 单应用编译/部署/手动运行（不写开机启动脚本） |
| `mk-tftp_sd_update.sh` | 生成 tftp / SD 卡升级描述文件（以及 SD 更新包） |
| `compress_tool` | 镜像压缩辅助工具 |
| `sync-patched-source.sh` | 从干净 vendor 基线创建板级源码工作树并应用 kernel/U-Boot patch |
| `gen_patches_body.sh` | 生成补丁正文的辅助脚本 |
| `RkLunch-recovery.sh` | recovery 环境的启动脚本 |
| `rv1106-boot-tb.its`、`rv1126-boot-tb.its`、`boot4recovery.its` | FIT image 配置 |
| `blank-misc.img`、`recovery-misc.img` | misc 分区辅助镜像 |
| `build-depend-tools.txt` | 主机依赖检查清单，`./build.sh check` 会逐项检查 |

`project/scripts/` 统一提供 SPI NAND fastboot 使用的打包脚本，
包括 `rv1106-boot-tb.its`、`rv1106-boot-tb-no-ramdisk.its`、`rv1106-boot-tb-ramdisk.its`。

## 6. 板级配置目录

```text
project/
├── targets/                    # 唯一 BoardConfig 入口，共 15 个组合
├── boards/<soc>/common/|board/ # machine facts、DTS、kernel/U-Boot fragments
├── profiles/
│   ├── storage.mk              # emmc / sd_card / spi_nand 分区与存储配置
│   ├── system.mk               # buildroot/busybox rootfs 与 sbc/fastboot product
│   └── features.mk             # wifi/rgb/overlay 等可组合 feature
└── rootfs/
    ├── overlays/               # RK_POST_OVERLAY 对应静态 overlay 目录
    └── scripts/                # OEM/userdata pre 与 board post 钩子脚本
```

- `targets/BoardConfig-*.mk` 调用 `load_board_config_model <board> <storage> <rootfs> <product> [features]`，
  再做少量目标专属覆盖；`build.sh`、`lunch`、`--board` 直接读取这里。
- `profiles/` 已从“每项一个文件”收敛为 3 个表驱动 `.mk`；存储差异集中在
  `storage.mk` 的介质 + 分区定义。
- `FASTBOOT` / `RK_ENABLE_FASTBOOT` 是 Rockchip **Thunder Boot（TB）** 快速启动方案，
  不是 Android USB fastboot 协议；特殊布局由 fastboot target 覆盖，详见
  [debug-update.md](debug-update.md#fastboot-到底是什么)。
- 旧 `project/cfg/BoardConfig_IPC/BoardConfig-*.mk` 包装层已删除。

## 7. `project/mk/`

- `board_config.mk`：所有子 Makefile 统一包含的配置加载器。默认加载
  `output/config/board.mk`；若缺失且没有 `RK_CHIP` 会直接报错，避免静默回退到
  `sysdrv/cfg/cfg.mk` 的 evb/emmc 默认配置。它还会把交叉工具链 `bin` 目录加入 `PATH`。
- `common.mk`：统一颜色变量与 `RK_JOBS` 默认值（优先使用 `build.sh` 导出的值，
  否则按 CPU 核数推导）。

## 8. `project/make_meta/`

用于支持带独立 `meta` 分区的方案（如 fastboot / 电池 IPC），主要文件：

- `build_meta.sh`：驱动脚本，负责编译 host 端 `make_meta_host`、板端 `make_meta`，
  并在需要时生成 `meta.img`；也支持 `--export` 导出 meta 头文件到媒体目录。
- `make_meta/`：板端读写 meta 分区的 C 工具。
- `mtd_updateEngeen/`：mtd 读写封装（nanddump/nandwrite/libmtd 等裁剪代码）。
- `sensor_ae_awb_table/`、`sensor_init/`：sensor 的 AE/AWB 与初始化数据源码/表。
- `sensor_iqfile_bin/`：sensor IQ 二进制示例（实际打包由
  `RK_CAMERA_SENSOR_IQFILES` 从 media IQ 目录选择）。
- `include/`：meta 结构、sensor 参数等头文件。
- `zlib/`：meta 工具用到的 zlib 源码包。

`build_meta` 是否参与构建取决于 BoardConfig 中的 `RK_META_SIZE` / `RK_META_PARAM`。
板级输出不包含应用；单个应用参考包（如 `uvc_app_tiny`）按需通过
`project/scripts/debug/app.sh` 独立构建和部署，详见 [applications.md](applications.md)。

## 9. `project/app/`

默认只保留 `uvc_app_tiny/` 作为独立实验应用；其余旧应用已移到 `project/app/archive/`，
不参与板级构建。详见 [applications.md](applications.md)。

## 10. `project/rkflash.sh`

通过 `tools/linux/Linux_Upgrade_Tool/upgrade_tool` 烧写 `output/image/` 下的镜像：

- 无参数：`all`（写 loader/parameter/uboot/boot 等）
- 支持 `loader`、`uboot`、`boot`、`oem`、`rootfs`、`userdata`、`update`、`rd`、`erase`、`tb`
- 镜像路径默认使用 `output/image/`，与当前 `output/image` 符号链接指向的板级输出对应。
