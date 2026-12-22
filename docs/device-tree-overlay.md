# 设备树与设备树 Overlay

当前 Pico Max 使用的板级 DTS 已从 vendor kernel 树移出，统一在板级硬件目录维护：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max.dts
```

BoardConfig 中仍只指定文件名：

```bash
export RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max.dts
```

构建时按文件名在 `project/boards/*/*/dts/` 中查找，再由
`project/scripts/build-dtb.sh` 使用 kernel 自带的 `dtc` 直接编译到板级工作区，
不会向 vendor kernel 树复制或软链板级文件。

相关文件：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/
├── rv1106g-luckfox-pico-pro-max.dts
├── rv1106-luckfox-pico-pro-max-ipc.dtsi
└── rv1106g-luckfox-pico-pro-max-fastboot.dts

sysdrv/source/kernel/arch/arm/boot/dts/       # vendor 公共 SoC/EVB 基线
├── rv1106.dtsi
├── rv1106-evb.dtsi
└── rv1106-amp.dtsi
```

其他 SoC 共用板级文件放在 `project/boards/<soc>/common/dts/`（例如
`project/boards/rv1103/common/dts/rv1103-luckfox-pico-ipc.dtsi`），U-Boot 板级
DTS/defconfig/fragment 放在 `project/boards/rv1106/common/uboot/`。

## 方式一：直接修改板级 DTS / DTSI（生产推荐）

### 1. 修改现有文件

板级私有描述主要位于：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi
```

基础板级文件：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max.dts
```

例如增加一个 I2C 设备：

```dts
&i2c1 {
	status = "okay";

	my_device: my-device@20 {
		compatible = "vendor,my-device";
		reg = <0x20>;
		status = "okay";
	};
};
```

或创建独立的板级 dtsi：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-custom.dtsi
```

在 `rv1106g-luckfox-pico-pro-max.dts` 中增加：

```dts
#include "rv1106-luckfox-pico-pro-max-custom.dtsi"
```

### 2. 新建独立板级 DTS

复制现有 DTS 并修改：

```bash
cp project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max.dts \
   project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max-custom.dts
```

然后在 BoardConfig 中修改：

```bash
export RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max-custom.dts
```

外部板级 DTS 按文件名自动发现，不再需要修改 vendor kernel 的
`arch/arm/boot/dts/Makefile`。

### 3. 编译验证

```bash
./build.sh lunch
# 选择 Pico Pro Max / SPI_NAND / Buildroot

./build.sh clean kernel
./build.sh kernel
./build.sh firmware
```

修改设备树后，`boot.img` 内的 DTB 会更新，但必须重新执行 `./build.sh firmware` 重新打包固件。

### 4. 设备树注意事项

- 不要在板级 DTS 中硬编码 `root=/dev/...`。root 和 rootfstype 由 BoardConfig 的分区配置经 U-Boot 环境变量 `sys_bootargs` 传入，避免板级和设备不匹配。
- 板级硬件差异优先放在 `project/boards/.../dts/` 下的板级 `.dts` / `.dtsi`，不要把公共 SoC 配置写死到 `rv1106.dtsi`。
- 板级 Kconfig fragment 放在 `project/boards/<soc>/<board>/linux/config/` 或 `common/linux/config/`，构建时在板级工作区合并，不写回 vendor 树。
- 修改引脚复用前先检查 `pinctrl` 是否与其他外设冲突。
- 修改后可以用 host 上的 `dtc` 做基本语法检查；最终以板子串口启动日志为准。

## 方式二：运行时设备树 Overlay（DTBO / configfs）

内核已经开启：

```conf
CONFIG_OF_OVERLAY=y
CONFIG_OF_DTBO=y
CONFIG_DTC_SYMBOLS=y
```

但当前内核 defconfig **还没有开启 `CONFIG_CONFIGFS_FS`**，需要先打开：

```bash
./build.sh kernelconfig
```

启用：

```text
Filesystems
  -> Pseudo filesystems
     -> Configfs virtual filesystem (CONFIG_CONFIGFS_FS)
