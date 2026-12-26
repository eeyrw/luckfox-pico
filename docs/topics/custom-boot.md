# 自定义 Bootloader、FIT 与直接启动 Linux 调研

> **适用范围（2026-12-26 实测）**：LuckFox Pico Pro Max（RV1106G3 / SPI NAND /
> Buildroot / UVC），vendor U-Boot `2017.09`。本文记录：
>
> 1. `project/custom-boot/` 最小样例与全部硬编码项来源；
> 2. BootROM / SPL / U-Boot / Linux 各层打包格式边界；
> 3. FIT 体系的设计初衷与取舍；
> 4. BOOT 或 SPL 直接启动 Linux 的方法，以及 vendor Thunder Boot 的具体用法；
> 5. 上板验证与恢复记录。

## 1. 结论速览

| 主题 | 结论 |
| --- | --- |
| `custom-boot` 样例 | 保留 vendor SPL，只替换 U-Boot proper；已验证 SPL 能通过 FIT 加载并运行样例 |
| 样例当前能力 | UART2 输出、交互命令、`brom` 进入 Maskrom；**尚未加载 Linux** |
| BootROM 约束 | 第一级 SPI NAND 启动镜像仍必须是 Rockchip 合法 IDBlock（如 `idblock.img`） |
| FIT | U-Boot 生态的多镜像容器，不是 BootROM/ARM/Rockchip 硬件要求 |
| `update.img` | Rockchip 整包容器（`RKFW` + `RKAF`），**不是 FIT 格式**，内部镜像可为任意字节 |
| 直接启动 Linux | BOOT 或 SPL 都可以直接加载 zImage + DTB 并跳转，不必经过 U-Boot |
| vendor Thunder Boot | BSP 已有 `CONFIG_SPL_KERNEL_BOOT` 支持，现有参考 target 为 `pro-max-nand-fastboot` |
| 恢复路径 | `brom` -> Maskrom -> 整包 `./rkflash.sh update` 最可靠；`upgrade_tool di -u` 在 SPI NAND 上不可靠 |

当前启动链：

```text
BootROM
  -> SPI NAND idblock.img（rkbin DDR init + vendor SPL）
  -> uboot.img（FIT：U-Boot proper + U-Boot DTB）
  -> U-Boot proper
  -> boot.img（FIT：fdt + zImage + resource）
  -> Linux
```

样例链路：

```text
BootROM -> idblock.img -> vendor SPL -> uboot.img(FIT) -> custom-boot(0x00200000)
```

目标演进链路：

```text
BootROM -> idblock.img(DDR + 自写 SPL)
  -> 自写 BOOT 或 SPL 直接加载 zImage + DTB
  -> Linux
```

## 2. 当前镜像与分区

| 文件 | 大小 | 内容/作用 |
| --- | ---: | --- |
| `output/image/idblock.img` | 188416 | BootROM/SPI NAND 第一级启动镜像，头部 `RKNS`，内含 rkbin DDR 固件 + SPL |
| `output/image/download.bin` | 268736 | USB Maskrom / `upgrade_tool db` 使用的 loader，头部 `LDR ` |
| `output/image/uboot.img` | 262144 | FIT：U-Boot proper（LZMA）+ U-Boot DTB |
| `output/image/boot.img` | 3699200 | FIT：板级 DTB + zImage + resource（`rk-kernel.dtb`、logo） |
| `output/image/update.img` | 75 MB 左右 | Rockchip 整包升级容器，头部 `RKFW`，内含 `RKAF` 固件包 |
| `output/image/rootfs.img` | 48 MB 左右 | UBI/UBIFS rootfs 镜像 |

当前分区（来自 `/proc/mtd` 和 `env.img` 的 `mtdparts`）：

```text
mtd0  env       256K   @ 0
mtd1  idblock   256K   @ 256K
mtd2  uboot     512K   @ 512K
mtd3  boot      4M     @ 1M
mtd4  oem       30M    @ 5M
mtd5  userdata  10M    @ 35M
mtd6  rootfs    210M   @ 45M
```

完整 `mtdparts`：

```text
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
```

## 3. custom-boot 最小样例

### 3.1 文件组成与命令

位置：`project/custom-boot/`

| 文件 | 作用 |
| --- | --- |
| `start.S` | 异常向量表、设置栈、清 BSS、设置 VBAR、跳转 `main` |
| `main.c` | 启动横幅、交互命令、进入 Maskrom、复位 |
| `uart.c` / `uart.h` | 硬编码 UART2 `0xff4c0000`，115200 8N1 |
| `link.ld` | 固定链接地址 `0x00200000` |
| `boot.its` | 给 vendor SPL 使用的 FIT 描述 |
| `fdt.dts` | 满足 SPL FIT 协议的占位 FDT |
| `Makefile` | 生成 `uboot.img`（256 KiB） |
| `README.md` | 构建、上板、恢复步骤 |

串口命令：

| 命令 | 作用 |
| --- | --- |
| `h` / `help` | 帮助 |
| `i` / `info` | 打印加载地址、UART、boot mode、构建时间 |
| `x` / `dump` | 打印 `0x00200000` 前 8 个字 |
| `b` / `brom` | 写 `BOOT_BROM_DOWNLOAD` 并复位，进入 BootROM/Maskrom |
| `r` / `reset` | 正常复位，重新由 SPL 加载样例 |

### 3.2 硬编码项总表

