# 修改 Buildroot defconfig

当前 SDK 的 Buildroot 版本为 **2025.02.21 LTS**。

## 1. 配置文件位置

SDK 使用 Buildroot 的 `BR2_EXTERNAL` 机制，**不要把配置和补丁写进解压后的 Buildroot 源码树**。

BoardConfig 中选择 defconfig 名称：

```text
project/cfg/BoardConfig_IPC/BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk
```

关键配置：

```bash
export LF_TARGET_ROOTFS=buildroot
export RK_BUILDROOT_DEFCONFIG=luckfox_pico_defconfig
```

实际 defconfig 文件：

```text
sysdrv/tools/board/buildroot/external/configs/luckfox_pico_defconfig
sysdrv/tools/board/buildroot/external/configs/luckfox_pico_w_defconfig
```

对应关系：

| 板子 | defconfig |
|---|---|
| Pico Pro Max / Plus / Mini / WebBee 等普通板 | `luckfox_pico_defconfig` |
| Ultra / Pi / 86Panel / Zero 等带屏幕/音频板 | `luckfox_pico_w_defconfig` |

## 2. 使用 menuconfig 修改（推荐）

```bash
./build.sh lunch
# 依次选择：
# RV1106_Luckfox_Pico_Pro_Max
# SPI_NAND
# Buildroot

./build.sh buildrootconfig
```

执行流程：

1. `sysdrv/Makefile` 使用 `BR2_EXTERNAL=sysdrv/tools/board/buildroot/external` 加载当前 defconfig
2. 打开 Buildroot `menuconfig`
3. 修改后保存并退出
4. `build.sh` 检测到 `.config` 变化后调用 `savedefconfig`
5. 结果直接写回：

```text
sysdrv/tools/board/buildroot/external/configs/luckfox_pico_defconfig
```

注意：`sysdrv/source/buildroot/buildroot-2025.02.21/.config` 只是临时构建配置，不要把它当作长期配置保存。

## 3. 直接编辑 defconfig

也可以直接编辑：

```text
sysdrv/tools/board/buildroot/external/configs/luckfox_pico_defconfig
```

常用格式：

```conf
# 启用软件包
BR2_PACKAGE_FOO=y

# 关闭软件包
# BR2_PACKAGE_BAR is not set

# 修改 root 密码
BR2_TARGET_GENERIC_ROOT_PASSWD="luckfox"
```

注意不要随意修改工具链设置：

```conf
BR2_TOOLCHAIN_EXTERNAL=y
BR2_TOOLCHAIN_EXTERNAL_CUSTOM=y
BR2_TOOLCHAIN_EXTERNAL_PATH="../../../../tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf"
BR2_TOOLCHAIN_EXTERNAL_CUSTOM_PREFIX="arm-rockchip830-linux-uclibcgnueabihf"
```

SDK 的预编译媒体库和应用库依赖 uClibc ABI，不能直接改成 glibc/musl。

修改后重新编译 rootfs：

```bash
./build.sh rootfs
./build.sh firmware
```

如果增删了软件包或怀疑目标目录有残留，可先清理 rootfs 再构建：

```bash
./build.sh clean rootfs
./build.sh rootfs
./build.sh firmware
```

## 4. 其他 Buildroot 自定义文件

| 用途 | 路径 |
|---|---|
| BusyBox 配置 | `sysdrv/tools/board/buildroot/external/board/luckfox/busybox.config` |
| 静态 rootfs 公共 overlay | `sysdrv/tools/board/buildroot/external/board/luckfox/rootfs-overlay/` |
| Buildroot image post-build 脚本 | `sysdrv/tools/board/buildroot/external/board/luckfox/post-build.sh` |
| 软件包补丁 | `sysdrv/tools/board/buildroot/external/patches/<package>/<version>/*.patch` |
| Boot/rootfs 板级 overlay | BoardConfig 中的 `RK_POST_OVERLAY`，目录在 `project/cfg/BoardConfig_IPC/overlay/` |

补丁目录示例：

```text
sysdrv/tools/board/buildroot/external/patches/
├── bluez5_utils/5.79/0001-support-wordexp-on-uclibc.patch
├── busybox/1.37.0/0100-busybox-support-chinese-display-in-terminal.patch
├── busybox/1.37.0/0101-halt-Support-rebooting-with-arg.patch
└── mpv/0.35.1/0002-change-j1.patch
```

这些补丁通过 defconfig 中的：

```conf
BR2_GLOBAL_PATCH_DIR="$(BR2_EXTERNAL_LUCKFOX_PATH)/patches"
```

被 Buildroot 自动应用。

## 5. rootfs overlay 与 post-build 脚本

Pico Pro Max 的 BoardConfig 中：

```bash
export RK_POST_OVERLAY="overlay-luckfox-config overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow overlay-luckfox-wifibt-firmware"
```

对应目录：

```text
project/cfg/BoardConfig_IPC/overlay/<overlay-name>/
```

此外，`external/board/luckfox/rootfs-overlay/` 通过 Buildroot 的 `BR2_ROOTFS_OVERLAY` 在 rootfs 生成阶段复制到 `$TARGET_DIR`，用于存放与 Buildroot 默认文件不冲突的公共基础文件（如 `RkEnv.sh`、`S20urandom`、network 配置等）。

板级 `RK_POST_OVERLAY` 则由

```text
sysdrv/tools/board/buildroot/external/board/luckfox/post-build.sh
```

复制到 `$TARGET_DIR`。

如果需要新增自定义文件：

1. 放入某个已有 overlay 目录，或新建目录并在 BoardConfig 的 `RK_POST_OVERLAY` 中加入目录名
2. 重新构建 rootfs：

```bash
./build.sh rootfs
./build.sh firmware
```

注意：只执行 `./build.sh firmware` 不会重新应用 Buildroot overlay，overlay 文件修改后必须重建 rootfs。

## 6. 常见配置建议

- Buildroot 保持 external toolchain 和 uClibc 配置，避免破坏预编译库兼容性
- 新增软件包前先确认其依赖 GCC 版本可被 GCC 8.3 支持
- 修改 BusyBox 功能请改 `external/board/luckfox/busybox.config`，不要只修改解压出来的 `package/busybox/busybox.config`
- 修改 Buildroot 本身的补丁时按 `<package>/<version>/` 放进 `external/patches/`
