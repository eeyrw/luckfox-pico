# 修改内核配置（defconfig 与 fragment）

> **读前提示**：这篇讲怎么改内核配置并让改动进入最终固件。第一次使用请先读
> [入门指南](../getting-started/README.md) 和 [配置系统入门](configuration.md)。
> 记住：`kernelconfig` 从 base defconfig 开始并写回 defconfig，不会自动保存/合并
> 板级 fragment；最终是否生效要看构建树里的 `.config`，修改后必须重建 kernel 并重新
> `firmware`。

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
[配置系统入门](configuration.md#4-dts-与-fragment)。

## 2. 使用 menuconfig 修改（推荐）

```bash
./build.sh lunch      # 选择 BoardConfig target（默认 pro-max-nand-uvc）
./build.sh kernelconfig
```

流程：复制当前 defconfig 为内核 `.config` → 打开 Linux menuconfig → 保存退出 →
savedefconfig 写回 `sysdrv/source/kernel/arch/$(ARCH)/configs/luckfox_rv1106_linux_defconfig`
（当前板型 `ARCH=arm`，即上面的 `arch/arm/...` 路径）。

每次 `kernelconfig` 都从基线 defconfig 开始；未走完保存流程的临时 `.config` 不会成为
长期配置。menuconfig 不会自动合并板级/方案 fragment，fragment 在正式 kernel 构建时再
合并并可能覆盖 defconfig；两者有重叠选项时请同时维护。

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

如果修改的是内核 defconfig/fragment 或 kernel patch（可能影响内核模块 ABI），还需按
`firmware` 的 stamp 提示重建模块：

```bash
./build.sh kernel
./build.sh modules
./build.sh firmware
```

仅怀疑构建目录状态异常时再清理重建（`clean kernel` 会同时删除 `kernel_src` 工作树、
`objs_kernel`、模块输出并失效 `kernel`/`driver` stamp）：

```bash
./build.sh clean kernel
./build.sh kernel
./build.sh firmware
```

修改了内核模块配置时，还需同步内核模块/OEM：执行 `./build.sh modules`（或 `driver`）或
`./build.sh sysdrv`（推荐按 [编译与烧写](../getting-started/build-and-flash.md) 的最短路径选择）。
内核/DTB 更新必须 `./build.sh firmware` 才会进入 `boot.img`、`resource.img` 和 `update.img`。

## 4. 与设备树 overlay 相关的选项

Luckfox RV1106 内核 defconfig 默认开启：

```conf
CONFIG_DTC_SYMBOLS=y
CONFIG_OF_OVERLAY=y
CONFIG_OF_DTBO=y
```

运行时通过 configfs 加载 `.dtbo` 还需 `CONFIG_CONFIGFS_FS=y`（见
[修改设备树](device-tree.md)）。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