| 硬编码项 | 值 | 原始语义 / 来源 |
| --- | --- | --- |
| 镜像加载/入口/链接地址 | `0x00200000` | `rv1106_common.h` 的 `CONFIG_SYS_TEXT_BASE`、原厂 FIT 的 `load` |
| 样例栈顶 | `0x003ff000` | 参考 `CONFIG_SYS_INIT_SP_ADDR=0x00400000` 的布局选择 |
| UART2 基址 | `0xff4c0000` | `rv1106.dtsi` 的 `serial@ff4c0000` / 内核 `earlycon` |
| UART 寄存器步长、宽度 | `reg-shift=2`、`reg-io-width=4` | `snps,dw-apb-uart` 属性，即 `base + (n << 2)`，32 位访问 |
| UART 时钟 | `24000000 Hz` | `uart2` 节点 `clock-frequency = <24000000>` |
| 波特率分频 | `DLL=13, DLH=0` | `CONFIG_BAUDRATE=115200` + 24 MHz UART 时钟 |
| boot mode 寄存器 | `0xff020200` | `CONFIG_ROCKCHIP_BOOT_MODE_REG` / GRF `reboot_mode` offset `0x20200` |
| 进入 BootROM 下载 | `0xef08a53c` | `boot_mode.h` 的 `BOOT_BROM_DOWNLOAD` |
| 正常启动模式 | `0x5242c300` | `boot_mode.h` 的 `BOOT_NORMAL` |
| 冷复位寄存器 | `0xff3b0c08` | `cru@ff3a0000` + `offsetof(struct rv1106_cru, glb_srst_fst)` |
| 冷复位 magic | `0xfdb9` | `sysreset_rockchip.c` 的 `SYSRESET_COLD` 值 |
| FIT 协议字段 | `loadables`/`fdt`/`os="U-Boot"` | `common/spl/spl_fit.c` 的加载协议 |

### 3.3 加载/入口/链接地址：`0x00200000`

出现在：

- `project/custom-boot/link.ld`：`. = 0x00200000;`
- `project/custom-boot/boot.its`：`load = <0x00200000>; entry = <0x00200000>;`
- 串口日志：`Jumping to U-Boot(0x00200000)`

原始来源：`sysdrv/source/uboot/u-boot/include/configs/rv1106_common.h`：

```c
#ifdef CONFIG_SUPPORT_USBPLUG
#define CONFIG_SYS_TEXT_BASE    0x00000000
#else
#define CONFIG_SYS_TEXT_BASE    0x00200000
#endif
```

当前不是 USB plug 配置，所以 `CONFIG_SYS_TEXT_BASE=0x00200000`。原厂 FIT 模板
`arch/arm/mach-rockchip/u-boot.its` 也使用 `load = <0x00200000>;`。

SPL 逻辑（`common/spl/spl_fit.c`）：

1. `spl_fit_load_blob()` 把 FIT 临时加载到 `CONFIG_SYS_TEXT_BASE` 以下；
2. `spl_load_fit_image()` 读取镜像节点的 `load` 属性，把 payload 复制/解压到该地址；
3. 入口来自 `entry` 属性；如果缺失或为 0，回退到 `load_addr`（原厂 FIT 的
   `entry` 就是空的）；
4. `jump_to_image_no_args()` 直接跳转，不传参数。

因此链接地址、FIT `load`、`entry` 都写 `0x00200000`；`entry` 可省略。

### 3.4 栈顶：`0x003ff000`

`rv1106_common.h`：

```c
#define CONFIG_SYS_INIT_SP_ADDR 0x00400000
#define CONFIG_SYS_SDRAM_BASE   0
#define SDRAM_MAX_SIZE          0xff000000
```

原厂 U-Boot 使用 4 MiB 作为初始栈顶。样例 payload 位于 `0x00200000`，SPL
附加的占位 FDT 位于 `0x200000 + payload_size`，实测 `0x002007dc`。因此栈设在
`0x003ff000`：

- 位于 4 MiB 栈区附近；
- 与 payload/FDT 留出接近 2 MiB；
- 不与代码/数据重叠。

这是人为布局，不是硬件寄存器。后续 payload 变大或加载 kernel/DTB 时需要重新规划。

### 3.5 UART2：`0xff4c0000`、115200 与 16550 寄存器

设备树（内核与 U-Boot 基本一致）：

```dts
uart2: serial@ff4c0000 {
    compatible = "rockchip,rv1106-uart", "snps,dw-apb-uart";
    reg = <0xff4c0000 0x100>;
    reg-shift = <2>;
    reg-io-width = <4>;
    clock-frequency = <24000000>;
    clocks = <&cru SCLK_UART2>, <&cru PCLK_UART2>;
    pinctrl-0 = <&uart2m1_xfer>;
};
```

相关参数来源：

- 内核 bootargs：`earlycon=uart8250,mmio32,0xff4c0000 console=ttyFIQ0`
- U-Boot `.config`：`CONFIG_BAUDRATE=115200`、`CONFIG_DEBUG_UART_BASE=0xff4c0000`
- 内核 `fiq_debugger`：`rockchip,serial-id = <2>`、`rockchip,baudrate = <115200>`

波特率计算：

```text
divisor = 24,000,000 / (16 × 115,200) ≈ 13.02
取 DLL=13, DLH=0
实际波特率 = 24,000,000 / (16 × 13) ≈ 115,384.6 Hz（误差约 0.16%）
```

寄存器布局为标准 8250/16550，寄存器编号乘 4：

| 编号 | 名称 | 样例用途 |
| --- | --- | --- |
| 0 | RBR/THR/DLL | 收发数据 / 分频低字节 |
| 1 | IER/DLH | 中断使能 / 分频高字节 |
| 2 | FCR/IIR | `0x07` 使能并清空 FIFO |
| 3 | LCR | `0x83`（DLAB+8N1）→ `0x03`（8N1） |
| 5 | LSR | bit5 `0x20` THRE；bit0 `0x01` DR |

板端实测一致：`DLL=0x0D, DLH=0, LCR=0x03, LSR=0x60`。

引脚复用和 UART 时钟依赖 SPL 已完成，样例只重配 UART 寄存器：

