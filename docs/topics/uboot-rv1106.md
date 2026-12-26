# RV1106 U-Boot 2017.09 启动流程与当前行为调研

> **适用范围（2026-12-26 实测）**：LuckFox Pico Pro Max（RV1106G3 / SPI NAND /
> Buildroot / UVC solution），当前 U-Boot 版本 `2017.09`。本文记录 vendor U-Boot
> 在这个板子上“实际做了什么”，以及修改 U-Boot 时的入口和踩坑。

## 1. 结论速览

当前 U-Boot 的职责是**把系统从 BootROM/SPL 带到 Linux 内核**，并完成：

- SPI NAND 的 SFC 引脚复用与存储访问；
- 从 `env` 分区读取并导入 `mtdparts`、`sys_bootargs` 等环境变量；
- 识别启动介质、启动模式（normal / loader / recovery / fastboot 等）；
- 从 `boot` 分区加载 FIT 格式的 `boot.img` 并启动 Linux；
- 合并内核 DTB 的静态 `bootargs`、`env` 分区的分区参数和 `sys_bootargs`，
  追加 `androidboot.fwver` 后写入内核启动参数；
- 处理下载/恢复入口（BOOT 键、ADC 热键、Linux `rk-reboot loader`）。

它**不负责**：

- ST7565 / HD44780 / PCF8574 / LCD 背光等显示设备；
- 显示开机 logo（U-Boot 未启用 VIDEO/显示驱动）；
- USB gadget / rockusb / fastboot / UMS / DFU（未编入 U-Boot）；
- I2C、PMIC、regulator、PWM；
- rootfs 挂载、摄像头、ISP/MPP/UVC 等 Linux 阶段功能；
- FIT/AVB 签名校验（`CONFIG_FIT_SIGNATURE` 未开启，`ANDROID_AVB` 未开启）。

当前 U-Boot 源码使用 vendor 基线，项目补丁目录为空：

```text
sysdrv/source/uboot/u-boot/
project/patches/uboot/2017.09/README.md   # 目前没有 patch
```

## 2. 启动链路

```text
RV1106 BootROM
  │ 读取 SPI NAND 的 idblock / loader
  ▼
idblock.img 里的 DDR init + SPL
  │ SPL 初始化 SFC/SPI NAND、读取 env 分区 mtdparts
  │ 从 uboot 分区加载 uboot.img（FIT，256KB 上限）
  ▼
U-Boot proper 2017.09
  │ 读取内核 DTB（从 boot FIT 的 resource.img 中取 rk-kernel.dtb）
  │ board_late_init / 环境变量 / 启动模式检查
  │ bootcmd = boot_fit;boot_android ${devtype} ${devnum};
  ▼
boot 分区 FIT（boot.img：fdt + kernel + resource）
  │ boot_fit 加载 zImage/DTB/resource 到 RAM，合并 bootargs
  ▼
Linux 5.10.160
```

### 2.1 最终镜像产物

| 文件 | 大小 | 内容/作用 |
| --- | ---: | --- |
| `output/image/uboot.img` | 262144 | U-Boot proper + U-Boot DTB 的 FIT 镜像 |
| `output/image/idblock.img` | 188416 | BootROM/SPI NAND 启动 loader，内含本次编译的 SPL |
| `output/image/download.bin` | 268736 | USB Maskrom / `upgrade_tool db`、`uf` 使用的 loader |
| `output/image/env.img` | 262144 | 256KB 环境变量镜像，写入 `env` 分区 |

构建目录中的中间产物：

```text
build/work/uboot/u-boot/u-boot.bin        407352  U-Boot proper
build/work/uboot/u-boot/u-boot.dtb          9670  U-Boot 自身 DTB（rv1106-evb）
build/work/uboot/u-boot/spl/u-boot-spl.bin 161666  SPL
build/work/uboot/u-boot/uboot.img          262144  FIT（uboot lzma + fdt）
```

实测 `mkimage -l uboot.img`：

```text
Image 0 (uboot)  Title: U-Boot，LZMA，Data Size 184463，Load Address 0x00200000
Image 1 (fdt)    Title: U-Boot dtb，Data Size 9670
```

`idblock.img` 中可确认用的是本次 U-Boot 构建的 SPL：

```text
U-Boot SPL 2017.09 (Dec 25 2026 - 20:04:57)
```

