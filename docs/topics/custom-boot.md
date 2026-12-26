# 最小自定义 bootloader 样例：硬编码项来源与语义

> **适用范围（2026-12-26 实测）**：LuckFox Pico Pro Max（RV1106G3 / SPI NAND /
> Buildroot / UVC），vendor U-Boot `2017.09`。本文记录 `project/custom-boot/`
> 最小样例中所有硬编码值的原始语义、出处和推导过程。

## 1. 结论速览

`project/custom-boot/` 是一个**只替换 U-Boot proper、保留 vendor SPL** 的裸机样例：

```text
BootROM -> rkbin DDR init + vendor SPL -> custom-boot (0x00200000)
```

当前样例只做四件事：

- 证明现有 SPL 能从 `uboot` 分区的 FIT 加载并跳转到我们自己写的代码；
- 从 UART2 输出启动信息和交互提示；
- 提供 `info`、`dump`、`reset` 等最小串口命令；
- 提供 `brom` 命令重新进入 Maskrom，方便恢复原厂 U-Boot。

它**不会加载 Linux**，也没有解析 DTB、环境变量、分区表或访问 SPI NAND。
所有地址、寄存器、串口参数和启动参数都是硬编码的。

实测确认：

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

## 2. 硬编码项总表

| 硬编码项 | 值 | 原始语义 / 来源 |
| --- | --- | --- |
| 镜像加载/入口/链接地址 | `0x00200000` | `rv1106_common.h` 的 `CONFIG_SYS_TEXT_BASE`、原厂 FIT 的 `load` 属性 |
| 样例栈顶 | `0x003ff000` | 参考 `CONFIG_SYS_INIT_SP_ADDR=0x00400000` 的布局选择 |
| UART2 基址 | `0xff4c0000` | `rv1106.dtsi` 的 `serial@ff4c0000` / 内核 `earlycon` |
| UART 寄存器步长、宽度 | `reg-shift=2`、`reg-io-width=4` | `snps,dw-apb-uart` 设备树属性，即 `base + (n << 2)`，32 位访问 |
| UART 时钟 | `24000000 Hz` | `uart2` 节点 `clock-frequency = <24000000>` |
| 波特率分频 | `DLL=13, DLH=0` | `CONFIG_BAUDRATE=115200` + 24 MHz UART 时钟 |
| boot mode 寄存器 | `0xff020200` | `CONFIG_ROCKCHIP_BOOT_MODE_REG` / GRF `reboot_mode` 的 `offset=<0x20200>` |
| 进入 BootROM 下载 | `0xef08a53c` | `boot_mode.h` 的 `BOOT_BROM_DOWNLOAD` |
| 正常启动模式 | `0x5242c300` | `boot_mode.h` 的 `BOOT_NORMAL`（`REBOOT_FLAG + 0`） |
| 冷复位寄存器 | `0xff3b0c08` | `cru@ff3a0000` + `offsetof(struct rv1106_cru, glb_srst_fst)` |
| 冷复位 magic | `0xfdb9` | `sysreset_rockchip.c` 的 `SYSRESET_COLD` 值 |
| FIT `loadables` / `fdt` / `os` | `custom-boot` / `fdt` / `U-Boot` | `common/spl/spl_fit.c` 的 FIT 加载协议 |

## 3. 加载地址、入口地址和链接地址：`0x00200000`

出现在：

- `project/custom-boot/link.ld`：`. = 0x00200000;`
- `project/custom-boot/boot.its`：`load = <0x00200000>; entry = <0x00200000>;`
- 串口日志：`Jumping to U-Boot(0x00200000)`

原始来源：

`sysdrv/source/uboot/u-boot/include/configs/rv1106_common.h`：

```c
#ifdef CONFIG_SUPPORT_USBPLUG
#define CONFIG_SYS_TEXT_BASE    0x00000000
#else
#define CONFIG_SYS_TEXT_BASE    0x00200000
#endif
```

当前不是 USB plug 配置，所以 `CONFIG_SYS_TEXT_BASE=0x00200000`。原厂 U-Boot 的 FIT
模板 `arch/arm/mach-rockchip/u-boot.its` 也使用：

```dts
load = <0x00200000>;
```

SPL 的加载逻辑来自 `common/spl/spl_fit.c`：

1. `spl_fit_load_blob()` 把 FIT 镜像本身临时加载到 `CONFIG_SYS_TEXT_BASE`
   以下的内存；
2. `spl_load_fit_image()` 读取镜像节点的 `load` 属性，把真正 payload 复制/解压到
   `load` 地址；
3. 入口地址来自镜像节点的 `entry` 属性；如果没有 `entry` 或为 0，SPL 会回退到
   `load_addr`（原厂 FIT 的 `entry` 就是空的）；