- `uart2m1_xfer`：TX=`GPIO1_B2`，RX=`GPIO1_B3`
- `/usr/bin/luckfox-config`：`FIQtty_TX=GPIO1_B2`、`FIQtty_RX=GPIO1_B3`
- 板端复用寄存器 `0xFF538008 = 0x00002200`（UART2_M1）

后续若去掉 vendor SPL，需要自己初始化 GRF 引脚复用和 CRU 时钟。

### 3.6 boot mode 寄存器：`0xff020200`

地址来源：

- U-Boot `.config`：`CONFIG_ROCKCHIP_BOOT_MODE_REG=0xff020200`
- 设备树 GRF：`grf@ff000000`，`reboot_mode` 的 `offset = <0x20200>`，
  即 `0xff000000 + 0x20200 = 0xff020200`

`boot_mode.h`：

```c
#define REBOOT_FLAG         0x5242C300
#define BOOT_NORMAL         (REBOOT_FLAG + 0)  /* 0x5242c300 */
#define BOOT_LOADER         (REBOOT_FLAG + 1)  /* 0x5242c301 */
#define BOOT_BROM_DOWNLOAD  0xEF08A53C
```

语义区别：

- `0x5242c301`：普通 loader rockusb mode；
- `0xef08a53c`：回到 BootROM 下载/Maskrom 的特殊标志，对应原厂 `cmd/boot.c`
  的 `rbrom` 命令。

注意 BootROM 本身不检查该寄存器：应用写标志后复位，BootROM 正常启动 SPL，
SPL 最早期的 `save_boot_params()` -> `check_back_to_brom_dnl_flag()` 发现标志，
再跳回 BootROM USB 下载模式（出处 `arch/arm/mach-rockchip/bootrom.c`）。

实测在 `cboot>` 输入 `b` 后主机出现：

```text
Bus 003 Device 009: ID 2207:110c Fuzhou Rockchip Electronics Company
```

### 3.7 复位寄存器：`0xff3b0c08` 与 `0xfdb9`

`drivers/sysreset/sysreset_rockchip.c`：

```c
case SYSRESET_WARM:
#ifdef CONFIG_ARM64
    writel(0xfdb9, cru_base + offset->glb_srst_fst_value);
#else
    writel(0xeca8, cru_base + offset->glb_srst_snd_value);
#endif
    break;
case SYSRESET_COLD:
    writel(0xfdb9, cru_base + offset->glb_srst_fst_value);
    break;
```

样例采用冷复位，写 `0xfdb9`。

地址推导：

1. 设备树 `cru: clock-controller@ff3a0000`，基址 `0xff3a0000`；
2. `clk_rv1106.c` 使用 `offsetof(struct rv1106_cru, glb_srst_fst)`；
3. 按 `cru_rv1106.h` 结构体累计，`glb_srst_fst` 偏移为 `0x10c08`：

```text
glb_srst_fst = 0xff3a0000 + 0x10c08 = 0xff3b0c08
glb_srst_snd = 0xff3a0000 + 0x10c0c = 0xff3b0c0c
glb_rst_con  = 0xff3a0000 + 0x10c10 = 0xff3b0c10
```

与 `rv1106.c` 的 `CRU_BASE=0xff3b0000`、`CRU_GLB_RST_CON=0x0c10` 一致。
所以 `do_reset()` 就是写 boot mode 寄存器后向 `0xff3b0c08` 写 `0xfdb9`。

### 3.8 FIT 的 `loadables`、`os = "U-Boot"` 和占位 FDT

`project/custom-boot/boot.its` 关键部分：

```dts
images {
    custom-boot {
        data = /incbin/("custom-boot.bin");
        type = "standalone";
        arch = "arm";
        os = "U-Boot";
        compression = "none";
        load = <0x00200000>;
        entry = <0x00200000>;
        hash { algo = "sha256"; };
    };
    fdt {
        data = /incbin/("fdt.dtb");
        type = "flat_dt";
        arch = "arm";
        compression = "none";
        hash { algo = "sha256"; };
    };
};

configurations {
    default = "conf";
    conf {
        description = "custom-boot";
        loadables = "custom-boot";
        fdt = "fdt";
    };
};
```

`common/spl/spl_fit.c` 的要求：

1. `fit_find_config_node()` 找默认配置 `conf`；
2. `loadables` 属性找到镜像 `custom-boot`；
3. 读取 `os` 得到 `IH_OS_U_BOOT`；
4. 因为 OS 是 U-Boot，调用 `spl_fit_append_fdt()`，要求配置里有 `fdt` 属性，
   于是再加载占位 FDT 到 payload 后面；
5. `fit_image_verify_with_data()` 校验 `hash`。

细节：

- 当前 `# CONFIG_SPL_FIT_SIGNATURE is not set`，只需 `hash`，不需 `signature`，
  启动日志打印 `## Verified-boot: 0`；
- 占位 FDT 仅用于通过 SPL 的 U-Boot 镜像路径，样例不读取它；SPL 的
  `jump_to_image_no_args()` 不传 FDT 地址；
- 占位 FDT 实际加载地址 `0x00200000 + 2012 = 0x002007dc`；
- `type/arch/os/compression` 沿用原厂 `uboot.img` 结构，仅去掉 LZMA 和 RSA 签名；
- 原厂 `uboot.img` 256 KiB，分区 512 KiB；样例补齐到 256 KiB 保持流程一致，
  FIT 本体约 4 KiB。

## 4. 打包格式边界

### 4.1 各层是否必须保留

| 层次 | 当前格式 | 自写后是否必须保留 | 原因 |
| --- | --- | --- | --- |
| BootROM 加载第一级 | `idblock.img` / Rockchip IDBlock | **必须兼容** | RV1106 BootROM 只认固定启动格式，不认 FIT |
| SPL 加载 BOOT | `uboot.img`（FIT） | **不需要** | vendor SPL 自己选择的解析格式 |
| BOOT 加载内核 | `boot.img`（FIT：kernel + dtb + resource） | **不需要** | Linux 只要求 ARM zImage + DTB 约定 |
| Maskrom/整包烧写 | `update.img`、`download.bin`、分区表 | 取决于是否继续用 Rockchip 工具 | 由 BootROM USB 协议和 `upgrade_tool` 约束 |

