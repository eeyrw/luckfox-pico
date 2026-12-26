# Luckfox Pico SDK 开发文档

欢迎使用 Luckfox Pico SDK。这套文档按“先会用，再会改，最后看原理”的顺序组织，默认
示例是 **RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot / UVC**，其他板型和方案
可以在构建时切换。

> 如果你以前没做过嵌入式 Linux，请先读
> [入门指南](getting-started/README.md) 和 [基础概念](getting-started/concepts.md)。
> 不需要先理解所有内核/驱动细节，先把“配置 → 编译 → 烧写 → 看日志”跑通。

## 5 分钟找到你要做的事

| 我想做什么 | 先看这篇 |
| --- | --- |
| 完全新手，想按顺序把环境跑起来 | [入门指南](getting-started/README.md) → [基础概念](getting-started/concepts.md) |
| 第一次编译、烧写开发板 | [编译与烧写](getting-started/build-and-flash.md) |
| 确认最终的设备树、配置、启动参数是否正确 | [检查最终设备树与配置](getting-started/inspect-build-output.md) |
| 不整包烧写，只在线更新内核或 rootfs | [在线调试与更新](getting-started/debug-update.md) |
| 改板级配置、分区、feature 或 target | [配置系统入门](customization/configuration.md) |
| 改内核配置（defconfig/fragment） | [修改内核配置](customization/kernel-config.md) |
| 改外设/引脚/设备树或加载 DTBO | [修改设备树](customization/device-tree.md) |
| 增加/裁剪 Buildroot 软件包、减小 rootfs | [修改 Buildroot 配置](customization/buildroot-config.md) |
| 编译、部署自己的应用 | [应用开发与部署](customization/applications.md) |
| 新增一块板或新产品方案 | [板级移植指南](customization/porting-new-board.md) |
| 编译、烧写、启动或某个功能报错 | [常见问题与排错](reference/troubleshooting.md) |
| 256M DRAM 的板子 `htop` 只看到约 180M | [内存布局与 CMA 预留](reference/memory-layout.md) |
| 想看构建系统内部是怎么实现的 | [构建流程详解](reference/build-flow.md) |

## 新手学习路径

1. **先理解几个词**：[基础概念与术语](getting-started/concepts.md) —— 宿主机/开发板、
   交叉编译、U-Boot、内核、DTB、rootfs、分区和固件分别是什么。