4. 最后 `jump_to_image_no_args()` 直接跳转到入口地址，**不传递参数**。

所以样例中链接地址、FIT 的 `load` 和 `entry` 三处都写 `0x00200000`。更严格地说，只需
链接地址和 `load` 相同，`entry` 可以省略并自动回退到 `load`；显式写出来只是更直观。

## 4. 栈顶：`0x003ff000`

`rv1106_common.h` 中还有：

```c
#define CONFIG_SYS_INIT_SP_ADDR 0x00400000
#define CONFIG_SYS_SDRAM_BASE   0
#define SDRAM_MAX_SIZE          0xff000000
```

原厂 U-Boot 初始化时使用 4 MiB 位置作为初始栈顶。我们的 payload 位于
`0x00200000`，SPL 附加的占位 FDT 位于 `0x200000 + payload_size`，实测为
`0x002007dc`。因此样例把栈设在 `0x003ff000`：

- 位于 4 MiB 栈区附近，符合原厂布局习惯；
- 距离 payload 和 FDT 有接近 2 MiB 的空间；
- 不会与 `0x00200000` 起步的代码/数据重叠。

这是**人为选择的软件布局**，不是芯片固定寄存器。后续 payload 明显变大，或需要加载
kernel/DTB 到 `0x8000`/`0xc00000` 时，需要重新评估栈和内存布局。

## 5. UART2：`0xff4c0000`、115200 和 16550 寄存器

### 5.1 硬件来源

`rv1106.dtsi`（内核与 U-Boot 中节点基本一致）：

```dts
uart2: serial@ff4c0000 {
    compatible = "rockchip,rv1106-uart", "snps,dw-apb-uart";
    reg = <0xff4c0000 0x100>;
    interrupts = <GIC_SPI 27 IRQ_TYPE_LEVEL_HIGH>;
    reg-shift = <2>;
    reg-io-width = <4>;
    clock-frequency = <24000000>;
    clocks = <&cru SCLK_UART2>, <&cru PCLK_UART2>;
    pinctrl-0 = <&uart2m1_xfer>;
};
```

内核启动参数也明确使用 UART2：

```text
earlycon=uart8250,mmio32,0xff4c0000 console=ttyFIQ0
```

U-Boot `.config`：

```config
CONFIG_BAUDRATE=115200
CONFIG_DEBUG_UART_BASE=0xff4c0000
```

内核 `fiq_debugger` 节点：

```dts
rockchip,serial-id = <2>;
rockchip,baudrate = <115200>;
```

因此样例硬编码：

- `UART2_BASE = 0xff4c0000`
- 寄存器间隔 4 字节：`base + (n << 2)`
- 32 位读写：`volatile unsigned int *`
- 输入时钟 24 MHz
- 目标波特率 115200

### 5.2 分频值和寄存器位

标准 8250/16550 波特率公式：

```text
divisor = uart_clock / (16 × baudrate)
        = 24,000,000 / (16 × 115,200)
        ≈ 13.02
```

取整数 `DLL=13`、`DLH=0`：

```text
实际波特率 = 24,000,000 / (16 × 13) ≈ 115,384.6 Hz
误差约 0.16%
```

代码中的寄存器编号和位定义来自标准 16550：

| 寄存器编号 | 名称 | 样例用途 |
| --- | --- | --- |
| 0 | RBR/THR/DLL | 收发数据 / 分频低字节 |
| 1 | IER/DLH | 中断使能 / 分频高字节 |
| 2 | FCR/IIR | `0x07` 使能并清空 FIFO |
| 3 | LCR | `0x83`（DLAB+8N1）→ `0x03`（8N1） |
| 5 | LSR | bit5=`0x20` 发送空 THRE；bit0=`0x01` 接收数据就绪 DR |

板端实测寄存器状态也一致：

```text
DLL=0x0D, DLH=0, LCR=0x03, LSR=0x60
```

### 5.3 引脚复用和时钟依赖

样例**没有**重新配置引脚复用和 UART 时钟，依赖 SPL 在跳转前已经完成：

- `rv1106-pinctrl.dtsi` 的 `uart2m1_xfer`：
  - TX = `GPIO1_B2`
  - RX = `GPIO1_B3`
- 板级引脚定义（`luckfox-config`）：
  - `FIQtty_TX = GPIO1_B2`
  - `FIQtty_RX = GPIO1_B3`
- 板端读取复用寄存器：
  - `0xFF538008 = 0x00002200`
  - 即 GPIO1_B2/GPIO1_B3 切到 function 2 = UART2_M1

SPL 日志中的 `PreSerial: 2, raw, 0xff4c0000` 也说明它自己先使用了 UART2。后续如果
连 SPL 一起替换，这部分需要自己写 GRF 引脚复用和 CRU 时钟初始化。