### 4.2 BootROM 层：IDBlock 仍然受约束

`idblock.img` 由 `boot_merger` / `mkimage -T rksd` 把 rkbin DDR 初始化固件和
SPL 打包而成，头部 `RKNS`。BootROM 不解析 FIT。

自写 SPL 最实际的方式：

- 继续复用 rkbin DDR 初始化固件；
- 继续用 `boot_merger` / `mkimage -T rksd` 生成合法 IDBlock；
- 只替换其中的 `u-boot-spl.bin`。

完全逆向 IDBlock 头和 DDR 参数工作量远大于写 SPL 本身，不建议作为第一阶段目标。

`download.bin` 是 `LDR ` 格式，用于 BootROM USB 下载模式 / `upgrade_tool db`，
与 SPI NAND 启动的 `idblock.img` 用途不同。

### 4.3 SPL 之后：可以脱离 FIT

vendor SPL 要求 `uboot.img` 中有：

```dts
loadables = "custom-boot";
fdt = "fdt";
os = "U-Boot";
hash { algo = "sha256"; };
```

这是因为 SPL 编译了 `CONFIG_SPL_LOAD_FIT=y`，不是 BootROM 要求。

自写 SPL 后可定义自己的简单容器，例如：

```c
struct boot_hdr {
    u32 magic;        /* 自定义 magic */
    u32 load_addr;
    u32 entry;
    u32 size;
    u32 crc32;        /* 或 sha256 */
    u32 version;
};
```

可以从 SPL 中去掉：

- FIT `/images`、`/configurations`、`loadables`、`fdt`、`os` 等字段；
- `uboot.img` 的 LZMA 压缩和签名节点；
- 占位 `u-boot.dtb`；
- `env.img` 的 `mtdparts` / `sys_bootargs`（可先硬编码）；
- `sd_update.txt`、U-Boot 脚本和环境变量逻辑。

也可以把读 NAND、加载 zImage/DTB 和跳转 Linux 全部放进自写 SPL，连单独的 BOOT
阶段都省掉；保留 BOOT 更利于调试、菜单、升级和失败回退。

### 4.4 BOOT 加载 Linux：遵守 ARM/Linux 约定

去掉 FIT 和 `resource.img` 后仍需：

- zImage（或符合协议的 Image）加载到内存；
- DTB 单独加载到内存，按 ARM Linux 启动协议传参；
- `bootargs` 包含 console、rootfs/UBI、`mtdparts` 等；
- 分区偏移与实际 SPI NAND 布局一致。

可使用“自定义头 + zImage + DTB”或固定偏移分别存放。Buildroot 的 UBIFS
`rootfs.img` 不需要因为 bootloader 变化而改变。详见第 6 节。

### 4.5 `update.img` 不是 FIT

`update.img` 是 Rockchip 整包容器：

```text
update.img
  ├─ RKFW 头部（rkImageMaker 生成）
  ├─ download.bin（LDR loader，Maskrom/upgrade_tool 用）
  └─ RKAF 固件包（afptool 生成）
       ├─ package-file
       └─ 分区镜像：idblock.img / uboot.img / boot.img / rootfs.img ...
```

实测：

```text
xxd -l 16 output/image/update.img   -> 头部 "RKFW"
grep -abo RKAF output/image/update.img -> 内部 RKAF 包
```

`tools/linux/Linux_Pack_Firmware/mk-update_pack.sh`：

```bash
afptool -pack $IMAGE_PATH $IMAGE_PATH/update_tmp.img
rkImageMaker -RK1106 $IMAGE_PATH/download.bin \
    $IMAGE_PATH/update_tmp.img $IMAGE_PATH/update.img -os_type:androidos
```

- 分区列表来自 `env.img` 中的 `mtdparts=`；
- `package-file` 把分区名映射到镜像文件（如 `uboot -> uboot.img`）；
- `update.img` 只是把文件按字节打包，不解析内容；
- FIT 只是因为当前 `uboot.img`/`boot.img` 恰好是 FIT，不是 `update.img` 的要求。

因此保留 Rockchip 烧写/恢复时，可以把 uboot/boot 分区镜像换成自定义格式，
`update.img` 仍可正常打包；只有 `idblock` 与 `download.bin` 仍需满足 Rockchip
第一级/loader 格式。若完全改用自定义 OTA（Linux `nandwrite`、网络/SSH、SD 卡、
自定义 recovery），甚至可以不用 `update.img`、`env.img`、`sd_update.txt`。

仍建议保留一条恢复路径：可进入的 Maskrom + 已知可用的 Rockchip loader 和整包
更新流程。实测 SPI NAND 上 `upgrade_tool di -u` 不可靠，整包 `uf` 才稳；自定义
方案若只依赖 `di` 单分区写，需要先验证回读。

### 4.6 推荐演进路线

1. 保留 rkbin DDR + `boot_merger`/`mkimage -T rksd` 生成合法 IDBlock，只替换 SPL；
2. 自写 SPL 从固定 NAND 偏移加载自定义 BOOT 镜像；
3. 自写 BOOT 加载裸 zImage + DTB，硬编码 `bootargs`，按 ARM 启动协议跳转；
4. 验通后再简化分区、去掉 `env.img`、替换升级/恢复流程；
5. 每一步都保留可回退的原始 `update.img` 或 Maskrom 恢复手段。

## 5. FIT 体系

### 5.1 初衷：解决多镜像启动与校验

