# 修改内核 defconfig

## 1. 文件与配置位置

```text
sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig   # 基线 defconfig
project/boards/<soc>/<board>/linux/config/*.config                     # 板级 fragment（可选）
project/boards/<soc>/common/linux/config/*.config                      # SoC 共享 fragment
```

当前 Pro Max Buildroot target 使用：

```bash
export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_defconfig
export RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max.dts
```

fragment 在板级工作区与 defconfig 合并，不修改 vendor configs；路径规则见
[config-files-reference.md](config-files-reference.md#4-dts-与-fragment)。

## 2. 使用 menuconfig 修改（推荐）

```bash
./build.sh lunch      # 选择 BoardConfig target（默认 pro-max-nand-uvc）
./build.sh kernelconfig
```

流程：复制当前 defconfig 为内核 `.config` → 打开 Linux menuconfig → 保存退出 →
savedefconfig 写回 `sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig`。

每次 `kernelconfig` 都从基线 defconfig 开始；未走完保存流程的临时 `.config` 不会成为
长期配置。

## 3. 直接编辑或使用 fragment

直接编辑 defconfig，例如启用运行时设备树 overlay 所需 configfs：

```conf
CONFIG_CONFIGFS_FS=y
```

或在板级/共享 fragment 中写同一项，并在 target/board 中用
`RK_KERNEL_DEFCONFIG_FRAGMENT="my-board.config"` 引用。

修改后重建 kernel 并重新打包：

```bash
./build.sh kernel
./build.sh firmware
```

仅怀疑构建目录状态异常时再清理重建：

```bash
./build.sh clean kernel
./build.sh kernel
./build.sh firmware
```

修改了内核模块配置时，还需同步内核模块/OEM：执行 `./build.sh modules`（或 `driver`）或
`./build.sh sysdrv`（推荐按 [build-and-flash.md](build-and-flash.md) 的最短路径选择）。
内核/DTB 更新必须 `./build.sh firmware` 才会进入 `boot.img`、`resource.img` 和 `update.img`。

## 4. 与设备树 overlay 相关的选项

Luckfox RV1106 内核 defconfig 默认开启：

```conf
CONFIG_DTC_SYMBOLS=y
CONFIG_OF_OVERLAY=y
CONFIG_OF_DTBO=y
```

运行时通过 configfs 加载 `.dtbo` 还需 `CONFIG_CONFIGFS_FS=y`（见
[device-tree-overlay.md](device-tree-overlay.md)）。
