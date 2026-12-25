# 修改设备树与运行时 Overlay

> **读前提示**：设备树（DTS/DTB）告诉 Linux 内核“这块板上有哪些硬件、引脚怎么接”。本文
> 先讲如何修改/新增板级 DTS（生产推荐），再讲运行时 overlay（DTBO）。
> 第一次改设备树时可以只看第一节的“修改现有文件 → 编译验证 → 编译后检查”；编译后如何
> 反编译最终 DTB 见 [检查最终设备树与配置](../getting-started/inspect-build-output.md)。

当前板级 DTS 统一在 `project/boards/<soc>/<board>/dts/` 维护，BoardConfig 只指定文件名
（`RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max.dts`）。构建时
`project/scripts/build-dtb.sh` 使用 kernel 自带 `dtc` 直接编译到板级工作区，不向 vendor
kernel 树复制或软链板级文件。

相关路径：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/
├── rv1106g-luckfox-pico-pro-max.dts
├── rv1106-luckfox-pico-pro-max-ipc.dtsi
└── rv1106g-luckfox-pico-pro-max-fastboot.dts

project/boards/rv1106/common/dts/            # 同 SoC 共享板级 dtsi
project/solutions/<name>/kernel/dts/         # solution 专属 dtsi 增量（可选）
project/boards/rv1106/common/uboot/dts/      # U-Boot 外部 DTS
sysdrv/source/kernel/arch/arm/boot/dts/      # vendor SoC/EVB 公共 dtsi（只读）
```

## 一、直接修改/新增板级 DTS（生产推荐）

### 1. 修改现有文件

板级私有描述优先放
`project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`；
基础板级文件为 `rv1106g-luckfox-pico-pro-max.dts`。例如增加 I2C 设备：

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

也可新建独立 dtsi 并在 DTS 中 `#include "rv1106-luckfox-pico-pro-max-custom.dtsi"`。

### 2. 新增独立板级 DTS

```bash
cp project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max.dts \
   project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106g-luckfox-pico-pro-max-custom.dts
```

在 target/board 中设置 `RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max-custom.dts`。
外部 DTS 按文件名自动发现，不需要修改 vendor kernel 的
`arch/arm/boot/dts/Makefile`。

### 3. 编译验证

```bash
./build.sh dtb
./build.sh firmware
```

只改 DTS/DTSI 时用 `./build.sh dtb`：只调用 `dtc` 编译 DTB 并重打
`boot.img`/`resource.img`，不会重跑内核配置和 Kbuild（需要先完成过一次内核构建）。
`./build.sh kernel` 在检测到内核镜像输入未变时也会自动走同样的快速路径。
修改 DTS 后 `boot.img` 的 DTB 才更新；必须重新 `firmware` 打包。仅清理重建时再执行
`./build.sh clean kernel`（见 [编译与烧写](../getting-started/build-and-flash.md)）。

编译完成后如何反编译最终 DTB、用 `fdtget` 检查具体节点/属性、核对 `boot.img` FIT
中的 fdt 条目，以及板端查看 `/proc/device-tree`，见
[检查最终设备树与配置](../getting-started/inspect-build-output.md)。

### 4. 注意事项

- 不要在板级 DTS 中硬编码 `root=/dev/...` 或 rootfstype；root 参数由分区配置通过
  U-Boot 环境变量 `sys_bootargs` 传入；
- 公共 SoC/EVB dtsi 留在 vendor 树，板级差异放板级目录修改/覆盖；
- 板级 Kconfig fragment 放 `.../linux/config/`，不写回 vendor 树；
- 修改 pinctrl 前检查引脚复用冲突；
- 最终以板端串口启动日志和 `/proc/device-tree/` 为准。

## 二、运行时设备树 Overlay（DTBO / configfs）

内核已经开启：

```conf
CONFIG_OF_OVERLAY=y
CONFIG_OF_DTBO=y
CONFIG_DTC_SYMBOLS=y
```

当前内核 defconfig **未开启 `CONFIG_CONFIGFS_FS`**，先用 `./build.sh kernelconfig` 启用：

```text
Filesystems -> Pseudo filesystems -> Configfs virtual filesystem (CONFIG_CONFIGFS_FS)
```

保存退出后重新编译内核并打包：

```bash
./build.sh kernel
./build.sh firmware
```

### 1. 编写 overlay 源文件

例如：

```text
project/rootfs/overlays/overlay-luckfox-config/usr/share/dtbo/my-overlay.dts
```

```dts
/dts-v1/;
/plugin/;

&i2c1 {
	status = "okay";
};
```

按标签覆盖要求基础 DTB 带 symbols（当前已开启）。也可以使用 `fragment@0` +
`target = <&i2c1>; __overlay__ { ... };` 写法。

### 2. 编译并打包进 rootfs

```bash
dtc -@ -I dts -O dtb \
    -o project/rootfs/overlays/overlay-luckfox-config/usr/share/dtbo/my-overlay.dtbo \
    project/rootfs/overlays/overlay-luckfox-config/usr/share/dtbo/my-overlay.dts
```

Pro Max 的 target 已包含 `overlay-luckfox-config`；把 `.dtbo` 放到对应 overlay 后重建：

```bash
./build.sh rootfs
./build.sh firmware
```

临时调试也可用 `scp`/串口/U 盘拷到板端 `/tmp`。

### 3. 板端加载与卸载

```sh
mount -t configfs none /sys/kernel/config

mkdir -p /sys/kernel/config/device-tree/overlays/my_overlay
cat /usr/share/dtbo/my-overlay.dtbo > /sys/kernel/config/device-tree/overlays/my_overlay/dtbo
echo 1 > /sys/kernel/config/device-tree/overlays/my_overlay/status
cat /sys/kernel/config/device-tree/overlays/my_overlay/status

# 卸载
echo 0 > /sys/kernel/config/device-tree/overlays/my_overlay/status
rmdir /sys/kernel/config/device-tree/overlays/my_overlay
```

说明：

- `dtbo` 是二进制属性，必须用 `cat >` 写入，不能写入路径字符串；
- 应用失败查 `dmesg`：常见原因是 target 标签不存在、引脚冲突或驱动 probe 失败；
- 运行时 overlay 重启失效，启动早期设备必须直接改静态 DTS。

## 三、注意区分 rootfs overlay

- 设备树 overlay（DTBO）：修改内核设备树（本文第二节）；
- rootfs overlay：把文件放进 `project/rootfs/overlays/<overlay>/` 并加入
  `RK_POST_OVERLAY`，修改后要重建 `rootfs` 再 `firmware`。

rootfs overlay 与构建钩子位置见 [配置系统入门](configuration.md#5-patchoverlay-与打包钩子)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