FIT = **Flattened Image Tree**，是 U-Boot 的多镜像容器。之前的 legacy `uImage`
只有 64 字节头和单一 payload，存在以下问题：

1. **单文件只能装一个镜像**：kernel、DTB、initramfs、logo、ATF/OP-TEE、MCU
   firmware 要分开存放，地址/长度/压缩方式只能写在 loader 或环境变量里；
2. **多镜像启动链不统一**：kernel+ramdisk+fdt、U-Boot+DTB、多个 loadable 缺少
   统一描述；
3. **安全启动困难**：需要保证多个镜像及配置整体被校验，支持签名/回滚；
4. **通用 loader 不想写死板级布局**：元数据里带 `load`/`entry`/压缩类型并支持
   配置选择，loader 按元数据执行。

### 5.2 为什么用设备树语法

FIT 本质是 FDT 容器，复用 U-Boot 已有的 libfdt 和 `dtc`：

- `.its`（Image Tree Source）文本描述；
- 编译为 `.itb`（Image Tree Blob）；
- 结构为 `/images`、`/configurations`；
- 镜像节点支持 `data`、`load`、`entry`、`type`、`arch`、`os`、
  `compression`、`hash`、`signature`。

当前 `uboot.img`：

```text
images:
  uboot: standalone, os=U-Boot, lzma, load=0x00200000
  fdt:   U-Boot DTB
configurations:
  conf: loadables="uboot", fdt="fdt"
```

SPL 流程：找默认配置 `conf` -> `loadables` 找镜像 -> 按 `load` 加载/解压 ->
加载配置里的 `fdt` -> 校验 hash -> 跳入口。

当前 `boot.img`：

```text
images:
  fdt      -> 板级 DTB
  kernel   -> zImage
  resource -> rk-kernel.dtb + logo（multi-file）
configurations:
  conf: kernel="kernel", fdt="fdt"
```

### 5.3 FIT 解决的问题

- **多镜像统一管理**：kernel、DTB、ramdisk、U-Boot/ATF/OP-TEE/MCU firmware、
  resource/logo 等统一管理，每个镜像独立属性与压缩；
- **完整性校验**：`hash` 子节点（如 SHA256），加载前校验，对应日志
  `## Checking ... sha256 + OK`；
- **安全启动/签名**：`signature` 节点与配置级签名支持 RSA/ECDSA、OTP/
  `rollback-index` 防回滚；当前板子未开 `CONFIG_SPL_FIT_SIGNATURE`，日志
  `## Verified-boot: 0`；
- **多配置与压缩**：多个 `configurations` 按板型/平台/A-B 选择；每镜像可单独
  压缩（当前 U-Boot 用 LZMA，kernel 在 FIT 中为未压缩 zImage，DTB/resource 不压缩）。

### 5.4 代价与取舍

代价：

- SPL/U-Boot 需带 libfdt + FIT 解析代码；
- 需集成压缩、hash/加密库；
- FDT 调试比固定偏移复杂；
- `load`/`entry`、配置、签名规则错误会导致启动失败；
- 可能为加载少量文件增加几十 KB 代码。

FIT 适合多镜像、安全启动、多板型/多配置、A/B、回滚、恢复等场景。
对固定单板、自己写 loader、完全控制布局的项目，FIT 不是必需，一个简单自定义头
即可；代价是以后需要安全启动/A-B/回滚/多镜像时要重新实现这些能力。

### 5.5 对当前项目的意义

当前板子使用 FIT 的原因：

- vendor SPL 编译了 `CONFIG_SPL_LOAD_FIT=y`，所以 `uboot.img` 是 FIT；
- vendor U-Boot 使用 `boot_fit`，所以 `boot.img` 是 FIT；
- Rockchip vendor 链统一用 FIT 承载 hash、DTB、resource、loadables。

自写 SPL/BOOT 后第一级 IDBlock 仍受 BootROM 约束，SPL 之后的格式可自行选择；
不用 FIT 可以，但需自己负责完整性、版本、压缩、配置和恢复。

## 6. BOOT 直接启动 Linux

“直接启动 Linux”指不经过 U-Boot `bootm`/`boot_fit` 和 FIT 解析，loader
直接把 zImage 与 DTB 放入内存，设置 bootargs 与 CPU 寄存器后跳进内核。

### 6.1 当前内核产物与地址

实测构建产物：

```text
zImage:
  output/boards/pro-max-nand-uvc/build/work/objs_kernel/arch/arm/boot/zImage
  大小 3509600 (0x358d60)
  偏移 0x24 处 magic = 0x016f2818

DTB:
  output/boards/pro-max-nand-uvc/build/work/sysdrv/bin/board_uclibc_rv1106/rv1106g-luckfox-pico-pro-max.dtb
  大小 73835
```

当前 `boot.img` FIT 包含：

- `fdt`：上面的 DTB（hash 完全一致）；
- `kernel`：上面的 zImage（compression=none，data-size=3509600）；
- `resource`：112128 字节多文件镜像，含 `rk-kernel.dtb` 和 logo，U-Boot 阶段
  才需要，直接启动可不用。

U-Boot 环境变量（`rv1106_common.h`）：

```config
kernel_addr_r=0x00008000
fdt_addr_r=0x00c00000
ramdisk_addr_r=0x000e0000
```

`boot.img` FIT 中 kernel/fdt 的 `load` 是占位符 `0xffffff01`/`0xffffff00`，
Rockchip U-Boot 的 `fit_image_pre_process()` 会改成 `kernel_addr_r`/`fdt_addr_r`。
板端 `/proc/iomem`：

```text
00008000-006b1fff : Kernel code
006ea000-0077e4ab : Kernel data
```

### 6.2 ARM Linux 启动协议

ARM 32-bit Linux 要求：

```text
r0 = 0
r1 = machine type（DT-only 平台可传 0xffffffff，或沿用 U-Boot machid）
r2 = DTB 物理地址
```

