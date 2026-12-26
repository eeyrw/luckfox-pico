# 检查最终设备树与配置

> **读前提示**：这篇文章回答“编译完成后，怎么确认最终固件里的设备树和配置真的是我想要的？”
> 你不需要先读完构建系统；按下面顺序查即可：
> 1. 看 `config/manifest.txt`/`resolved.mk` 确认选中的板级配置；
> 2. 反编译 `stage/boot/*.dtb` 并核对 `boot.img` FIT 中的 DTB；
> 3. 看 `.env.txt` 和 manifest 分区表；
> 4. 最后到板端看 `/proc/cmdline`、`/proc/device-tree`、`/proc/config.gz`。
>
> 第一次使用请先完成 [编译与烧写](build-and-flash.md)。

适用环境：RV1106/RV1103 Luckfox Pico SDK；示例 target 为当前默认的
`pro-max-nand-uvc`，其他 target 把 `BOARD` 换成对应的 `<board-id>` 即可。

以下命令都在 **SDK 仓库根目录** 执行：

```bash
BOARD=pro-max-nand-uvc
OUT=output/boards/$BOARD
```

目录约定：

- `output/boards/<board-id>/config/`：本次构建解析出的配置快照；
- `output/boards/<board-id>/build/`：内核/Buildroot/media 构建树与 stage stamp；
- `output/boards/<board-id>/stage/`：打包前最终组装区（rootfs/oem/boot 等）；
- `output/boards/<board-id>/image/`：最终烧写镜像；
- `output/{config,build,out,stage,image}` 是当前 target 的兼容符号链接。

> 先保证配置快照是新的：`info` 是只读命令，不会重写 `config/`；修改
> BoardConfig/board/profile/solution 后，先执行一次 `config`（或任意构建命令）：
>
> ```bash
> ./build.sh --board BoardConfig-$BOARD.mk config
> ```
>
> `config` 会刷新 `config/*` 和板端 `S20linkmount`，但不会生成镜像，也不会改写
> `image/.env.txt`（`.env.txt` 只由 `build_env` 写入）。

## 1. 板级配置：看 `config/` 和 `resolved.mk`

### 1.1 配置来源与产物

| 文件 | 用途 |
| --- | --- |
| `config/inputs.mk` | 稳定配置输入：BoardConfig、board、storage、rootfs、feature、solution 字段 |
| `config/paths.mk` | 派生输出路径、分区参数、工具链相关的内部状态 |
| `config/board.mk` | 兼容聚合入口，include `inputs.mk` 与 `paths.mk`，供直接 make 使用 |
| `config/resolved.mk` | 本次构建的完整展开配置快照（最常用于人工核对） |
| `config/manifest.txt` | target、source、板级组合、DTS、fragment、solution、overlay、分区表摘要 |
| `config/linux.fragments` | 实际参与 kernel 配置的 fragment 路径列表 |
| `config/uboot.fragments` | 实际参与 U-Boot 配置的 fragment 路径列表 |
| `config/rootfs.overlays` | 最终参与的 rootfs overlay 列表（按应用顺序） |

### 1.2 常用命令

```bash
# 当前生效的 target、DTS、defconfig、solution、分区表和输出路径
./build.sh --board BoardConfig-$BOARD.mk info

# 组合摘要、分区表、fragment、overlay 等
sed -n '1,160p' "$OUT/config/manifest.txt"

# 查看关键有效变量（resolved.mk 的格式为 "VAR ?= value"）
grep -E '^(RK_ARCH|RK_CHIP|RK_BOOT_MEDIUM|RK_TOOLCHAIN_CROSS|LF_TARGET_ROOTFS|RK_KERNEL_DTS|RK_KERNEL_DEFCONFIG|RK_KERNEL_DEFCONFIG_FRAGMENT|RK_UBOOT_DEFCONFIG|RK_UBOOT_DEFCONFIG_FRAGMENT|RK_PARTITION_TABLE|RK_PARTITION_CMD_IN_ENV|RK_PARTITION_FS_TYPE_CFG) ' \
  "$OUT/config/resolved.mk"

# 检查实际选中的 fragment / overlay 源文件是否存在
cat "$OUT/config/linux.fragments"
cat "$OUT/config/uboot.fragments"
cat "$OUT/config/rootfs.overlays"
```

