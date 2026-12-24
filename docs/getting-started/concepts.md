# 基础概念与术语：面向嵌入式 Linux 新手

如果你已经熟悉 U-Boot、设备树、Buildroot，可以跳过本文直接看
[编译与烧写](build-and-flash.md)。本文解释这个 SDK 里最常出现的词，帮助你理解
“我在改什么、为什么改了以后要重新编译/烧写”。

## 1. 宿主机（Host）与开发板（Target）

- **宿主机**：你正在使用的这台电脑（通常是 x86_64 Linux），负责编辑代码、编译、
  打包和烧写。
- **开发板**：运行最终固件的目标板（这里是 Luckfox Pico，ARM Cortex-A7 的 RV1103/
  RV1106）。
- 两者 CPU 架构不同，所以需要 **交叉编译**（在电脑上编译出能在 ARM 上运行的程序）。
  本 SDK 使用外部固定工具链 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 +
  uClibc），不要随意换成 glibc 或 musl 工具链。

## 2. 从源码到固件的流程

```text
BoardConfig + board/profile/feature/solution
        │
        ▼
  配置快照（output/boards/<board-id>/config/）
        │
        ├─► U-Boot（引导程序）──────────────► uboot.img / idblock.img / download.bin
        ├─► Linux 内核 + DTB（设备树）───────► boot.img（FIT 镜像）
        ├─► 内核模块（驱动 .ko）────────────► /oem/usr/ko/
        ├─► rootfs（根文件系统，Buildroot）─► rootfs.img
        └─► media（Rockchip 媒体库/资源）───► /oem/usr/
        │
        ▼
   firmware / updateimg 组装分区与镜像 ─────► update.img
```

日常命令是 `./build.sh <阶段>`，例如 `uboot`、`kernel`、`modules`、`rootfs`、`media`、
`firmware`；`./build.sh all` 会按顺序执行全部阶段。

## 3. 启动时到底发生了什么？

以当前 SPI NAND 板子为例：

1. 上电后 BootROM/下载 Loader（`idblock`/`download.bin`）初始化基本硬件，加载 U-Boot；
2. **U-Boot**（引导加载程序）读取分区表/环境变量，加载并启动 Linux 内核；
3. **Linux 内核** 根据 **设备树（DTB）** 知道板上有哪些外设、引脚、I2C/SPI/USB 控制器；
4. 内核挂载 **rootfs**（根文件系统），执行 `/sbin/init`（Buildroot 中是 BusyBox init）；
5. init 执行 `/etc/inittab` 和 `/etc/init.d/` 下的启动脚本，用户程序或服务再启动。

常用分区含义（当前 SPI NAND 目标）：

| 分区 | 内容 |
| --- | --- |
| `env` | U-Boot 环境变量，含分区表 `mtdparts` 和追加启动参数 `sys_bootargs` |
| `idblock` / `uboot` | 引导相关镜像 |
| `boot` | 内核 FIT 镜像（内核 + DTB + resource） |
| `rootfs` | 根文件系统（当前为 UBIFS） |
| `oem` | 额外驱动/媒体库/资源，挂载到 `/oem` |
| `userdata` | 用户数据区（可能未挂载） |

eMMC/SD 卡的设备名和分区表不同，但概念相同。

## 4. 常见名词解释

