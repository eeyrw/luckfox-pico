![luckfox](https://github.com/LuckfoxTECH/luckfox-pico/assets/144299491/cec5c4a5-22b9-4a9a-abb1-704b11651e88)
# Luckfox Pico SDK

[English Version](./README.md) | [开发文档](./docs/README.md)

本仓库是基于 Rockchip Linux 5.10.160 SDK 定制的 Luckfox Pico（RV1103/RV1106）开发 SDK。
如果你刚接触嵌入式 Linux，建议先读 [基础概念](docs/getting-started/concepts.md) 和
[入门指南](docs/getting-started/README.md)，再按下面的快速开始操作。

## 快速开始（默认 Pro Max / SPI NAND / Buildroot / UVC）

推荐宿主机：Ubuntu 22.04。源码放在 Linux 文件系统中，不要在 Windows 挂载盘里直接编译。

```bash
# 1. 检查宿主机依赖
./build.sh check

# 2. 如工具链未安装，先初始化（固定外部 GCC 8.3 + uClibc 工具链）
cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
source env_install_toolchain.sh
cd - >/dev/null

# 3. 选择目标（列出 16 个 BoardConfig target）
./build.sh lunch
# 或者只对本次命令指定 target，不修改 .BoardConfig.mk
./build.sh --board BoardConfig-pro-max-nand-uvc.mk info

# 4. 第一次完整编译
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all

# 5. 烧写完整固件
./rkflash.sh update
```

默认产物在 `output/boards/pro-max-nand-uvc/image/update.img`；`output/image` 是当前 target
的兼容符号链接。编译和烧写的完整说明（含进入 Loader、单分区烧写、只改一部分时怎么增量
编译）见 [编译与烧写](docs/getting-started/build-and-flash.md)。

默认 UVC 板子连接信息：root 密码 `luckfox`；USB CDC-NCM `172.32.0.93`（主机侧常用
`172.32.0.50`）；eth0 `192.168.10.93/24`。烧写后建议按
[检查最终设备树与配置](docs/getting-started/inspect-build-output.md) 核对最终 DTB、
`.env.txt` 和 `.config`。

## 项目是什么样子的

```text
板级配置/方案（project/） + 底层系统（sysdrv/） + 媒体库（media/）
        │
        ▼
build.sh 分阶段构建：uboot → kernel → modules → rootfs → media → firmware
        │
        ▼
output/boards/<board-id>/{config,build,stage,image}/
```

- `project/boards/`、`project/profiles/`、`project/targets/`：分层板级配置；
- `project/solutions/`：完整产品方案（`uvc`、`audio_rt`、`fastboot`），管理内核 patch/配置、
  DTS、Buildroot/rootfs 配置、模块加载、钩子和应用源码；
- `sysdrv/`：U-Boot、内核、驱动、Buildroot/legacy rootfs 和构建编排；
- `media/`：Rockchip 多媒体库、示例和 IQ/AVS 资源；
- `output/boards/<board-id>/`：每个 target 的完整输出；
- 基础 BSP rootfs 不内置应用；**UVC solution 默认会把 `rk_mpi_uvc` 打包进 `/oem`
  并通过 `/etc/init.d/S99uvc` 开机自启**；其他应用/迭代调试通过
  `project/scripts/debug/app.sh` 独立构建、部署和运行。

## 常用命令

```bash
./build.sh info          # 查看当前配置摘要
./build.sh config        # 刷新配置快照，不编译
./build.sh uboot         # U-Boot
./build.sh kernel        # 内核 + DTB + boot.img
./build.sh modules       # 内核模块/外置驱动
./build.sh rootfs        # Buildroot/busybox rootfs + overlay
./build.sh media         # Rockchip 媒体载荷
./build.sh firmware      # 校验 stage stamp 并打包镜像
./build.sh all           # 全流程
./build.sh clean <stage> # 清理指定阶段（clean all 是破坏性重置）
```

`firmware` 会检查 `uboot`、`kernel`、`driver`、`rootfs`、`media`（启用 recovery 时加
`recovery`）的 stage stamp；修改对应输入后按提示重建该阶段再打包即可。详见
[构建流程详解](docs/reference/build-flow.md)。

## 应用示例

`pro-max-nand-uvc` 固件已包含 `rk_mpi_uvc` 并上电自启动（日志 `/tmp/app.log`），
烧写后直接主机侧查看 `/dev/video0` 即可。手动迭代调试/重新部署应用：

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 stop
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
```

板端服务控制：`/etc/init.d/S99uvc status|restart|stop|start`。

详见 [应用开发与部署](docs/customization/applications.md) 和
[应用方案（solution）](docs/customization/solutions.md)。

## 文档导航

- [开发文档首页](docs/README.md)
- **入门**：[入门指南](docs/getting-started/README.md) · [基础概念](docs/getting-started/concepts.md) ·
  [编译与烧写](docs/getting-started/build-and-flash.md) · [检查最终设备树与配置](docs/getting-started/inspect-build-output.md) ·
  [在线调试与更新](docs/getting-started/debug-update.md)
- **定制开发**：[配置系统入门](docs/customization/configuration.md) · [修改内核配置](docs/customization/kernel-config.md) ·
  [修改设备树](docs/customization/device-tree.md) · [修改 Buildroot 配置](docs/customization/buildroot-config.md) ·
  [应用开发与部署](docs/customization/applications.md) · [应用方案（solution）](docs/customization/solutions.md) ·
  [板级移植指南](docs/customization/porting-new-board.md)
- **参考资料**：[常见问题与排错](docs/reference/troubleshooting.md) · [构建流程详解](docs/reference/build-flow.md) ·
  [project/ 目录说明](docs/reference/project-layout.md) · [sysdrv/ 目录说明](docs/reference/sysdrv-layout.md)
- **专题与历史**：[专题研究](docs/topics/README.md) · [工程历史](docs/history/README.md)

## 重要约束

- 不要直接修改 vendor 源码基线 `sysdrv/source/{kernel,uboot,buildroot}`；源码修改用
  `project/patches/` 或 `project/solutions/`。
- 工具链固定为外部 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 + uClibc），不要切换
  到 glibc/musl。
- 输出按 target 隔离在 `output/boards/<board-id>/`。
- `./build.sh clean all` 会删除根目录 `.BoardConfig.mk` 和整个 `output/`，请谨慎使用。
- 本 SDK 包含 Rockchip 及第三方组件，请遵守对应源码目录中的许可证。

## License / notices

This SDK contains Rockchip and third-party vendor components; respect the licenses in the
corresponding source directories. When copying the source tree from Windows, preserve
file permissions and symlinks.