示例（当前 Pro Max SPI NAND UVC target）：

```text
kernel_dts: rv1106g-luckfox-pico-pro-max.dts
kernel_defconfig: luckfox_rv1106_linux_defconfig
kernel_fragments: rv1106-st7565-dual.config
solutions: uvc
partition_table: env:256K:raw idblock:256K@256K:raw uboot:512K:raw boot:4M:fit oem:30M:ubifs:/oem userdata:10M:ubifs:/userdata rootfs:210M:ubifs:IGNORE
```

说明：

- `inputs.mk` + `paths.mk` 是直接 make 使用的最终输入；`manifest.txt` 和
  `resolved.mk` 便于核对，不要手工修改生成文件。
- 生成文件使用 `?=`，直接执行 `make` 时可以通过环境/命令行覆盖，但通过
  `./build.sh` 构建时应以 BoardConfig/board/profile/solution 和生成的快照为准。
- 直接检查 Makefile 解析结果：

```bash
make -C sysdrv info
make -C sysdrv printvars VARS='ARCH SYSDRV_LIB_TYPE BOOT_MEDIUM TARGET_ROOTFS KERNEL_DTS KERNEL_CFG UBOOT_CFG BUILDROOT_VER SYSDRV_DIR_OUT_ROOTFS'
make -C media info
```

### 1.3 内核/Buildroot 实际 `.config`

`resolved.mk` 只说明传入 Make 的参数；编译时真正生效的 Kconfig 选项在构建树的
`.config` 中：

```bash
# 内核：base defconfig + RK_KERNEL_DEFCONFIG_FRAGMENT 合并后的最终 .config
K="$OUT/build/work/objs_kernel/.config"
grep -E '^CONFIG_(CMDLINE|CMDLINE_EXTEND|DTC_SYMBOLS|OF_OVERLAY|OF_DTBO|USB_CONFIGFS_NCM|USB_CONFIGFS_F_UVC|IKCONFIG_PROC|MTD)=' "$K"

# Buildroot：base defconfig + RK_BUILDROOT_FRAGMENTS + solution fragment 合并后的最终 .config
B="$OUT/build/buildroot/buildroot-2025.02.21/.config"
grep -E '^BR2_(ROOTFS_OVERLAY|PACKAGE_BUSYBOX|PACKAGE_OPENSSH|PACKAGE_ANDROID_TOOLS|PACKAGE_MTD|PACKAGE_GDB)=' "$B"
```

- 如果选项在 `.config` 中显示为 `# CONFIG_XXX is not set`，表示关闭；不要只看
  `project/buildroot/configs/*_defconfig` 或 `sysdrv/source/kernel/.../configs/*`，
  因为它们只是 base defconfig，fragment 会在构建时覆盖。
- 板级/solution fragment 的来源看 `config/linux.fragments` 和 `config/manifest.txt`
  的 `kernel_fragments` / `buildroot_fragments` / `solution_buildroot_fragments`。

## 2. 分区、环境变量与最终启动参数

### 2.1 主机侧检查

```bash
# 分区表与各文件系统定义
grep '^partition_' "$OUT/config/manifest.txt"

# 可读的 env 源文件（mtdparts/blkdevparts + sys_bootargs；SD 目标还带 sd_parts）
cat "$OUT/image/.env.txt"

# env.img 是由 mkenvimage 从 .env.txt 生成的，检查是否包含同样内容
strings "$OUT/image/env.img" | grep -a -E 'mtdparts=|sys_bootargs='
```

当前 SPI NAND 目标为 2 行：

```text
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
sys_bootargs= ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs rk_dma_heap_cma=66M
```

`sd_card` 目标会额外生成一行 `sd_parts=mmcblk1:...`，共 3 行；分区内容来自当前
`RK_PARTITION_CMD_IN_ENV`，不要在其他地方手写旧分区表。

### 2.2 启动参数有两部分，最终以板端 `/proc/cmdline` 为准

