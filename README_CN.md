![luckfox](https://github.com/LuckfoxTECH/luckfox-pico/assets/144299491/cec5c4a5-22b9-4a9a-abb1-704b11651e88)
# Luckfox Pico SDK

[English Version](./README.md) | [开发文档索引](./docs/README.md)

本仓库是基于 Rockchip Linux 5.10.160 SDK 定制的 Luckfox Pico（RV1103/RV1106）开发 SDK。
构建模型按嵌入式 Linux 标准阶段组织，并通过分层板级配置与 solution 组合：

```text
config -> U-Boot -> kernel -> 内核模块 -> rootfs -> media 载荷 -> firmware/打包
```

- 板级硬件事实、存储/rootfs profile、feature 和成品 target 位于 `project/`。
- 全栈 solution（`uvc`、`audio_rt`、`fastboot`）位于 `project/solutions/`，独自管理
  kernel patch/config、DTS 增量、Buildroot fragment、rootfs overlay、钩子、模块加载和
  可选应用源码。
- `BoardConfig-*.mk` 只组合上述层；输出按 target 隔离在
  `output/boards/<board-id>/{config,build,stage,image}`，顶层
  `output/{image,out,config,current}` 仅为当前目标的兼容符号链接。
- 基础固件不包含自动启动的用户应用；应用通过 `project/scripts/debug/app.sh` 独立构建、
  部署到板端。
- 交叉工具链固定为外部 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 + uClibc），
  不要切换到 glibc/musl 工具链。

## 快速开始

推荐宿主机：Ubuntu 22.04。

```bash
# 检查宿主机工具并查看安装提示
./build.sh check

# 如工具链尚未安装，先执行初始化脚本
cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
source env_install_toolchain.sh

# 交互选择目标（直接列出 16 个 BoardConfig target）
./build.sh lunch

# 或仅对本次调用指定 target，不修改 .BoardConfig.mk
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all

# 产物：output/boards/pro-max-nand-uvc/image/update.img
./rkflash.sh update
```

默认目标是 `BoardConfig-pro-max-nand-uvc.mk`（Pico Pro Max / SPI NAND / Buildroot /
UVC solution）。其他目标包括普通 Buildroot 板型、`pro-max-nand-audio-rt`、
`pro-max-nand-fastboot`、`ultra-emmc-fastboot` 等，完整列表见
[docs/config-files-reference.md](docs/config-files-reference.md)。

## 常用编译命令

```bash
./build.sh info
./build.sh uboot          # U-Boot 阶段
./build.sh kernel         # 内核 + DTB + FIT 内核镜像
./build.sh modules        # 外置内核模块（driver = kernel + modules）
./build.sh rootfs         # Buildroot/busybox rootfs + overlay
./build.sh media          # Rockchip media 载荷（库/工具/IQ/AVS 数据）
./build.sh firmware       # 基于已构建阶段生成分区镜像和 update.img
./build.sh all            # uboot + kernel + modules + rootfs + media + firmware
./build.sh allsave        # all + 发布/调试归档
./build.sh clean all
```

`firmware` 会校验 `uboot`、`kernel`、`driver`、`rootfs`、`media`（启用 recovery 时再加
`recovery`）的 stage stamp；修改对应输入后先重建该阶段再打包。`clean <stage>` 会同步
失效对应 stamp；`ensure_pc_tools` 会自动同步板级 `pc/` 中的宿主脚本。完整审计与已知
限制见 [docs/build-system-audit.md](docs/build-system-audit.md)。执行 `./build.sh config`
生成板级配置后，也可以直接调用子系统：

```bash
make -C sysdrv info
make -C media info
```

各阶段输入/输出和输出目录见 [docs/build-flow.md](docs/build-flow.md)，烧写与增量重建见
[docs/build-and-flash.md](docs/build-and-flash.md)。

## 应用

UVC（`uvc_tiny` / `rk_mpi_uvc`）与实时音频（`fluidsynth_rt`）源码已归入对应 solution，
通过调试脚本独立构建和部署：

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 all
```

说明见 [docs/applications.md](docs/applications.md) 和
[docs/application-profiles.md](docs/application-profiles.md)。

## 文档

- [开发文档索引](docs/README.md)
- [编译与烧写](docs/build-and-flash.md)
- [板级/打包流程与输出目录](docs/build-flow.md)
- [编译系统审计与修复记录](docs/build-system-audit.md)
- [板级配置文件速查](docs/config-files-reference.md)
- [新增板卡移植指南](docs/porting-new-board.md)
- [project/ 目录说明](docs/project-layout.md) / [sysdrv/ 目录说明](docs/sysdrv-layout.md)
- [工程整理 Backlog 与最近重构记录](docs/backlog.md)

## 许可与注意事项

本 SDK 包含 Rockchip 及第三方组件，请遵循对应源码目录中的许可证。不要把源码包经过
Windows 复制后再使用，以免丢失可执行权限和符号链接。