`make.sh --spl-new` 通过 rkbin 的 `boot_merger` 把 rkbin 的 DDR 初始化固件与
本次编译的 `spl/u-boot-spl.bin` 组合成 loader。构建目录也生成
`tpl/u-boot-tpl.bin`，但当前 SPI NAND loader 打包使用 rkbin DDR 固件 + SPL。

### 2.2 SPL

当前位置：

```text
project/boards/rv1106/common/uboot/defconfigs/luckfox_rv1106_uboot_defconfig
project/boards/rv1106/common/uboot/config/rk-sfc.config
```

`rk-sfc.config` 目前只有：

```config
CONFIG_ROCKCHIP_SFC_IOMUX=y
```

相关 SPL 配置：

```config
CONFIG_SPL_LOAD_FIT=y
CONFIG_SPL_FIT_IMAGE_KB=256
CONFIG_SPL_FIT_IMAGE_MULTIPLE=1
CONFIG_SPL_MTD_SUPPORT=y
CONFIG_SPL_ENVF=y
CONFIG_SPL_ENV_PARTITION=y
CONFIG_SPL_OF_CONTROL=y
CONFIG_ROCKCHIP_SFC_IOMUX=y
```

SPL 的启动顺序来自 U-Boot 自己的
`sysdrv/source/uboot/u-boot/arch/arm/dts/rv1106-u-boot.dtsi`：

```dts
chosen {
	stdout-path = &uart2;
	u-boot,spl-boot-order = &sdmmc, &spi_nor, &spi_nand, &emmc;
};
```

即依次尝试：

```text
SD 卡 → SPI NOR → SPI NAND → eMMC
```

当前板子没有 SD/NOR/eMMC 启动介质，最终从 **SPI NAND** 启动。SPL 通过
`envf` 读取 `env` 分区里的 `mtdparts`，找到 `uboot` 分区并加载 `uboot.img`。

## 3. U-Boot 的设备树

当前配置：

```config
CONFIG_DEFAULT_DEVICE_TREE="rv1106-evb"
CONFIG_OF_LIST="rv1106-evb"
CONFIG_SYS_CONFIG_NAME="evb_rv1106"
CONFIG_USING_KERNEL_DTB_V2=y
```

### 3.1 U-Boot 自己的 DTB

当前使用 vendor EVB 设备树：

```text
sysdrv/source/uboot/u-boot/arch/arm/dts/rv1106-evb.dts
sysdrv/source/uboot/u-boot/arch/arm/dts/rv1106-u-boot.dtsi
```

反编译 `u-boot.dtb` 可见：

```text
model = "Rockchip RV1106 EVB Board";
compatible = "rockchip,rv1106-evb", "rockchip,rv1106";
stdout-path = "/serial@ff4c0000";    # UART2，115200
```

U-Boot 的 `rv1106-u-boot.dtsi` 中包含：

- SFC 节点 `spi@ffac0000`，`spi_nand: flash@0`（SPI NAND 80MHz），
  `spi_nor: flash@1`（SPI NOR 100MHz）；
- `sdmmc` / `emmc`；
- SARADC 和 `adc-keys`；
- USB2 PHY、secure OTP、hw-decompress 等节点。

项目目录里还有：

```text
project/boards/rv1106/common/uboot/dts/rv1106-luckfox-spi-nand-tb.dts
project/boards/rv1106/common/uboot/dts/rv1106-luckfox-emmc-tb.dts
project/boards/rv1106/common/uboot/dts/rv1106-luckfox.dts
```

但它们被其他 U-Boot defconfig 引用（例如
`luckfox_rv1106_spi_nand_tb_defconfig` 的 `rv1106-luckfox-spi-nand-tb`），
当前 Pro Max UVC target 的 `luckfox_rv1106_uboot_defconfig` 使用的是 vendor
`rv1106-evb`，**不是**这些 `rv1106-luckfox*.dts`，也不是 Linux 板级
`rv1106g-luckfox-pico-pro-max.dts`。

> 注意：U-Boot 设备树里 SPI NAND 频率写的是 80MHz，而 Linux 板级 DTS 里是
> 50MHz + `rockchip,sfc-no-dma`；两份设备树分别服务不同阶段，排查启动/日志时
> 不要混用。

### 3.2 U-Boot 读取内核 DTB