1. 内核 DTB 的 `/chosen/bootargs`：静态基础参数（`earlycon`/`console`/`rootwait` 等），
   来自板级/solution DTS；通用内核/驱动参数也加在这里，例如 `log_buf_len=1M`。
   修改方法、注意事项和验证命令见
   [修改设备树：增加内核启动参数](../customization/device-tree.md#4-增加内核启动参数chosenbootargs)。
2. `env.img` 中的 `mtdparts`、`sys_bootargs`：运行时分区、rootfs 类型、CMA 等参数，
   由 `build_env` 根据存储介质和分区配置生成。

U-Boot 启动内核时会把两者合并写入内核启动参数，因此主机侧检查 `.env.txt` 和 DTB 后，
最终确认仍应看板端：

```bash
# 在板端执行（或 ssh root@172.32.0.93，密码 luckfox）
cat /proc/cmdline
```

不要把 `image/.env.txt` 当成 `/proc/cmdline` 的完整副本；它只是 U-Boot env 输入。
旧的 `RK_KERNEL_CMDLINE_FRAGMENT` 仅用于展示的兼容变量已移除。

## 3. 最终设备树（Kernel DTB）

### 3.1 DTB 从哪里来

当前 kernel DTB 的生成链：

1. BoardConfig/solution 指定 `RK_KERNEL_DTS`（例如
   `rv1106g-luckfox-pico-pro-max.dts`）和可选 solution DTS fragment；
2. `project/scripts/build-dtb.sh` 用 CPP 预处理板级 DTS、共享 dtsi、vendor dtsi 和
   solution DTS fragment，再用 kernel 自带 `dtc` 编译；
3. `sysdrv/mk/kernel.mk` 将编译结果复制到板级工作区、`stage/boot/`，并打入
   `boot.img` FIT（`Image 0 (fdt)`）。

因此**不要只看 `project/boards/` 下的 `.dts` 源文件**；要看实际生成的二进制 DTB：

```bash
# 从 manifest 取当前 target 的 DTS 文件名（不依赖手工变量）
DTS_NAME=$(awk -F': ' '/^kernel_dts:/{print $2}' "$OUT/config/manifest.txt")
DTB_NAME="${DTS_NAME%.dts}.dtb"

# 打包与调试使用的主位置
DTB="$OUT/stage/boot/$DTB_NAME"
ls -lh "$DTB"

# 内核 O= 构建目录中的同源副本
OBJ_DTB=$(find "$OUT/build/work/objs_kernel/arch" -name "$DTB_NAME" -print -quit)
echo "OBJ_DTB=$OBJ_DTB"
find "$OUT/build/work/sysdrv/bin" -name "$DTB_NAME" -print

# 主 DTB 与内核 O= 目录中的副本应当字节一致
cmp "$DTB" "$OBJ_DTB"
```

ARM64 目标下内核 DTB 位于 `arch/arm64/boot/dts/rockchip/`，用上面的 `find` 命令
可以直接找到实际路径。

### 3.2 反编译最终 DTB

主机有 `dtc` 时，直接反编译为可读 DTS：

```bash
dtc -q -I dtb -O dts -o /tmp/final.dts "$DTB"
# 也可以直接输出到终端
dtc -q -I dtb -O dts "$DTB" | less
```

- `-q` 只屏蔽 vendor DTS 中常见的无害告警（如 `unit_address_vs_reg`）；
- 需要看告警时去掉 `-q`，但反编译失败（非 0 退出码）才是真正需要排查的问题；
- 检查关键节点/属性可以直接搜索 `/tmp/final.dts`：

```bash
grep -n -E 'model =|compatible =|bootargs =|st7565|sfc-no-dma|ethernet|usbdrd|display' \
  /tmp/final.dts | head -60
```

### 3.3 用 `fdtget` 精确读取节点和属性

比反编译更快，适合脚本化验证（`fdtget` 来自 `dtc` 工具包）：

```bash
# 根节点标识
fdtget -t s "$DTB" / model
fdtget -t s "$DTB" / compatible

# 静态启动参数（不是最终合并后的 /proc/cmdline）
fdtget -t s "$DTB" /chosen bootargs

# 列出根节点子节点 / 某节点的属性
fdtget -l "$DTB" /
fdtget -p "$DTB" /spi@ff500000/st7565@0

# 读取当前 Pro Max 设备树里的具体属性
fdtget -t s "$DTB" /spi@ff500000/st7565@0 compatible
fdtget -t s "$DTB" /spi@ffac0000 status
fdtget -p "$DTB" /spi@ffac0000 | grep -x 'rockchip,sfc-no-dma'
```

注意：

- 节点路径以当前 DTS 编译结果为准；先用 `fdtget -l "$DTB" /` 或反编译的
  `/tmp/final.dts` 找到实际路径，不要凭 label 猜路径。
- `fdtget` 每次只传一组 `<node> <property>`；读取多个属性分别执行。
- 布尔属性（如 `rockchip,sfc-no-dma`）没有值，用 `fdtget -p` 看属性名是否存在。
- 当前内核已开启 `CONFIG_DTC_SYMBOLS=y`，DTB 中有 `/__symbols__`，可用来确认
  overlay 目标是否存在，例如：

```bash
fdtget -t s "$DTB" /__symbols__ st7565
# 输出：/spi@ff500000/st7565@0
```

### 3.4 确认 DTB 已进入最终 `boot.img`

当前 `boot.img` 是 FIT 镜像；用构建出的 `mkimage` 查看其中 fdt 条目：

```bash
sysdrv/tools/pc/uboot_tools/mkimage -l "$OUT/image/boot.img" | sed -n '/Image 0 (fdt)/,/Image 1 (kernel)/p'
sha256sum "$DTB"
stat -c '%s %n' "$DTB"
```

核对方式：

- `mkimage -l` 中 `Image 0 (fdt)` 的 `Data Size` 应等于 `stat` 输出的 DTB 字节数；
- 其中 `Hash value` 应等于 `sha256sum "$DTB"` 的值；
- 如果不同，说明 `stage/boot` 里的 DTB 与最终镜像不一致，需要重新
  `./build.sh kernel && ./build.sh firmware`，并检查是否被 stage stamp 拦截。

### 3.5 U-Boot 设备树

如果排查的是 U-Boot（而不是 Linux 内核），对应产物在：

```text
output/boards/<board-id>/build/work/uboot/u-boot/u-boot.dtb
```

它由 U-Boot 自身的 defconfig/`project/boards/*/common/uboot/dts/` 编译，和 Linux
kernel DTB 是两棵树；检查方式同样是：

```bash
UB_DTB="$OUT/build/work/uboot/u-boot/u-boot.dtb"
dtc -q -I dtb -O dts -o /tmp/uboot-final.dts "$UB_DTB"
fdtget -t s "$UB_DTB" / model
```

U-Boot defconfig 的 `CONFIG_DEFAULT_DEVICE_TREE` 和是否使用外部 board DTS 可分别从
`$OUT/build/work/uboot/u-boot/.config` 与 `project/boards/.../uboot/` 查看。

## 4. 板端实际生效的 DTB 与配置

主机上的 DTB 是静态编译结果；U-Boot 启动时会做 fixup（例如填充 `/chosen`、
`bootargs`、memory/reserved-memory 等），板端运行时应以 `/proc/device-tree` 为准：

```bash
# 板端
cat /proc/cmdline
cat /proc/device-tree/model; echo
cat /proc/device-tree/chosen/bootargs; echo
cat /proc/device-tree/aliases/serial2; echo

# 查看某个节点属性（属性值可能没有换行）
cat /proc/device-tree/spi@ff500000/st7565@0/compatible; echo
cat /proc/device-tree/spi@ffac0000/status; echo

# 当前内核启用了 CONFIG_IKCONFIG_PROC=y，可直接在板端核对运行内核配置
zcat /proc/config.gz | grep -E '^CONFIG_(USB_CONFIGFS_NCM|USB_CONFIGFS_F_UVC|OF_OVERLAY|OF_DTBO)='
```

需要完整运行时 DTS 时，把 `/proc/device-tree` 打包带回主机，用主机 `dtc` 转成文本：

```bash
# 板端
tar -C /proc -czf /tmp/device-tree.tgz device-tree

# 主机（按当前网络约定，root@172.32.0.93，密码 luckfox）
scp root@172.32.0.93:/tmp/device-tree.tgz /tmp/
mkdir -p /tmp/runtime-dt
tar -xzf /tmp/device-tree.tgz -C /tmp/runtime-dt
dtc -q -I fs -O dts -o /tmp/runtime.dts /tmp/runtime-dt/device-tree
grep -n -E 'bootargs|st7565|status' /tmp/runtime.dts | head -80
```

运行时 DTBO 不是静态 DTB 的一部分，加载方式及 configfs 检查见
[修改设备树](../customization/device-tree.md)。

## 5. Rootfs / OEM / 打包前组装区

`stage/` 是打包前的最终文件系统内容，适合在烧写前检查 overlay、init 脚本和
分区挂载配置：

```bash
# rootfs 中最终生效的文本配置
cat "$OUT/stage/rootfs/etc/hostname"
cat "$OUT/stage/rootfs/etc/inittab"
cat "$OUT/stage/rootfs/etc/fstab"
cat "$OUT/stage/rootfs/usr/lib/os-release"
ls "$OUT/stage/rootfs/etc/init.d"

# 分区挂载/dev 节点映射脚本（由分区表生成）
head -40 "$OUT/stage/rootfs/etc/init.d/S20linkmount"

# OEM 与驱动模块/加载脚本（当前板级将 OEM 资源放在 stage/oem）
ls "$OUT/stage/oem/usr/ko"
head -20 "$OUT/stage/oem/usr/ko/insmod_ko.sh"

# 当前 UVC solution 自动打包的摄像头应用与启动脚本
ls -l "$OUT/stage/oem/usr/bin/rk_mpi_uvc" \
      "$OUT/stage/oem/usr/share/rkuvc.ini" \
      "$OUT/stage/oem/usr/share/rockiva/object_detection_pfp.data"
cat "$OUT/stage/rootfs/etc/luckfox-usb-gadget.mode"
ls -l "$OUT/stage/rootfs/etc/init.d/S99uvc"

# 最终镜像清单
ls -lh "$OUT/image"
```

- `stage/rootfs` 已应用 `rootfs.overlays`（通过 Buildroot post-build 或 legacy
  路径）；如果这里有文件而板端没有，先确认是否真的重新执行了 `./build.sh rootfs`、
  `./build.sh firmware` 并烧写了新镜像。
- `stage/oem` 对应独立 `oem` 分区（当前 SPI NAND 目标）；模块加载脚本、媒体库、
  IQ 文件以及当前 UVC solution 的 `rk_mpi_uvc`/模型应在这里检查。
- 最终镜像文件由 `image/` 目录提供；`boot.img` 用 `mkimage -l` 检查，`update.img`
  是完整烧写包。

## 6. 检查 stage stamp 与配置是否一致

`firmware` 会拒绝打包配置/输入已过期的阶段。stamp 在：

```text
output/boards/<board-id>/build/out/stamps/<stage>.stamp
```

第一列是当前 `inputs.mk` + `paths.mk` 的 MD5，第二列是该阶段的源文件摘要：

```bash
# 当前板级配置摘要
{ cat "$OUT/config/inputs.mk"; cat "$OUT/config/paths.mk"; } | md5sum

# 关键阶段 stamp
cat "$OUT/build/out/stamps/uboot.stamp"
cat "$OUT/build/out/stamps/kernel.stamp"
cat "$OUT/build/out/stamps/driver.stamp"
cat "$OUT/build/out/stamps/rootfs.stamp"
cat "$OUT/build/out/stamps/media.stamp"
```

第一列应与上面的 MD5 一致；如果不一致或第二列变化，按提示重新构建对应阶段。
排查最终问题时的推荐顺序是：

```bash
./build.sh --board BoardConfig-$BOARD.mk info
./build.sh --board BoardConfig-$BOARD.mk config
# 查看 config/、反编译 stage/boot/*.dtb、核对 .env.txt
./build.sh --board BoardConfig-$BOARD.mk firmware
```

更详细的阶段输入/输出和产物路径见 [构建流程详解](../reference/build-flow.md)，配置分层和
patch/overlay 规则见 [配置系统入门](../customization/configuration.md)，设备树
修改与运行时 overlay 见 [修改设备树](../customization/device-tree.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