2. **选对目标板**：[编译与烧写](getting-started/build-and-flash.md#1-先选对目标板) ——
   板型、存储介质、rootfs 和 solution 的组合决定用哪一个 `BoardConfig-*.mk`。
3. **第一次完整编译**：[编译与烧写](getting-started/build-and-flash.md#3-编译) ——
   先跑 `./build.sh all`，拿到 `update.img`。
4. **烧写到板子并登录**：[编译与烧写](getting-started/build-and-flash.md#5-烧写) ——
   包括进入 Loader、整包烧写、登录和基本检查。
5. **确认固件里的配置**：[检查最终设备树与配置](getting-started/inspect-build-output.md) ——
   查看最终 DTB、内核/Buildroot `.config`、`.env.txt`、rootfs 和 stage stamp。
6. **开始第一次修改**：从 [配置系统入门](customization/configuration.md) 了解“该改哪一层”，
   再按任务选择内核、设备树、Buildroot 或应用开发文档。

## 文档目录

### [入门：先跑起来](getting-started/README.md)

- [入门指南](getting-started/README.md)：前置准备、学习顺序和完成后的检查清单。
- [基础概念与术语](getting-started/concepts.md)：写给嵌入式 Linux 新手的概念说明。
- [编译与烧写](getting-started/build-and-flash.md)：选板、环境检查、编译、增量重建、烧写。
- [检查最终设备树与配置](getting-started/inspect-build-output.md)：主机侧与板端检查方法。
- [在线调试与更新](getting-started/debug-update.md)：不重新烧写时如何更新内核/rootfs、进入 Loader。

### [定制开发：按任务查](customization/README.md)

- [配置系统入门与速查](customization/configuration.md)：配置文件分层、16 个 target、feature、patch/overlay。
- [修改内核配置](customization/kernel-config.md)：kernel defconfig/fragment/menuconfig。
- [修改设备树](customization/device-tree.md)：板级 DTS/DTSI、运行时 DTBO。
- [修改 Buildroot 配置](customization/buildroot-config.md)：defconfig、menuconfig、fragment、包裁剪。
- [Buildroot 体积分析](customization/buildroot-size.md)：找出固件/rootfs 为什么变大。
- [应用开发与部署](customization/applications.md)：UVC solution 自动打包/自启应用，以及其他应用的独立构建和部署。
- [应用方案（solution）](customization/solutions.md)：一个产品方案如何同时管理内核、DTS、模块、rootfs、应用。
- [OEM 分区与 /oem](customization/oem-partition.md)：`/oem` 放什么、为什么会占空间。
- [新增一块板：板级移植指南](customization/porting-new-board.md)：已有 SoC/新板/新介质/新功能的完整移植步骤。

### [深入参考：排错和实现细节](reference/README.md)

- [常见问题与排错](reference/troubleshooting.md)：按现象查原因；新手遇到报错先查这里。
- [内存布局与 CMA 预留](reference/memory-layout.md)：为什么 256M 板子普通可用内存约 180M、`rk_dma_heap_cma` 和 `CONFIG_CMA_INACTIVE` 的关系。
- [SoC 加速器选型与最佳实践](reference/soc-acceleration-best-practices.md)：ISP/VI/VPSS/VENC/RGA/RVE/NPU/RGN 分工、内存缓存、实时性预算、验证清单，以及 §10 各单元源码入口、API 调用顺序、关键参数和编程坑详解。
- [构建流程详解](reference/build-flow.md)：每个构建阶段的输入、输出、中间目录和 stage stamp。
- [project/ 目录说明](reference/project-layout.md)：`project/` 下脚本、配置和方案目录。
- [sysdrv/ 目录说明](reference/sysdrv-layout.md)：`sysdrv/` 下内核、U-Boot、驱动和工具。
- [media/ 媒体 SDK 说明](../media/README.md)：媒体库边界和输出。
- [公共/第三方 patch 说明](../project/patches/README.md)：修改源码时 patch 放哪里。
- [SDK 更新日志](../UPDATE_LOG_CN.md)：上游历史记录。

### [专题研究：具体功能/硬件案例](topics/README.md)

这些文档是某个功能或硬件问题的深入记录，**不需要按顺序读**，做相关开发时再看：

- [UVC 应用试跑指南](topics/uvc-app.md)
- [WebRTC 浏览器实时摄像头](topics/webrtc-camera.md)：UVC solution 内置并自启，可与 USB UVC 同时使用。
- [摄像头链路、ISP、MPP 与 SC3336](topics/camera-isp-mpp.md)
- [音频栈、波束形成/AI 降噪与 ALSA](topics/audio.md)
- [外部 I2S DAC（PCM5102A）](topics/external-i2s-pcm5102.md)
- [PREEMPT_RT 实时内核](topics/preempt-rt.md)
- [FluidSynth 实时合成器](topics/fluidsynth-rt.md)
- [RKIVE / RVE 调研与实测](topics/ive-rve.md)
- [rk_smart_door 调研](topics/rk-smart-door.md)
- [双 ST7565 192×64 LCD 调试记录（已放弃）](topics/st7565-dual-lcd.md)
- [4.2" 300×400 ST7305 反射屏接入与待办](topics/st7305-lcd.md)
- [ST7305 DRM 驱动代码导读（初学者版）](topics/st7305-driver-code-guide.md)
- [RV1106 U-Boot 2017.09 启动流程与当前行为](topics/uboot-rv1106.md)
- [自定义 Bootloader、FIT 与直接启动 Linux 调研](topics/custom-boot.md)

### [工程历史与内部记录](history/README.md)

这些是维护和审计记录，第一次使用可以先跳过：

- [编译系统审计与修复记录](history/build-system-audit.md)
- [工程整理 Backlog 与重构记录](history/backlog.md)

## 开始前请记住三条规则

1. **不要直接修改 vendor 源码树** `sysdrv/source/{kernel,uboot,buildroot}`。需要改内核/
   U-Boot 时，把 patch 放到 `project/patches/`，或者用 `project/solutions/` 维护方案差异。
2. **工具链固定为外部 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 + uClibc）**。
   不要随意切换成 glibc/musl；Buildroot 包和预编译库都是按这套工具链准备的。
3. **编译产物按 target 隔离在 `output/boards/<board-id>/`**。清理前先确认命令范围；
   `./build.sh clean all` 会删除 `.BoardConfig.mk` 和整个 `output/`，新手不要随手执行。

## 常见入口速查

```bash
./build.sh info        # 查看当前板级配置摘要
./build.sh lunch       # 重新选择目标 BoardConfig
./build.sh all         # 完整编译
./build.sh firmware    # 用已编译阶段打包固件
./rkflash.sh update    # 烧写完整 update.img
```