因为开启了 `CONFIG_USING_KERNEL_DTB_V2=y`，`board_init()` 会调用
`init_kernel_dtb()`：

1. 从 `boot.img` FIT 的 `resource` 镜像里读取 `rk-kernel.dtb`；
2. 校验 DTB 根节点 `compatible` 与当前平台匹配；
3. 将 U-Boot 的 live device tree 切换为内核板级 DTB。

因此 U-Boot 后期设备模型和 **`/chosen/bootargs` 的静态部分**来自 Linux 板级
DTB；U-Boot 自带的 `u-boot.dtb` 主要负责早期启动和 U-Boot 专属设备。

`resource.img` 中的条目可用 `strings` 看到：

```text
RSCE
ENTRrk-kernel.dtb
ENTRlogo.bmp
ENTRlogo_kernel.bmp
```

## 4. 当前启用/禁用的功能

### 4.1 启用

- ARMv7、RV1106、SPL/TPL config、OF_CONTROL / OF_LIVE；
- SFC、SPI NAND、SPI NOR、MTD block / MTD 分区；
- MMC/SD、Partition、FAT；
- `envf` 环境变量加载（从 `env` 分区读取指定变量）；
- UART2 控制台，`CONFIG_BAUDRATE=115200`，`CONFIG_BOOTDELAY=0`；
- SARADC / ADC_KEY / 热键；
- 硬件加密基础：RSA、SHA256、RNG、hardware crypto（但未开启 FIT 签名校验）；
- GMAC/RK630 PHY，以及 `dhcp`、`ping`、`tftp`、`tftpboot` 等网络命令；
- FIT/Android boot image、`bootm`、`bootz`、`boot_fit`；
- `CONFIG_ROCKCHIP_SFC_IOMUX=y`：`rv1106.c` 中显式写 SFC IOC 引脚复用；
- `CONFIG_ROCKCHIP_SET_SN=y`、`CONFIG_ROCKCHIP_SET_ETHADDR=y`。

### 4.2 未启用

- `CONFIG_USB`、`CONFIG_CMD_USB`、`CONFIG_CMD_ROCKUSB`；
- 视频/显示/logo：`CONFIG_VIDEO`、`CONFIG_DRM` 等未启用；
- I2C、PMIC、regulator、PWM；
- `CONFIG_FIT_SIGNATURE`、`CONFIG_ANDROID_AVB`；
- `CONFIG_LUCKFOX_EXECUTE_CMD`。

所以 U-Boot 阶段不会操作 LCD、HD44780、PCF8574、背光，也不会显示 logo；屏幕
全部在内核启动后由 Linux 驱动接管。

## 5. 环境变量与 `env.img`

当前 U-Boot 环境配置：

```config
CONFIG_ENV_IS_NOWHERE=y
CONFIG_ENVF=y
CONFIG_ENVF_LIST="blkdevparts mtdparts sys_bootargs app reserved ipaddr serverip netmask gatewayip ethaddr"
CONFIG_ENV_NAND_SIZE=0x40000
CONFIG_ENV_PARTITION=y
CONFIG_SPL_ENV_PARTITION=y
```

机制：

1. U-Boot 先使用编译进二进制的默认环境（`bootcmd`、`bootdelay=0`、内存地址等）；
2. 初始化启动介质后，`envf` 从启动介质偏移 0、大小 256KB（`0x40000`）读取
   `env` 分区；
3. 只导入 `ENVF_LIST` 中列出的变量，不导入任意变量；
4. `env.img` 是主机侧每次构建 `firmware` 时由 BoardConfig 分区表和
   `partitions.sh` 生成的，不是普通 U-Boot `saveenv` 的任意变量存储。

当前 `env.img` 内容（`strings output/image/env.img`）：

```text
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
sys_bootargs= ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs rk_dma_heap_cma=66M
```

对应分区：

```text
mtd0  env       256K   @ 0
mtd1  idblock   256K   @ 256K
mtd2  uboot     512K   @ 512K
mtd3  boot      4M     @ 1M
mtd4  oem       30M    @ 5M
mtd5  userdata  10M    @ 35M
mtd6  rootfs    210M   @ 45M
```

`mtdparts` 由 U-Boot 导入后映射出 `mtd0..mtd6`；`sys_bootargs` 在启动内核前
被追加到 `bootargs`。

### 5.1 默认环境关键项