CPU 状态：

- ARM 状态；
- SVC 模式；
- IRQ/FIQ 关闭；
- MMU 关闭；
- D-cache 关闭（I-cache 可开，最简做法都关）。

调用示意：

```c
typedef void (*kernel_entry_t)(int zero, int arch, unsigned int params);

kernel_entry_t entry = (kernel_entry_t)kernel_addr;
entry(0, 0xffffffff, dtb_addr);
```

### 6.3 地址冲突与布局

当前 `custom-boot` 链接在 `0x00200000`，zImage 大小 `0x358d60`。如果按 U-Boot
方式加载到 `0x00008000`，会覆盖 `0x00008000 ~ 0x00360d60`，其中包含 loader
所在的 `0x00200000`。U-Boot 能这样做是因为它先把自己重定位到高地址
（`Relocation Offset: 0x0fd80000`）。

两种方案：

**方案 A（推荐，最省事）：zImage 放高地址**

```text
custom-boot: 0x00200000（不动）
zImage:      0x02000000（32 MiB）
DTB:         0x00c00000（12 MiB，与 U-Boot 一致）
```

zImage 自解压后内核仍落到低地址：

```text
Kernel code 0x00008000 ~ 0x006b1fff
Kernel data 0x006ea000 ~ 0x0077e4ab
```

解压覆盖 `0x00200000` loader 和 `0x003ff000` 栈没关系，此时 CPU 已在 zImage 中。

**方案 B：沿用 U-Boot 地址**

若必须把 zImage 放 `0x8000`、DTB 放 `0xc00000`，需像 U-Boot 一样先把 loader
重定位到高内存再跳转；第一阶段没必要。

### 6.4 bootargs 必须补齐

当前 DTB `/chosen/bootargs` 静态部分：

```text
earlycon=uart8250,mmio32,0xff4c0000 console=ttyFIQ0 rootwait
snd_soc_core.prealloc_buffer_size_kbytes=16 coherent_pool=0 log_buf_len=1M
```

板端实际 `/proc/cmdline` 还包含：

```text
user_debug=31
storagemedia=mtd androidboot.storagemedia=mtd androidboot.mode=normal
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs rk_dma_heap_cma=66M
androidboot.fwver=uboot-12/25/2026
```

说明：

- `user_debug=31` 来自 `CONFIG_CMDLINE="user_debug=31"` + `CONFIG_CMDLINE_EXTEND=y`，
  内核自动附带；
- `mtdparts=...` 来自 `env.img`，没有它内核不会创建对应 MTD 分区；
- `ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs` 用于挂载 rootfs；
- `storagemedia=...`、`androidboot.*` 可先保持原样；
- `androidboot.fwver` 对内核启动非必需，为行为一致可保留。

直接启动时可以：

1. 预先准备一份把完整 `bootargs` 写进 `/chosen/bootargs` 的测试 DTB；或
2. 在 bootloader 里修改 DTB 的 `/chosen/bootargs`。

建议先做离线准备 DTB 的最小原型，再补运行时 FDT 修改。

### 6.5 SPI NAND 读取需求

当前 `custom-boot` 位于 `uboot` 分区（512 KiB），放不下 3.5 MiB 的 zImage。
典型布局：

```text
uboot 分区：custom-boot
boot 分区：自定义简单头 + zImage + DTB（或固定偏移分别存放）
```

`boot` 分区当前从 1 MiB 开始、大小 4 MiB。还需：

1. 初始化或复用 SFC / SPI NAND 控制器；
2. 读取 `boot` 分区固定偏移；
3. 解析自定义头或按固定偏移读 zImage/DTB；
4. 处理页读、ECC、坏块（原型可先假设 boot 分区无坏块）；
5. 准备带完整 bootargs 的 DTB；
6. 按 ARM Linux 协议跳转。

原型可先用 Linux `nandwrite` 把 zImage/DTB 写入 `boot` 分区，失败用整包
`update.img` 恢复。

### 6.6 相比 U-Boot 省掉的逻辑

- `boot.img` FIT 头与 hash 校验；
- U-Boot `bootm` / `boot_fit` FIT 解析；
- `resource.img`、logo、`rk-kernel.dtb` 二次提取；
- `env.img` 的 `mtdparts`/`sys_bootargs` 读取（可硬编码到 bootargs）；
- `bootm-no-reloc` 等 U-Boot 特殊参数。

内核、DTB、Buildroot UBIFS rootfs 和分区布局可以保持不变。

## 7. SPL 直接启动 Linux 与 Thunder Boot

### 7.1 vendor SPL 的 `CONFIG_SPL_KERNEL_BOOT`

仓库已有 Rockchip Thunder Boot 配置：

```text
project/boards/rv1106/common/uboot/defconfigs/luckfox_rv1106_spi_nand_tb_defconfig
```

关键配置：

```config
CONFIG_SPL_KERNEL_BOOT=y
CONFIG_SPL_FIT_IMAGE_KB=512
CONFIG_DEFAULT_DEVICE_TREE="rv1106-luckfox-spi-nand-tb"
CONFIG_LOADER_INI="RV1106MINIALL_SPI_NAND_TB.ini"
CONFIG_TRUST_INI="RV1106TOS_TB.ini"
CONFIG_SPL_MISC_DECOMPRESS=y
CONFIG_SPL_ROCKCHIP_HW_DECOMPRESS=y
```

当前普通配置为 `# CONFIG_SPL_KERNEL_BOOT is not set`，所以走
`SPL -> U-Boot proper -> Linux`。启用后正常启动走：

```text
SPL -> 从 boot 分区读取 FIT(kernel/fdt/ramdisk) -> 直接跳 Linux
```

`arch/arm/mach-rockchip/spl.c` 的 `spl_next_stage()` 在正常模式下选
`SPL_NEXT_STAGE_KERNEL`；下列情况回退 U-Boot proper：

