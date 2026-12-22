# 修改内核 defconfig

内核源码目录：

```text
sysdrv/source/kernel
```

当前 Pico Max 的 BoardConfig：

```text
project/targets/BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk
```

相关配置：

```bash
export RK_ARCH=arm
export RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max.dts
export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_defconfig
```

对应内核 defconfig 文件：

```text
sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig
```

## 1. 使用 menuconfig 修改（推荐）

```bash
./build.sh lunch
# 选择 RV1106_Luckfox_Pico_Pro_Max + SPI_NAND + Buildroot

./build.sh kernelconfig
```

执行流程：

1. `sysdrv/Makefile` 把当前 `arch/arm/configs/luckfox_rv1106_linux_defconfig` 复制为内核 `.config`
2. 打开 Linux `menuconfig`
3. 修改后保存退出
4. 生成 savedefconfig，并由 `build.sh` 写回：

```text
sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig
```

注意：重新运行 `./build.sh kernelconfig` 时会再次从 `arch/arm/configs/luckfox_rv1106_linux_defconfig` 开始，所以每次修改必须完成保存流程，而不是只留下临时 `.config`。

## 2. 直接编辑 defconfig

直接编辑：

```text
sysdrv/source/kernel/arch/arm/configs/luckfox_rv1106_linux_defconfig
```

例如启用 configfs（用于运行时设备树 overlay）：

```conf
CONFIG_CONFIGFS_FS=y
```

然后重新编译内核：

```bash
./build.sh kernel
./build.sh firmware
```

如果需要彻底重编内核：

```bash
./build.sh clean kernel
./build.sh kernel
./build.sh firmware
```

## 3. 使用 defconfig fragment

BoardConfig 支持内核配置 fragment：

```bash
export RK_KERNEL_DEFCONFIG_FRAGMENT=my.config
```

fragment 文件放在 `project/boards/<soc>/common|board>/linux/config/`（命名与 target 中引用的 fragment 名一致），构建时通过 `KERNEL_CFG_FRAGMENT` 传给内核配置命令。

## 4. 修改后影响哪些文件

- 仅修改内核配置：重新执行 `./build.sh kernel`
- 修改了内核模块配置：建议同时执行 `./build.sh driver`，或直接执行 `./build.sh sysdrv` / `./build.sh all`
- 内核或 DTB 更新后必须执行：

```bash
./build.sh firmware
```

重新生成 `output/image/boot.img`、`output/image/resource.img` 及 `output/image/update.img`。

## 5. 与设备树 overlay 相关的内核选项

Luckfox RV1106 内核 defconfig 默认已经开启：

```conf
CONFIG_DTC_SYMBOLS=y
CONFIG_OF_OVERLAY=y
CONFIG_OF_DTBO=y
```

如果要使用 configfs 方式在运行时加载 `.dtbo`，还需要启用：

```conf
CONFIG_CONFIGFS_FS=y
```

修改方法：

```bash
./build.sh kernelconfig
# 进入 Filesystems -> Pseudo filesystems -> Configfs virtual filesystem
# 保存退出

./build.sh kernel
./build.sh firmware
```