```text
bootcmd=boot_fit;boot_android ${devtype} ${devnum};
bootdelay=0
baudrate=115200
kernel_addr_r=0x00008000
fdt_addr_r=0x00c00000
ramdisk_addr_r=0x000e0000
scriptaddr=0x00b00000
```

`rkimg_bootdev` 脚本会按顺序检测启动介质：

```text
SD 卡 (mmc1)
→ eMMC/其他 mmc
→ mtd_blk
→ rknand
→ rksfc (SPI NAND / SPI NOR)
→ ramdisk
```

当前板子选择的是 MTD/SPI NAND 路径，所以启动参数里出现：

```text
storagemedia=mtd androidboot.storagemedia=mtd androidboot.mode=normal
```

## 6. U-Boot 运行时实际执行的动作

### 6.1 `board_init`

`arch/arm/mach-rockchip/board.c` 中大致依次执行：

1. `board_debug_init()`：初始化调试串口/检查串口热键；
2. `init_kernel_dtb()`：从 `resource.img` 读取 `rk-kernel.dtb` 并切换 live DT；
3. `early_download()`：必要时写 BootROM download 标记；
4. `clks_probe()`、外设驱动初始化；
5. 继续进入后续 common board init / 环境加载流程。

### 6.2 `board_late_init`

实际执行（与本板相关的部分）：

1. `rockchip_set_ethaddr()` / `rockchip_set_serialno()`：根据 OTP/CPUID 设置
   `ethaddr`、`serial#` 等；
2. `setup_download_mode()`：检测 ADC 按键/热键；检测到下载键时调用 `download`；
3. `scan_run_cmd()`：当前 `CONFIG_ROCKCHIP_CMD="sd_update -"`，因为后缀是 `-`，
   **每次启动都会尝试执行 `sd_update`**：
   - 在 `mmc 1`（SD 卡）上查找 `sd_update.txt`；
   - 找到则以 U-Boot script 执行，用于 SD 卡自动升级；
   - 没有 SD 卡/文件时只是失败返回，无副作用；
4. `setup_boot_mode()`：读取 `CONFIG_ROCKCHIP_BOOT_MODE_REG = 0xff020200`：
   - `normal`：正常启动；
   - `loader`：打印 `enter Rockusb!`，走 `download`；
   - `recovery` / `ums` / `charging` / `fastboot` 等分支；
5. `env_fixup()`、`cmdline_handle()`；
6. 自动执行 `bootcmd`。

Linux 下 `rk-reboot loader` 写的就是 `0xff020200`，U-Boot 看到
`BOOT_LOADER` 后进入 `download`。但当前 U-Boot 没编 USB/rockusb，`download`
会打印 fallback 并执行 `rbrom` 回到 BootROM，最终枚举为：

```text
2207:110c  Mode=Maskrom
```

按住 BOOT 键上电时也会走同类下载入口。

### 6.3 `boot_fit` 启动内核

`bootcmd` 首先执行：

```text
boot_fit
```

它从 `boot` 分区读取 FIT 镜像 `boot.img`：

```text
output/image/boot.img
 ├─ fdt       Linux kernel DTB（板级 DTS 编译）
 ├─ kernel    zImage
 └─ resource  resource.img（rk-kernel.dtb、logo.bmp、logo_kernel.bmp）
```

流程：

1. 读取 FIT header，检查 FIT 格式（当前 `boot.img` 为 external-data FIT，
   FDT header 大小约 1536 字节）；
2. 按环境变量地址把 `fdt`/`kernel`/`resource` 分配到 RAM；
3. 设置 `bootm-no-reloc=y`；
4. 调用 `bootm` 启动 ARM zImage；
5. 启动前调用 `board_fdt_chosen_bootargs()` 合并启动参数；
6. 如果 `boot_fit` 失败，则执行后备的：

```text
boot_android ${devtype} ${devnum}
```

当前实际走的是 `boot_fit`，不是 Android boot image。

## 7. 最终 `/proc/cmdline` 的来源

板端实测：

```text
user_debug=31
storagemedia=mtd androidboot.storagemedia=mtd androidboot.mode=normal
rootwait earlycon=uart8250,mmio32,0xff4c0000 console=ttyFIQ0
snd_soc_core.prealloc_buffer_size_kbytes=16 coherent_pool=0 log_buf_len=1M
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs rk_dma_heap_cma=66M
androidboot.fwver=uboot-12/25/2026
```