## 6. boot mode 寄存器：`0xff020200`

### 6.1 地址来源

U-Boot `.config`：

```config
CONFIG_ROCKCHIP_BOOT_MODE_REG=0xff020200
```

`rv1106.dtsi` 的 GRF 与 `reboot_mode`：

```dts
grf: syscon@ff000000 {
    ...
    reboot_mode: reboot-mode {
        compatible = "syscon-reboot-mode";
        offset = <0x20200>;
        mode-loader = <BOOT_BL_DOWNLOAD>;
        mode-normal = <BOOT_NORMAL>;
    };
};
```

所以：

```text
0xff000000 + 0x20200 = 0xff020200
```

### 6.2 写入值的语义

`sysdrv/source/uboot/u-boot/arch/arm/include/asm/arch-rockchip/boot_mode.h`：

```c
#define REBOOT_FLAG         0x5242C300
#define BOOT_NORMAL         (REBOOT_FLAG + 0)  /* 0x5242c300 */
#define BOOT_LOADER         (REBOOT_FLAG + 1)  /* 0x5242c301 */
#define BOOT_BROM_DOWNLOAD  0xEF08A53C
```

样例的 `r/reset` 命令先写 `BOOT_NORMAL=0x5242c300` 再复位，表示普通启动。

样例的 `b/brom` 命令写的是 `BOOT_BROM_DOWNLOAD=0xef08a53c`，不是普通的
`BOOT_LOADER=0x5242c301`。两者区别：

- `0x5242c301`：通常用于让下一阶段 loader 进入 rockusb loader 模式；
- `0xef08a53c`：Rockchip 专用的“回到 BootROM 下载模式”标志，对应原厂 U-Boot
  `cmd/boot.c` 的 `rbrom` 命令：

```c
writel(BOOT_BROM_DOWNLOAD, CONFIG_ROCKCHIP_BOOT_MODE_REG);
do_reset(NULL, 0, 0, NULL);
```

需要特别理解的一点：**BootROM 本身不检查这个寄存器**。实际流程是：

```text
写 0xef08a53c 到 0xff020200
  -> 复位
  -> BootROM 正常启动 SPL
  -> SPL 最早期的 save_boot_params()
  -> check_back_to_brom_dnl_flag() 读到该标志
  -> SPL 跳回 BootROM USB 下载模式
```

出处是 `arch/arm/mach-rockchip/bootrom.c` 的 `check_back_to_brom_dnl_flag()`。
实测输入 `b` 后主机确实出现：

```text
Bus 003 Device 009: ID 2207:110c Fuzhou Rockchip Electronics Company
```

即进入 Maskrom。

## 7. 复位寄存器：`0xff3b0c08` 与 `0xfdb9`

来源是 Rockchip sysreset 驱动
`sysdrv/source/uboot/u-boot/drivers/sysreset/sysreset_rockchip.c`：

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

含义：

- `0xfdb9`：全局冷复位 magic，写入 `glb_srst_fst`；
- `0xeca8`：ARM32 热复位值，写入 `glb_srst_snd`；
- 样例 `do_reset()` 采用冷复位语义，所以写 `0xfdb9`。

地址推导：

1. 设备树中 CRU 节点基址为 `0xff3a0000`：

```dts
cru: clock-controller@ff3a0000 {
    compatible = "rockchip,rv1106-cru";
    reg = <0xff3a0000 0x20000>;
};
```

2. `clk_rv1106.c` 绑定时直接使用结构体偏移：

```c
priv->glb_srst_fst_value = offsetof(struct rv1106_cru, glb_srst_fst);
priv->glb_srst_snd_value = offsetof(struct rv1106_cru, glb_srst_snd);
```

3. 按 `cru_rv1106.h` 的 `struct rv1106_cru` 字段累计，`glb_srst_fst` 偏移为
   `0x10c08`。同组地址为：

```text
glb_srst_fst = 0xff3a0000 + 0x10c08 = 0xff3b0c08
glb_srst_snd = 0xff3a0000 + 0x10c0c = 0xff3b0c0c
glb_rst_con  = 0xff3a0000 + 0x10c10 = 0xff3b0c10
```

这也与 `arch/arm/mach-rockchip/rv1106/rv1106.c` 中的定义一致：

```c
#define CRU_BASE        0xff3b0000
#define CRU_GLB_RST_CON 0x0c10
```

所以样例写：

```c
*(volatile u32 *)0xff020200 = mode;
*(volatile u32 *)0xff3b0c08 = 0xfdb9;
```

就是“设置 boot mode 寄存器，然后执行一次全局冷复位”。

