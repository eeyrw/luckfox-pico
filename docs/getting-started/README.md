# 入门指南：第一次使用 Luckfox Pico SDK

这一页写给**不熟悉嵌入式 Linux**、但想尽快把开发板编译、烧写并跑起来的人。
按下面顺序做即可；不需要先读内核或驱动源码。

## 开始前你需要准备什么

| 项目 | 说明 |
| --- | --- |
| 一台 Linux 宿主机 | 推荐 Ubuntu 22.04；不要直接在 Windows 文件系统里解压/编译（会丢可执行权限和符号链接） |
| 开发板 + USB 数据线 | 用于供电、USB 网络、Loader 烧写；首次烧写能接网线更好 |
| 足够的磁盘空间 | 完整 Buildroot + 内核 + 媒体库编译需要较多空间，建议预留几十 GB |
| 基本命令行知识 | 会在终端执行 `cd`、`ls`、`cat`、`cp`、`ssh`、`scp` 即可 |
| 目标板信息 | 确认板型、存储介质（SPI NAND/eMMC/SD）和 rootfs（Buildroot） |

> **先理解一个核心区别**：你面前的电脑是 **宿主机（Host，x86_64）**，开发板是
> **目标机（Target，ARM）**。SDK 在宿主机上把源码交叉编译成 ARM 程序，再打包成固件
> 烧到板子上。所有 `./build.sh ...` 命令都在宿主机仓库根目录执行，`ssh` 登录板子后的
> 命令会单独标注“板端”。

## 推荐学习顺序

### 第 1 步：认识几个基本概念

读 [基础概念与术语](concepts.md)，重点知道：

- U-Boot、内核、设备树（DTS/DTB）、rootfs、分区、`update.img` 分别是什么；
- `BoardConfig`、profile、feature、solution 的关系；
- 为什么有 `project/`、`sysdrv/`、`media/`、`output/` 这些目录。

### 第 2 步：选对目标

在 SDK 仓库根目录执行：

```bash
./build.sh info
```

当前默认 target 是 `BoardConfig-pro-max-nand-uvc.mk`（Pico Pro Max / SPI NAND /
Buildroot / UVC 方案）。如果你的板子/存储介质不同，用：

```bash
./build.sh lunch
```

或者不修改默认选择，只在本次命令指定：

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk info
```

完整 target 列表和命名规则见 [配置系统入门](../customization/configuration.md#2-当前-16-个目标组合)。

### 第 3 步：检查环境并完成第一次编译

按 [编译与烧写](build-and-flash.md) 操作即可。最短命令序列：

```bash
./build.sh check
# 如果提示工具链缺失，先在子目录初始化外部工具链，然后回到仓库根目录：
# cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
# source env_install_toolchain.sh
# cd - >/dev/null

./build.sh --board BoardConfig-pro-max-nand-uvc.mk all
ls -lh output/boards/pro-max-nand-uvc/image/update.img
```

产物默认在：

```text
output/boards/pro-max-nand-uvc/image/update.img
```

### 第 4 步：烧写并登录开发板

完整操作（驱动/udev、进入 Loader、整包烧写和单分区烧写）在
[编译与烧写](build-and-flash.md#5-烧写)。

烧写完成后，当前默认 UVC 板子的连接方式：

- USB CDC-NCM 网卡：板端 `172.32.0.93`（主机侧常用 `172.32.0.50`）
- 以太网 `eth0`：板端 `192.168.10.93/24`，主机侧可设 `192.168.10.10/24`
- SSH：`root`，密码 `luckfox`

```bash
ssh root@172.32.0.93
# 或
ssh root@192.168.10.93
```

### 第 5 步：确认板子最终运行的设备树和配置

不要只看源码里的 `.dts` 或 `defconfig`；最终生效的是编译出来的 DTB 和 `.config`。
按 [检查最终设备树与配置](inspect-build-output.md) 检查：

```bash
# 宿主机
BOARD=pro-max-nand-uvc
OUT=output/boards/$BOARD
cat "$OUT/image/.env.txt"
DTS_NAME=$(awk -F': ' '/^kernel_dts:/{print $2}' "$OUT/config/manifest.txt")
DTB="$OUT/stage/boot/${DTS_NAME%.dts}.dtb"
dtc -q -I dtb -O dts "$DTB" | less

# 板端
cat /proc/cmdline
cat /proc/device-tree/model; echo
```

## 完成后的检查清单

- `output/boards/<board-id>/image/update.img` 存在且时间是最新的；
- `./build.sh --board ... firmware` 能成功（说明各阶段 stamp 校验通过）；
- 板子能正常启动，SSH 可登录，`uname -a` 显示 Linux 5.10.160；
- `cat /proc/cmdline`、`cat /proc/device-tree/model` 与预期板型一致；
- 能按任务找到下一步文档（见下）。

## 接下来我应该看什么？

| 目标 | 文档 |
| --- | --- |
| 改配置、分区或 feature | [配置系统入门](../customization/configuration.md) |
| 改引脚/外设/设备树 | [修改设备树](../customization/device-tree.md) |
| 改内核选项/驱动 | [修改内核配置](../customization/kernel-config.md) |
| 增删 Buildroot 软件包 | [修改 Buildroot 配置](../customization/buildroot-config.md) |
| 开发和部署自己的程序 | [应用开发与部署](../customization/applications.md) |
| 不整包烧写，只更新内核/rootfs | [在线调试与更新](debug-update.md) |
| 编译或启动报错 | [常见问题与排错](../reference/troubleshooting.md) |
| 新增自己的板子 | [板级移植指南](../customization/porting-new-board.md) |

## 新手常见误区

- **把板子当单片机用**：这不是裸机 MCU 工程，板子运行 Linux；用户应用是 rootfs 之上的
  独立进程。基础 BSP 不含应用，但方案可以选择打包并自启（当前 UVC solution 就自带并
  开机自启 `rk_mpi_uvc`），其他应用默认需独立部署。
- **只改顶层 defconfig 就以为生效**：最终配置在构建树的 `.config` 中，fragment 会在
  base defconfig 之后合并；用 [检查最终设备树与配置](inspect-build-output.md) 复核。
- **只跑 `kernel` 不跑 `firmware`**：改了内核/DTS 后，必须重新打包才会进入 `boot.img`
  和 `update.img`。
- **直接改 `sysdrv/source/`**：vendor 源码只作只读基线；项目修改放 patch/solution。
- **随意 `./build.sh clean all`**：会删除输出、生成的配置甚至 `.BoardConfig.mk`；日常
  增量开发只用 `clean <stage>`。