| 名词 | 用一句话解释 |
| --- | --- |
| **SDK** | 这套开发源码和工具的总称，包含内核、U-Boot、Buildroot、媒体库、构建脚本等 |
| **source 基线** | `sysdrv/source/` 下的 Rockchip 原始内核/U-Boot/Buildroot 源码，只读，不要直接改 |
| **U-Boot / SPL** | 引导程序；SPL 是更早阶段的精简引导，U-Boot 负责加载内核 |
| **Loader / Maskrom** | Rockchip 芯片启动/烧写模式，通过 USB 下载固件到板子 |
| **内核（Kernel）** | Linux 操作系统核心，负责驱动硬件、调度进程、文件系统等 |
| **内核模块（.ko）** | 内核的可加载驱动，例如摄像头 sensor、Wi-Fi、USB 驱动 |
| **defconfig** | 内核或 Buildroot 的默认配置文件名，保存“启用哪些选项/软件包” |
| **fragment** | 在基础 defconfig 上追加/覆盖的配置片段，本项目喜欢用 fragment 维护板级差异 |
| **DTS / DTSI** | 设备树源文件；DTS 描述一块板有哪些硬件，DTSI 是可复用的包含文件 |
| **DTB** | 设备树源文件经过 `dtc` 编译后的二进制文件，内核启动时读取它 |
| **DTBO / overlay** | 设备树运行时增量补丁；`rootfs overlay` 则是叠加到根文件系统的文件，别混淆 |
| **rootfs** | 根文件系统，包含 `/bin`、`/etc`、库和启动脚本等；Buildroot 负责构建它 |
| **Buildroot** | 用于构建 rootfs 和软件包的构建系统 |
| **BusyBox** | 嵌入式系统里简化版常用命令（sh、ls、mount、init 等）的集合 |
| **media** | Rockchip 多媒体库与资源（ISP、MPP、RGA、rockit、IQ 文件等） |
| **solution** | 一个完整产品方案，例如 `uvc` 或 `audio_rt`，同时管理内核、DTS、配置、overlay、模块加载和应用 |
| **BoardConfig** | `project/targets/BoardConfig-*.mk`，只负责把 board/storage/rootfs/feature/solution 组合起来 |
| **profile** | 可复用的配置类别：存储介质（storage）、rootfs/product（system）、feature |
| **stage / stamp** | 一个构建阶段（如 `kernel`）完成后写一个 stamp 文件，`firmware` 用它判断产物是否最新 |
| **FIT 镜像** | 把内核、DTB、resource 等打在一个镜像里的格式，当前 `boot.img` 使用 FIT |
| **`update.img`** | 完整升级固件，通常用于一次烧写整块板子 |

## 5. 本项目的配置模型：为什么要分这么多层？

一个固件 target 由几层组合而成：

```text
SoC 公共配置（rv1106/common）                 —— 架构/芯片/工具链
   + 板级硬件（boards/rv1106/<board>/board.mk）—— 这块板的 DTS/传感器/引脚
   + 存储介质 profile（profiles/storage.mk）    —— SPI NAND/eMMC/SD 与分区
   + rootfs/product profile（profiles/system.mk）—— Buildroot/busybox、SBC
   + feature（profiles/features.mk）            —— wifi、屏幕、RGB 等功能开关
   + solution（project/solutions/<name>）       —— 产品方案（内核 patch/DTS/模块/overlay/应用）
   + 最终组合（targets/BoardConfig-*.mk）       —— 只负责组合以上各项
```

这样做的目的：**同一块板子可以方便地组合出不同固件**，例如 Pro Max SPI NAND 既有
`pro-max-nand-uvc` 也有 `pro-max-nand-audio-rt`，差异集中在 solution 中，而不需要
复制整个内核和 rootfs 配置。

生成的具体配置在 `output/boards/<board-id>/config/`：

- `inputs.mk`：稳定的输入配置；
- `paths.mk`：派生路径和内部状态；
- `resolved.mk`：完整配置快照，适合直接查看；
- `manifest.txt`：更容易读的摘要（板型、DTS、fragment、overlay、分区表等）。

## 6. 修改后为什么要重新编译、重新打包？

- 改 DTS：需要重建 `kernel` 生成新 DTB，并重新 `firmware` 打包；
- 改内核配置/驱动：需要重建 `kernel`（可能还要 `modules`）并 `firmware`；
- 改 rootfs overlay/Buildroot：需要重建 `rootfs` 并 `firmware`；
- 改配置（BoardConfig/profile/solution）：已有阶段 stamp 会全部失效，按提示重建对应
  阶段再 `firmware`。

`firmware` 阶段不会偷偷用旧产物；它检查 stage stamp，发现配置或源文件变化会报错并提示
先重建对应阶段。详见 [构建流程详解](../reference/build-flow.md#6-stage-stamp-机制)。

## 7. 本项目的网络与登录约定

适用于当前 Luckfox Pico Pro Max Buildroot 示例固件：

- root 登录密码：`luckfox`
- USB CDC-NCM：板端 `172.32.0.93`，主机侧常用 `172.32.0.50`
- 以太网 `eth0`：板端 `192.168.10.93/24`，主机侧可配 `192.168.10.10/24`
- 串口控制台：`ttyFIQ0`（主控制台），当前项目还配置了副终端/屏幕相关功能

## 8. 接下来读什么

- 想马上编译烧写：[编译与烧写](build-and-flash.md)
- 想查看最终固件里的 DTB/配置：[检查最终设备树与配置](inspect-build-output.md)
- 想开始改配置：[配置系统入门](../customization/configuration.md)
- 名词查完还想看目录结构： [project/ 目录说明](../reference/project-layout.md)、
  [sysdrv/ 目录说明](../reference/sysdrv-layout.md)

---

**文档导航**：[文档首页](../README.md) · [入门指南](README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