各部分来源：

| 参数 | 来源 |
| --- | --- |
| `user_debug=31` | 内核内置 `CONFIG_CMDLINE="user_debug=31"` + `CONFIG_CMDLINE_EXTEND` |
| `storagemedia=... androidboot.mode=normal` | U-Boot `get_bootdev_type()` |
| `rootwait earlycon=... console=ttyFIQ0 snd_soc... coherent_pool=0 log_buf_len=1M` | Linux 内核板级 DTB 的 `/chosen/bootargs`；U-Boot 从 `resource.img` 读取后通过 `bootargs_add_dtb_dtbo()` 追加 |
| `mtdparts=...` | `env` 分区中的 `mtdparts`，经 `bootargs_add_partition()` 追加 |
| `ubi.mtd=6 root=... rootfstype=... rk_dma_heap_cma=66M` | `env` 分区中的 `sys_bootargs`，同上追加 |
| `androidboot.fwver=uboot-12/25/2026` | `bootargs_add_fwver()` 使用 U-Boot 构建日期生成 |

合并函数在：

```text
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/board.c
  board_fdt_chosen_bootargs()
  bootargs_add_dtb_dtbo()
  bootargs_add_partition()
  bootargs_add_fwver()
```

注意：

- U-Boot 先追加内核 DTB 里的静态 `bootargs`，再追加分区/环境参数；
- `log_buf_len=1M` 写在内核板级 DTS 的 `chosen/bootargs`，所以修改它只需
  `./build.sh dtb` + `./build.sh firmware`，不需要重编 U-Boot；
- `root=`/`rootfstype=` 来自 `env.img` 的 `sys_bootargs`，由 BoardConfig 分区
  配置生成，不应硬编码在内核 DTB 的 `bootargs` 中。

## 8. 烧写/恢复相关实测

- 板子正常运行时，`project/scripts/debug/enter-loader.sh --wait` 通过 SSH
  让系统 `rk-reboot loader`，重启后 U-Boot/系统进入 BootROM Maskrom：
  `2207:110c`，`upgrade_tool ld` 显示 `Mode=Maskrom`。
- `./rkflash.sh update` 使用 `upgrade_tool uf update.img`，整包包含
  loader/IDB/env/uboot/boot/oem/userdata/rootfs，从 Maskrom 可直接烧写。
- 裸 Maskrom 下直接执行 `./rkflash.sh boot`（只调用 `upgrade_tool di -b`）
  曾失败，日志：

  ```text
  Error:get_parameter_device->Fail to readlba on checking gpt or parameter,err=-3
  parameter is invalid,please check!
  ```

  原因是此时没有加载 loader/parameter，`di` 无法定位分区。先用：

  ```bash
  tools/linux/Linux_Upgrade_Tool/upgrade_tool db output/image/download.bin
  ```

  下载 loader 后 `di` 才可以工作；但 SPI NAND 上单分区 `di -b` 不如整包
  `uf update.img` 可靠，恢复时优先使用完整 `update.img`。
- U-Boot 默认没有 USB/rockusb 栈；`upgrade_tool`/`rkflash.sh` 实际通信的是
  BootROM 的 Maskrom 或由 BootROM 加载的 loader，不是 U-Boot 内的 USB gadget。

## 9. 修改 U-Boot 的入口

### 9.1 配置

- base defconfig：

```text
project/boards/rv1106/common/uboot/defconfigs/luckfox_rv1106_uboot_defconfig
```

- 当前 fragment：

```text
project/boards/rv1106/common/uboot/config/rk-sfc.config
```

当前只有 `CONFIG_ROCKCHIP_SFC_IOMUX=y`。建议新增/修改项目 board fragment，
不要直接改 `sysdrv/source/uboot/u-boot`。

### 9.2 源码 patch

```text
project/patches/uboot/2017.09/
```

目前目录内只有 README，没有项目 patch。

### 9.3 U-Boot 设备树

当前使用 vendor `rv1106-evb.dts`。若需要定制 U-Boot 启动早期 DTS：

- 在 `project/boards/rv1106/common/uboot/dts/` 放置与 `CONFIG_DEFAULT_DEVICE_TREE`
  同名的 DTS；