- 恢复键 / BOOT 键（vendor 实现读 KEY_VOLUMEUP）；
- 串口 Ctrl+C；
- boot mode 为 `loader`、`fastboot`、`charging`、`UMS`、`DFU` 等。

`common/spl/spl_fit.c` 的 `spl_load_kernel_fit()` 从 `boot` 分区读取 FIT，
取 `fdt`/`kernel`/`ramdisk`，加载校验后 `boot_jump_linux()` 进内核。因此
vendor Thunder Boot 仍依赖 FIT 格式的 `boot.img`，但正常启动不执行 U-Boot proper。

启用时不能只改一个宏，还要配套 DTS、loader ini、trust ini、FIT 大小和分区。

### 7.2 现成用法：`pro-max-nand-fastboot` target

SDK 已有 Thunder Boot 参考组合：

```text
project/targets/BoardConfig-pro-max-nand-fastboot.mk
```

构建：

```bash
# 方式 1：仅本次指定 target，产物在 output/boards/pro-max-nand-fastboot/
./build.sh --board BoardConfig-pro-max-nand-fastboot.mk all

# 方式 2：切换默认 target（会修改 .BoardConfig.mk）
./build.sh lunch    # 选择 [15] pro-max-nand-fastboot
./build.sh all
```

烧写：

```bash
# 已用 lunch 切换默认 target 时：
./rkflash.sh update
# 或直接指定镜像路径（Maskrom/Loader 模式）：
tools/linux/Linux_Upgrade_Tool/upgrade_tool uf \
    output/boards/pro-max-nand-fastboot/image/update.img
```

注意：`--board` 不修改 `output/current` 和 `output/image` 符号链接，还是应使用
对应 target 的 `image/update.img` 路径。

该 target 会切换：

**U-Boot：**

- `RK_UBOOT_DEFCONFIG=luckfox_rv1106_spi_nand_tb_defconfig`
- `CONFIG_SPL_KERNEL_BOOT=y`、`CONFIG_SPL_FIT_IMAGE_KB=512`
- loader ini `RV1106MINIALL_SPI_NAND_TB.ini`（Thunder Boot 专用 DDR 固件
  `rv1106_ddr_924MHz_tb_v1.15.bin`，Hpmcu `rv1106_hpmcu_tb_v1.01.bin`）
- `RK_UBOOT_RKBIN_MCU_CFG=rv1106_evb-SC3338-ADC`，构建 MCU 并生成 rkbin overlay ini

**内核：**

- `RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_tb_defconfig`
- fragments：`luckfox_rv1106-tb.config`、`rv1106-smart-door.config`、
  `rv1106-nand.config`
- 启用 `CONFIG_ROCKCHIP_THUNDER_BOOT=y`、`ROCKCHIP_THUNDER_BOOT_SFC=y`、
  `VIDEO_ROCKCHIP_THUNDER_BOOT_ISP=y`、`ROCKCHIP_HW_DECOMPRESS=y`、
  `ROCKCHIP_RAMDISK=y`、`INITRD_ASYNC=y`
- DTS 使用 `rv1106g-luckfox-pico-pro-max-fastboot.dts`

**分区布局变化：**

```text
env      256K raw
idblock  1M @256K raw
uboot    512K raw
meta     2M raw
boot     32M erofs/ramdisk FIT
userdata 20M ubifs
```

没有独立 rootfs/oem 分区；rootfs 被打成 EROFS/ramdisk 放进 `boot` 分区 FIT：

```text
root=/dev/rd0 rootfstype=erofs rootflags=dax
```

**启动流程：**

```text
BootROM
  -> idblock（Thunder Boot DDR + SPL）
  -> SPL 读取 boot 分区 FIT
  -> 加载 fdt + gzip kernel + gzip ramdisk
  -> 硬件/异步解压
  -> 直接进 Linux
```

正常启动不会出现 U-Boot 命令行；恢复键、Ctrl+C、loader mode 等会回退 U-Boot。

**注意：**

- 这是 `BusyBox tiny rootfs + fastboot_server + EROFS/ramdisk` 参考产品，
  不是当前 `pro-max-nand-uvc` 的 Buildroot/UVC 组合；
- 烧写会替换当前 UVC 固件和分区布局，测试前备份原始整包 `update.img`；
- fastboot solution 会构建 MCU，需要 RISC-V 工具链
  `sysdrv/source/mcu/prebuilts/gcc/...`，可能还需要 `scons` 等依赖。

### 7.3 在现有 Buildroot/UVC target 上启用 Thunder Boot

如果保留当前 Buildroot + UBIFS + UVC，只让 SPL 直接启动当前内核，需要新建
target/分支，不能只改一个配置：

1. **U-Boot**：使用 `luckfox_rv1106_spi_nand_tb_defconfig` 或等价 fragment，
   启用 `CONFIG_SPL_KERNEL_BOOT=y`，配套 U-Boot DTS、Thunder Boot loader ini、
   MCU overlay。
2. **内核/DTS**：启用 `CONFIG_ROCKCHIP_THUNDER_BOOT`、`THUNDER_BOOT_SFC`、
   `ROCKCHIP_HW_DECOMPRESS` 等；DTS 增加 thunder-boot reserved-memory、
   `rkisp_thunderboot`、ramdisk 地址等；保留 UBIFS 时继续传 `mtdparts`、
   `ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs`。
3. **boot FIT 和分区**：`spl_load_kernel_fit()` 仍按 FIT 读取 fdt/kernel/ramdisk；
   当前 `boot` 分区仅 4 MiB，Thunder Boot 参考使用 `Image.gz`（约 4.4 MiB）+
   DTB/resource，通常需要放大 `boot` 分区或调整压缩/镜像方案；修改分区后要同步
   更新 `mtdparts` 和 UBI 参数。