```

保存退出后重新编译：

```bash
./build.sh kernel
./build.sh firmware
```

### 1. 编写 overlay 源文件

文件命名示例：

```text
project/cfg/BoardConfig_IPC/overlay/overlay-luckfox-config/usr/share/dtbo/my-overlay.dts
```

示例内容：

```dts
/dts-v1/;
/plugin/;

/ {
	fragment@0 {
		target = <&i2c1>;
		__overlay__ {
			status = "okay";

			my_device: my-device@20 {
				compatible = "vendor,my-device";
				reg = <0x20>;
				status = "okay";
			};
		};
	};
};
```

也可以直接按标签写：

```dts
/dts-v1/;
/plugin/;

&i2c1 {
	status = "okay";
};
```

使用标签要求基础 DTB 编译时带 symbols，当前 `CONFIG_DTC_SYMBOLS=y` 已提供该能力。

### 2. 编译为 dtbo

在主机上使用 `dtc`：

```bash
dtc -@ -I dts -O dtb \
    -o project/cfg/BoardConfig_IPC/overlay/overlay-luckfox-config/usr/share/dtbo/my-overlay.dtbo \
    project/cfg/BoardConfig_IPC/overlay/overlay-luckfox-config/usr/share/dtbo/my-overlay.dts
```

### 3. 打包进 rootfs

Pico Pro Max 的 BoardConfig 已经包含：

```bash
export RK_POST_OVERLAY="overlay-luckfox-config overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow overlay-luckfox-wifibt-firmware"
```

因此把 `.dtbo` 放到：

```text
project/cfg/BoardConfig_IPC/overlay/overlay-luckfox-config/usr/share/dtbo/my-overlay.dtbo
```

然后重建 rootfs 和固件：

```bash
./build.sh rootfs
./build.sh firmware
```

也可以先通过 `scp`、串口或 U 盘把 `.dtbo` 临时拷到开发板 `/tmp` 测试。

### 4. 板端运行时加载

```sh
# 挂载 configfs（如果系统尚未挂载）
mount -t configfs none /sys/kernel/config

# 创建 overlay 实例
mkdir -p /sys/kernel/config/device-tree/overlays/my_overlay

# 写入 dtbo
cat /usr/share/dtbo/my-overlay.dtbo \
    > /sys/kernel/config/device-tree/overlays/my_overlay/dtbo

# 应用 overlay
echo 1 > /sys/kernel/config/device-tree/overlays/my_overlay/status

# 查看状态，1 表示已应用
cat /sys/kernel/config/device-tree/overlays/my_overlay/status
```

卸载：

```sh
echo 0 > /sys/kernel/config/device-tree/overlays/my_overlay/status
rmdir /sys/kernel/config/device-tree/overlays/my_overlay
```

说明：

- `/sys/kernel/config/device-tree/overlays/<name>/dtbo` 是二进制属性，必须用 `cat >` 写入，不能写入路径字符串。
- 应用失败时查看 `dmesg`，常见原因是 target 标签不存在、引脚冲突或驱动 probe 失败。
- 运行时 overlay 在重启后失效，只适合调试；生产环境建议把修改直接合并到板级 DTS/DTSI。
- 如果使用 overlay 修改了启动早期就需要的设备，在系统启动后再加载可能不生效，应改用静态 DTS。

## 方式三：Buildroot rootfs overlay（注意区分）

设备树 overlay（DTBO）修改的是内核设备树；Buildroot 的 `RK_POST_OVERLAY` 修改的是 rootfs 文件系统内容。两者不同：

- 设备树 overlay：修改 dts/dtsi 或 `.dtbo`
- rootfs overlay：把文件放进 `project/cfg/BoardConfig_IPC/overlay/<name>/` 并加入 `RK_POST_OVERLAY`

修改 rootfs overlay 后需要重新执行 `./build.sh rootfs` 和 `./build.sh firmware`。
