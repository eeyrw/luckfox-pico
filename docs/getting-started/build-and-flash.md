# 编译与烧写

本文面向第一次使用本 SDK 的开发者，带你从选择目标板开始，完成编译、拿到固件并烧写到
开发板。默认示例是 **RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot / UVC**。

> 不确定 U-Boot、内核、DTB、rootfs 是什么？先看
> [基础概念与术语](concepts.md)。想看每个构建阶段的内部细节，再看
> [构建流程详解](../reference/build-flow.md)。

## 1. 先选对目标板

一个 **target** 代表一种最终固件组合（板型 + 存储介质 + rootfs + feature + solution）。
所有 target 位于 `project/targets/BoardConfig-*.mk`。

### 1.1 查看当前 target

以下命令都在 **SDK 仓库根目录** 执行：

```bash
./build.sh info
```

当前仓库默认指向 `BoardConfig-pro-max-nand-uvc.mk`。它的 `<board-id>` 是
`pro-max-nand-uvc`，产物位于 `output/boards/pro-max-nand-uvc/`。

### 1.2 切换 target

```bash
# 交互选择（会修改仓库根目录的 .BoardConfig.mk 符号链接）
./build.sh lunch

# 只对本次命令临时指定，不修改 .BoardConfig.mk
./build.sh --board BoardConfig-pro-max-nand-uvc.mk info
```

`lunch` 会列出 16 个 target，例如：

```text
[0]  86panel-emmc
...
[14] pro-max-nand-uvc
[15] pro-max-nand-fastboot
```

### 1.3 我该选哪个 target？