- 或通过项目配置覆盖 `CONFIG_DEFAULT_DEVICE_TREE`；
- 不要直接修改 vendor `sysdrv/source/uboot/u-boot/arch/arm/dts/`。

`sysdrv/mk/uboot.mk` 会搜索 `UBOOT_DTS_DIRS` 中是否存在与默认设备树同名的 `.dts`，
存在时用 `project/scripts/build-dtb.sh uboot` 外部编译并传 `EXT_DTB=` 给 U-Boot 构建。

### 9.4 构建与产出

```bash
./build.sh uboot
./build.sh firmware
```

输出：

```text
output/boards/pro-max-nand-uvc/image/uboot.img
output/boards/pro-max-nand-uvc/image/idblock.img
output/boards/pro-max-nand-uvc/image/download.bin
output/boards/pro-max-nand-uvc/build/out/stamps/uboot.stamp
```

完整烧写：

```bash
./project/scripts/debug/enter-loader.sh --wait
./rkflash.sh update
```

### 9.5 U-Boot 调试串口

- 控制台：UART2（`/serial@ff4c0000`，物理调试串口）
- 波特率：`115200 8N1`
- `CONFIG_BOOTDELAY=0`，默认无等待直接启动；
- 要查看 U-Boot 的完整启动日志（`Bootdev`、`sys_bootargs`、`bootargs(merged)`、
  `androidboot.fwver` 等）需要连接调试串口；Linux 的 `dmesg` 看不到 U-Boot 阶段日志。

## 10. 后续可优化/排查点

1. **确认是否需要每次启动都跑 `sd_update`**：当前 `CONFIG_ROCKCHIP_CMD="sd_update -"`
   会无条件扫描 SD 卡并尝试 `sd_update.txt`；无 SD 卡时虽有失败返回，但会增加
   MMC 探测/等待。若不需要 SD 自动升级，可通过配置关闭或改成热键触发。
2. **确认 U-Boot 是否有必要保留 GMAC/TFTP 网络栈**：目前编译了但默认 `bootcmd`
   不使用；若需要网络恢复可利用，否则可裁剪体积。
3. **修改 U-Boot DTS 时的注意点**：U-Boot 当前用 vendor EVB DTS，而后期又切换到内核
   `resource.img` 里的 `rk-kernel.dtb`；修改某个外设前要确认它属于早期 U-Boot DTB
   还是后期内核 DTB。
4. **调试串口**：U-Boot 日志只有 UART2 可见；屏幕/`dmesg` 无法替代。
5. **烧写方式**：修改 `uboot.img`/`idblock.img` 后强烈建议整包 `update.img` 烧写，
   避免只写单个分区导致 env/idblock/uboot 不一致。

## 11. 关键源码位置

```text
project/boards/rv1106/common/uboot/defconfigs/luckfox_rv1106_uboot_defconfig
project/boards/rv1106/common/uboot/config/rk-sfc.config
project/patches/uboot/2017.09/

sysdrv/mk/uboot.mk
sysdrv/source/uboot/u-boot/make.sh
sysdrv/source/uboot/u-boot/scripts/spl.sh
sysdrv/source/uboot/u-boot/scripts/fit.sh
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/board.c
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/boot_rkimg.c
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/boot_mode.c
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/kernel_dtb.c
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/resource_img.c
sysdrv/source/uboot/u-boot/arch/arm/mach-rockchip/rv1106/rv1106.c
sysdrv/source/uboot/u-boot/cmd/bootfit.c
sysdrv/source/uboot/u-boot/cmd/script_update.c
sysdrv/source/uboot/u-boot/env/envf.c
sysdrv/source/uboot/u-boot/common/spl/spl_mtd_blk.c
sysdrv/source/uboot/u-boot/arch/arm/dts/rv1106-evb.dts
sysdrv/source/uboot/u-boot/arch/arm/dts/rv1106-u-boot.dtsi
sysdrv/source/uboot/rkbin/RKBOOT/RV1106MINIALL.ini
```

相关资料：

- [编译流程详解](../reference/build-flow.md)（U-Boot 构建阶段与产物）
- [修改设备树](../customization/device-tree.md)（内核 DTB 的 `/chosen/bootargs`）
- [编译与烧写](../getting-started/build-and-flash.md)（镜像与烧写）
- [在线调试与更新](../getting-started/debug-update.md)（进入 Loader/Maskrom、烧写）