4. **验证**：串口应看到 SPL 直接加载 kernel 进入 Linux，不再出现 U-Boot `2017.09`
   横幅；检查 `/proc/cmdline`、`/proc/mtd`、rootfs 挂载；验证恢复键/Ctrl+C 回退
   U-Boot proper。

### 7.4 自写 SPL 直接启动 Linux

```text
BootROM -> IDBlock(rkbin DDR + 自写 SPL) -> 自写 SPL -> Linux
```

自写 SPL 需要：

1. 复用 rkbin DDR 初始化固件；
2. 初始化或使用 SFC / SPI NAND；
3. 从固定偏移读 zImage 和 DTB；
4. 准备 bootargs；
5. 关闭中断/MMU/cache，设置 `r0=0`、`r1`、`r2=dtb_addr`；
6. 跳转 zImage。

可以去掉 U-Boot proper、FIT、`env.img`、`resource.img` 和第二级 bootloader 分区，
但需自己负责：

- SPI NAND 驱动、ECC、坏块处理；
- 镜像完整性/版本检查；
- 失败回退、下载/恢复入口；
- 镜像更新流程。

当前 vendor SPL 内存布局：

```text
SPL 链接地址：0x00000000 附近
SPL BSS/栈：0x001fe000 一带
CONFIG_SPL_MAX_SIZE：0x28000（160 KiB）
当前 SPL 二进制：约 158 KiB（161666 字节）
```

zImage/DTB 必须避开 SPL 当前执行/使用区域，可采用：

```text
zImage: 0x02000000（32 MiB）
DTB:    0x00c00000（12 MiB）
```

内核最终解压到 `0x00008000 ~ 0x0077e4ab`；跳转后覆盖 SPL 区域没关系。
zImage 源地址不能覆盖 SPL 正在运行的区域。

取舍：

- 优点：启动链最短、更快；不需要 U-Boot/FIT/环境变量/脚本；代码量小；适合学习
  裸机启动全流程；
- 代价：SPL 空间有限；无 U-Boot 命令行/网络/USB/文件系统工具；修改 SPL 即修改
  `idblock` 分区，出错更依赖 Maskrom；回退/A/B/升级/串口交互需自己实现。

实际工程常用：正常启动 vendor SPL（`SPL_KERNEL_BOOT`）直接进 Linux，异常/恢复
回退 U-Boot proper 并保留 Maskrom 救砖。

### 7.5 本项目实验路线

**路线 A：先试 vendor Thunder Boot**

给 Pro Max 增加类似 `spi_nand_tb` 的板级配置，启用 `CONFIG_SPL_KERNEL_BOOT=y`，
配套 DTS、loader/trust ini、FIT 大小和分区，验证 SPL 直接从 `boot` 分区加载 FIT
启动 Linux，同时验证恢复键/loader mode 回退 U-Boot。这是最快验证本板可行的路线。

**路线 B：自写 SPL 直接启动 Linux**

在 `project/custom-boot` 基础上：

- 自写 SPL 替换 vendor SPL 的 FIT 加载；
- 复用 rkbin DDR 初始化和 IDBlock 打包；
- 自写 SPL 直接读 `boot` 分区的裸 zImage + DTB；
- 硬编码或生成完整 bootargs；
- 按 ARM Linux 协议跳转；
- 保留 `brom`/Maskrom 恢复路径。

最终启动链：

```text
BootROM
  -> rkbin DDR init + 自写 SPL（IDBlock）
  -> 自写 SPL 读取自定义 kernel/DTB 格式
  -> ARM Linux
```

学习价值更高；路线 A 更接近现有 Rockchip 工程方案。

## 8. 验证与恢复记录

样例上板验证流程：

1. Linux 下备份 `/dev/mtd2`（uboot 分区，512 KiB）；
2. 通过 `flash_erase` + `nandwrite -p` 写入 `project/custom-boot/uboot.img`；
3. 复位后通过 UART2 115200 8N1 观察 SPL 加载日志；
4. 在 `cboot>` 测试 `i`、`x`、`h` 等命令，确认串口收发正常；
5. 输入 `b` 进入 Maskrom，主机确认 `2207:110c`；
6. 用整包 `./rkflash.sh update` 恢复原始固件。

实测 SPL 日志：

```text
## Verified-boot: 0
## Checking custom-boot 0x00200000 ... sha256(e599fa0fb4...) + OK
## Checking fdt 0x002007dc ... sha256(debb83160d...) + OK
Total: 64.439/144.629 ms
Jumping to U-Boot(0x00200000)

========================================
  custom-boot sample on Luckfox RV1106
  loaded by vendor SPL at 0x00200000
========================================
[OK] UART2 works from custom code
type 'h' for commands
cboot>
```

恢复结果：

```text
mtd2 uboot hash: 5ab984f1300c6057a7439a1093971d4b0d99cac5fe6b69ec6e27f5c74eca8529
Linux 5.10.160 #65 ... 正常启动
SSH / ping 正常
dmesg 432 行，log_buf_len=1M 生效
```

注意：Maskrom 下单独执行 `upgrade_tool di -u uboot.img` 虽然返回成功，但 SPI NAND
读回仍是旧数据，不可靠；恢复请用整包 `./rkflash.sh update`，或先确认写入后回读一致。

## 9. 相关文件

- `project/custom-boot/README.md`
- `project/custom-boot/start.S`
- `project/custom-boot/uart.c`
- `project/custom-boot/main.c`
- `project/custom-boot/link.ld`
- `project/custom-boot/boot.its`
- `project/targets/BoardConfig-pro-max-nand-fastboot.mk`
- `project/solutions/fastboot/solution.mk`
- [RV1106 U-Boot 启动流程](uboot-rv1106.md)
- [修改设备树](../customization/device-tree.md)