- **Pico Pro Max + SPI NAND + UVC 默认固件**：`pro-max-nand-uvc`
- **Pico Pro Max + SPI NAND + 实时音频方案**：`pro-max-nand-audio-rt`
- **Pico Pro Max + SPI NAND + Fastboot/Thunder Boot**：`pro-max-nand-fastboot`
- **其他板型/存储介质**：看 [配置系统入门](../customization/configuration.md#2-当前-16-个目标组合)
  的完整表格，或用 `./build.sh lunch` 查看列表。

> 切换 target 会使用不同的 print/分区/solution 配置；如果你不确定板子的存储介质
> （SPI NAND 还是 SD 卡），先查板子丝印/购买型号，或看 `project/boards/` 下对应板级
> 配置，不要混用。

## 2. 检查宿主机环境

推荐 Ubuntu 22.04，且源码放在 Linux 文件系统（不要在 Windows 挂载盘里解压/编译）。

```bash
./build.sh check
```

`check` 会扫描宿主依赖并在缺失时给出安装提示。它只在你显式执行 `./build.sh check`
时运行，普通编译命令不会再自动重复检查。

### 2.1 检查/安装交叉工具链

工具链固定为外部 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 + uClibc），不要切换成
glibc 或 musl。若 `./build.sh info` 或编译提示找不到 `arm-rockchip830-linux-uclibcgnueabihf-gcc`：

```bash
cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
source env_install_toolchain.sh
cd - >/dev/null

which arm-rockchip830-linux-uclibcgnueabihf-gcc
arm-rockchip830-linux-uclibcgnueabihf-gcc --version
```

### 2.2 `build.sh` 会做什么

- 读取 `BoardConfig-*.mk`，组合 board/profile/feature/solution；
- 生成配置快照到 `output/boards/<board-id>/config/`；
- 按阶段调用 Makefile/脚本，输出全部隔离在 `output/boards/<board-id>/`；
- 顶层 `output/{image,out,config,current}` 只是指向当前 target 的兼容符号链接。

## 3. 编译

所有命令都在仓库根目录执行。推荐先编译一次完整固件：

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all
```

第一次会编译 U-Boot、内核、模块、Buildroot rootfs、media 和最终镜像，耗时较长；
后续只重跑改动的阶段会快很多。

### 3.1 常用命令

| 命令 | 作用 |
| --- | --- |
| `./build.sh info` | 显示当前 target 的 DTS、defconfig、solution、输出路径等 |
| `./build.sh config` | 只刷新配置快照和板端启动/挂载脚本，不编译、不打包 |
| `./build.sh uboot` | 编译 U-Boot，生成 `uboot.img`、`idblock.img`、`download.bin` |
| `./build.sh kernel` | 编译内核、DTB，生成 `boot.img`（FIT）；仅 DTS 变化时自动走快速路径 |
| `./build.sh dtb` | 只重编 DTB 并重打 `boot.img`/`resource.img`（需已有内核构建产物） |
| `./build.sh modules` | 编译并安装内核模块到 `build/work/sysdrv/kernel_drv_ko` |
| `./build.sh driver` | `kernel` + `modules` |
| `./build.sh rootfs` | 用 Buildroot（或 legacy busybox）准备 rootfs 并应用 overlay |
| `./build.sh media` | 编译 Rockchip media 库/工具/IQ/AVS 等载荷 |
| `./build.sh env` | 生成 U-Boot 环境镜像 `env.img` 和 `.env.txt` |
| `./build.sh recovery` | 启用 recovery 的方案编译 recovery 镜像 |
| `./build.sh firmware` | 校验各阶段产物并生成分区镜像、`update.img` 等 |
| `./build.sh updateimg` | 只用现有镜像重新生成 `update.img` |
| `./build.sh all` | `uboot + kernel + modules + rootfs + media + firmware` |
| `./build.sh allsave` | `all` 并保存调试归档；不带参数运行等价于 `allsave` |
| `./build.sh clean <stage>` | 清理指定阶段并失效对应 stamp |
| `./build.sh help` | 查看命令列表 |
| `DEBUG` 前缀 | 保留调试符号，例如 `./build.sh DEBUG kernel` |

### 3.2 并行度

默认 `RK_JOBS = CPU 核数 - 1`（单核为 1），也可以显式指定：

```bash
RK_JOBS=8 ./build.sh all
RK_JOBS=8 ./build.sh --board BoardConfig-pro-max-nand-uvc.mk media
```

`media` 和 `sysdrv/drv_ko` 在顶层使用 GNU Make jobserver 传递并行度，组件内部不再写死
`-j8`/`-j12`。直接 `make -C media` 或 `make -C sysdrv drv`（不带 `-j`）时，会通过
`RK_MAKE_JOBS_FLAG` 兜底使用 `RK_JOBS`。

### 3.3 只改了一部分时，最短重建路径

不要每次都 `clean all`。按修改内容选择：

| 你修改了什么 | 推荐操作 |
| --- | --- |
| Buildroot defconfig / rootfs overlay / rootfs 后处理 | `./build.sh rootfs && ./build.sh firmware` |
| 仅设备树 DTS/DTSI（不改内核源码/config） | `./build.sh dtb && ./build.sh firmware`（直接跑 `./build.sh kernel` 也会自动只重编 DTB/boot.img） |
| 内核 defconfig / kernel fragment / kernel patch / kernel source overlay | `./build.sh kernel && ./build.sh modules && ./build.sh firmware` |
| 内核模块或 `sysdrv/drv_ko` / 模块加载脚本 | `./build.sh modules && ./build.sh firmware`（若改了内核则先跑 `kernel`） |
| U-Boot 配置 / DTS / patch | `./build.sh uboot && ./build.sh firmware` |
| media 库或媒体配置 | `./build.sh media && ./build.sh firmware` |
| 分区表 / BoardConfig / profile / solution | 先 `./build.sh config` 看变化，再重建受影响阶段（配置变化会使所有 stage stamp 失效），最后 `firmware`；必要时 `clean all && all` |
| fastboot 方案的 boot/recovery/FIT 钩子 | `./build.sh rootfs && ./build.sh firmware`；用了 recovery 时加 `./build.sh recovery` |
| 只改 `project/scripts/*` 或 `sysdrv/tools/pc/*/mkfs_*.sh` | 直接重跑对应阶段/`firmware`，`ensure_pc_tools` 会自动同步板级 `pc/` 副本 |
| 单个用户应用 | UVC solution 默认已把 `rk_mpi_uvc` 打包进 `/oem` 并开机自启；其他应用/迭代调试按 [应用开发与部署](../customization/applications.md) 独立构建/部署 |

> **提示**：`build_kernel` 会比较 `kernel-image.stamp`（内核镜像输入，不含 DTS）和
> 当前内核产物。如果只改了 DTS/DTSI，`./build.sh kernel` 会自动退化为只重编 DTB 并
> 重打 `boot.img`；也可以显式用 `./build.sh dtb`。若改了内核源码、patch 或 config，
> 则仍会走完整的内核构建。`kernel` 的 defconfig/fragment 没变时也会跳过重复的
> defconfig/olddefconfig。

### 3.4 `firmware` 的 stage stamp 是什么？

每个构建阶段成功后会在
`output/boards/<board-id>/build/out/stamps/<stage>.stamp` 记录：

- 当前板级配置快照摘要（`config/inputs.mk` + `config/paths.mk`）；
- 该阶段源文件/输入文件的摘要。

`firmware` 打包前检查 `uboot`、`kernel`、`driver`、`rootfs`、`media`
（启用 recovery 时还检查 `recovery`）。如果缺失、配置变化或输入文件变化，它会报错并
提示先执行对应阶段。**这是防止你把旧产物打进新固件的保护，不是故障。**

> 注意：修改配置后所有阶段的配置摘要都会变化；这是为了简单可靠。按提示重建需要的
> 阶段即可。

### 3.5 清理

```bash
./build.sh clean uboot
./build.sh clean kernel      # 同时让 kernel/driver stamp 失效
./build.sh clean rootfs
./build.sh clean modules     # 清理外置模块/驱动输出
./build.sh clean driver
./build.sh clean media
./build.sh clean recovery
./build.sh clean all         # 破坏性重置：删除 output/、.BoardConfig.mk 等
```

- 日常排障优先只清对应阶段；`clean all` 会删除根目录 `.BoardConfig.mk` 和整个
  `output/`，需要重新 `lunch`/重新编译，新手不要随手执行。
- 不要用 `make -n -C sysdrv clean` 做“干跑”：GNU Make 在 `-n` 下仍可能实际执行含
  `$(MAKE)` 的递归清理命令。

## 4. 固件产物与检查

完整编译后，产物位于 `output/boards/<board-id>/image/`（兼容路径 `output/image/`）：

| 文件 | 说明 |
| --- | --- |
| `update.img` | 完整升级固件，推荐整包烧写 |
| `download.bin` / `idblock.img` | Rockchip Loader / idblock |
| `uboot.img` | U-Boot 分区镜像 |
| `env.img` | U-Boot 环境变量镜像（由 `.env.txt` 生成） |
| `.env.txt` | 可读的分区表/启动参数源（NAND 2 行，SD 3 行） |
| `boot.img` | FIT 镜像：内核 + DTB + resource |
| `rootfs.img` | 根文件系统镜像（当前 NAND 为 UBI/UBIFS） |
| `oem.img` | OEM 分区（驱动/媒体库/IQ 等；当前 UVC 目标还包含 `rk_mpi_uvc` 和模型） |
| `userdata.img` | 用户数据分区 |

`./build.sh firmware` 会重新生成并更新这些文件。第一次拿到产物时，建议按
[检查最终设备树与配置](inspect-build-output.md) 检查最终 DTB、`.config`、`.env.txt`、
rootfs staging 和 stage stamp。

## 5. 烧写

烧写脚本：仓库根目录 `rkflash.sh`（对应 `project/rkflash.sh`），默认读取 `output/image/`。

### 5.1 准备 USB 驱动/权限

首次使用 Rockchip Loader/Upgrade Tool 时：

```bash
sudo cp tools/linux/Linux_Upgrade_Tool/88-rockusb.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

### 5.2 让板子进入烧写模式

- **系统还能启动时（推荐）**：板端执行 `rk-reboot loader`，或主机执行：

  ```bash
  ./project/scripts/debug/enter-loader.sh --wait
  ```

  原理和手动命令见 [在线调试与更新](debug-update.md#4-软件进入-loader免按-boot-键)。
- **系统无法启动时**：连接 USB，按住 BOOT 键重新上电/重新插 USB 进入 Loader/Maskrom。

确认电脑能识别到设备：

```bash
lsusb
./tools/linux/Linux_Upgrade_Tool/upgrade_tool ld
```

### 5.3 烧写完整固件（推荐）

```bash
./rkflash.sh update
# 等价于 upgrade_tool uf output/image/update.img
# 不带参数执行 ./rkflash.sh 也等同 update/all
```

SPI NAND 强烈建议用完整 `update.img` 烧写，确保 loader、分区表、U-Boot、内核和 rootfs
一致。烧写完成后设备自动重启。

### 5.4 单独烧写某个分区

```bash
./rkflash.sh boot      # boot.img 并 reset
./rkflash.sh rootfs
./rkflash.sh oem
./rkflash.sh userdata
./rkflash.sh uboot
./rkflash.sh loader
./rkflash.sh rd
```

注意：**修改过分区表、存储介质或 BoardConfig 后，不要只烧单个分区**，请重新烧写完整
`update.img`。正常系统运行时也可以做在线更新（内核/rootfs/oem），见
[在线调试与更新](debug-update.md)。

### 5.5 烧写后怎么确认

```bash
# 在板端执行（默认示例地址/账号）
ssh root@172.32.0.93            # 密码：luckfox
uname -a                        # 应显示 Linux 5.10.160
cat /proc/cmdline
cat /proc/device-tree/model; echo
cat /proc/partitions
```

如果启动失败，先检查串口/启动日志和 [常见问题与排错](../reference/troubleshooting.md)。

## 6. 下一步

- 检查固件里的设备树和配置：[检查最终设备树与配置](inspect-build-output.md)
- 开始改配置：[配置系统入门](../customization/configuration.md)
- 在线更新内核/rootfs：[在线调试与更新](debug-update.md)
- 开发和部署应用：[应用开发与部署](../customization/applications.md)

---

**文档导航**：[文档首页](../README.md) · [入门指南](README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