## 8. FIT 的 `loadables`、`os = "U-Boot"` 和占位 FDT

这一组不是硬件寄存器语义，而是**现有 SPL 解析 FIT 的协议约定**。

`project/custom-boot/boot.its`：

```dts
custom-boot {
    data = /incbin/("custom-boot.bin");
    type = "standalone";
    arch = "arm";
    os = "U-Boot";
    compression = "none";
    load = <0x00200000>;
    entry = <0x00200000>;
    hash {
        algo = "sha256";
    };
};

fdt {
    data = /incbin/("fdt.dtb");
    type = "flat_dt";
    arch = "arm";
    compression = "none";
    hash {
        algo = "sha256";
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

`common/spl/spl_fit.c` 的流程决定这些字段必须存在：

1. `fit_find_config_node()` 找默认配置节点 `conf`；
2. `spl_fit_get_image_node(..., "loadables", 0)` 从配置的 `loadables`
   属性找到镜像名 `custom-boot`；
3. 加载该镜像后读取 `os` 属性，得到 `IH_OS_U_BOOT`；
4. 因为 OS 是 `U-Boot`，调用 `spl_fit_append_fdt()`，要求配置里有 `fdt`
   属性，于是再加载占位 FDT 到 payload 后面；
5. `fit_image_verify_with_data()` 校验子节点 `hash`。

关键细节：

- 原厂 `.config` 中 `# CONFIG_SPL_FIT_SIGNATURE is not set`，所以 FIT
  **只需要 `hash`，不需要 `signature` 节点**，启动时会打印 `## Verified-boot: 0`；
- 占位 FDT 只是为了让 SPL 的 “U-Boot 类镜像”处理路径通过。样例代码完全不读取它，
  SPL 的 `jump_to_image_no_args()` 也不会把 FDT 地址作为参数传给 `main()`；
- 占位 FDT 实际加载地址是 `load_addr + payload_size`，即
  `0x00200000 + 2012 = 0x002007dc`，与串口日志一致；
- `type = "standalone"`、`arch = "arm"`、`os = "U-Boot"`、`compression = "none"`
  是沿用原厂 `uboot.img` 结构，只简化掉 LZMA 压缩和 RSA 签名；
- 原厂 `uboot.img` 为 256 KiB，分区是 512 KiB。样例也把 FIT 补齐到 256 KiB
  以保持与原镜像流程一致；SPL 实际只按 FIT 自身的 `totalsize` 和数据偏移读取，
  FIT 本体只有约 4 KiB。

## 9. 上板验证和恢复记录

验证流程：

1. 在 Linux 下备份 `/dev/mtd2`（uboot 分区，512 KiB）；
2. 通过 `flash_erase` + `nandwrite -p` 写入 `project/custom-boot/uboot.img`；
3. 复位后通过 UART2 115200 8N1 观察 SPL 加载日志；
4. 在 `cboot>` 下测试 `i`、`x`、`h` 等命令，确认收发都正常；
5. 输入 `b` 进入 Maskrom，主机确认 `2207:110c`；
6. 用整包 `./rkflash.sh update` 恢复原始固件。

恢复结果：

```text
mtd2 uboot hash: 5ab984f1300c6057a7439a1093971d4b0d99cac5fe6b69ec6e27f5c74eca8529
Linux 5.10.160 #65 ... 正常启动
SSH / ping 正常
dmesg 432 行，log_buf_len=1M 生效
```

注意：Maskrom 下单独执行 `upgrade_tool di -u uboot.img` 虽然返回成功，但 SPI NAND
内容读回后仍是旧数据，不可靠；恢复请使用整包 `./rkflash.sh update`，或者先确认
写入/回读结果一致。

## 10. 后续真正替换 U-Boot 时还要补什么

当前样例只验证了“SPL 能把控制权交给自定义 payload”。要真正加载 Linux，还需要：

- 自己初始化 UART2 的引脚复用和时钟（去掉对 SPL 的依赖）；
- 实现 Rockchip SFC + SPI NAND 读取（先读 `boot` 分区的 FIT）；
- 解析 FIT，将 kernel 加载到 `0x8000`、DTB 加载到 `0xc00000`；
- 硬编码或从 `env` 读取 `bootargs`/`mtdparts`；
- 按 ARM Linux zImage 启动协议设置寄存器并跳转；
- 实现失败回退、恢复模式和升级流程。

## 11. 相关文件

- `project/custom-boot/README.md`
- `project/custom-boot/start.S`
- `project/custom-boot/uart.c`
- `project/custom-boot/main.c`
- `project/custom-boot/link.ld`
- `project/custom-boot/boot.its`
- [RV1106 U-Boot 启动流程](uboot-rv1106.md)
- [修改设备树](../customization/device-tree.md)
