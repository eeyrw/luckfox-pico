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
- 实现 Rockchip SFC + SPI NAND 读取（当前先读 `boot` 分区的 FIT；若 SPL/BOOT
  都为自写，也可以改成自定义容器或裸 zImage + DTB）；
- 将 kernel 加载到 `0x8000`、DTB 加载到 `0xc00000`；
- 硬编码或从 `env` 读取 `bootargs`/`mtdparts`；
- 按 ARM Linux zImage 启动协议设置寄存器并跳转；
- 实现失败回退、恢复模式和升级流程。

## 11. 自写 SPL/BOOT 后还要不要现有打包格式

结论要先按层次分开：

| 层次 | 当前格式 | 自写后是否必须保留 | 原因 |
| --- | --- | --- | --- |
| BootROM 加载第一级 | `idblock.img` / Rockchip IDBlock | **必须兼容** | RV1106 BootROM 只认固定启动格式，不认 FIT |
| SPL 加载 BOOT | `uboot.img`（FIT） | **不需要** | 这是 vendor SPL 自己选择的解析格式 |
| BOOT 加载内核 | `boot.img`（FIT，含 kernel/dtb/resource） | **不需要** | Linux 只要求 ARM zImage + DTB 启动约定 |
| Maskrom/整包烧写 | `update.img`、`download.bin`、`parameter` | 取决于是否继续用 Rockchip 工具 | 由 BootROM USB 协议和 `upgrade_tool` 约束 |

### 11.1 BootROM 层仍然有硬约束

当前实际镜像：

```text
output/image/idblock.img   188416 字节，头部 4 字节为 "RKNS"
output/image/download.bin  268736 字节，头部 4 字节为 "LDR "
```

`idblock.img` 由 `boot_merger` / `mkimage -T rksd` 把 rkbin 的 DDR 初始化固件和
SPL 打包而成。BootROM 不解析 FIT，它只认这种固定入口格式。

因此自写 SPL 时，最实际的方式是：

- 继续复用 rkbin 的 DDR 初始化固件；
- 继续用现有 `boot_merger` / `mkimage -T rksd` 生成合法 IDBlock；
- 只把 IDBlock 里的 `u-boot-spl.bin` 替换成自己的 SPL。

理论上也可以完全逆向并自己生成 IDBlock 头和 DDR 初始化参数，但工作量会远大于
“写 SPL 本身”，不建议作为第一阶段目标。

另外注意 `download.bin` 的 `LDR ` 格式是给 BootROM USB 下载模式/“`upgrade_tool db`”
使用的 loader 格式，和 SPI NAND 启动的 `idblock.img` 不是同一个用途。

### 11.2 SPL 之后可以完全脱离 FIT

现在 vendor SPL 之所以要求 `uboot.img` 里必须有：

```dts
loadables = "custom-boot";
fdt = "fdt";
os = "U-Boot";
hash { algo = "sha256"; };
```

是因为它编译了 `CONFIG_SPL_LOAD_FIT=y`，由 vendor SPL 的 FIT 解析代码决定。
这不是 BootROM 的要求。

如果 SPL 也是自己写的，就可以完全自定义 SPL → BOOT 的镜像格式，例如：

```c
struct boot_hdr {
    u32 magic;        /* 自定义 magic，例如 "CBOOT" */
    u32 load_addr;    /* 加载地址 */
    u32 entry;        /* 入口地址 */
    u32 size;         /* 有效大小 */
    u32 crc32;        /* 或 sha256 / 其他校验 */
    u32 version;      /* 可选：版本/回滚检查 */
};
```

SPL 从固定 NAND 偏移读取头部，校验后把 payload 加载到 `load_addr` 并跳转到
`entry`。以下 vendor 格式逻辑都可以去掉：

- FIT 的 `/images`、`/configurations`、`loadables`、`fdt`、`os` 字段；
- `uboot.img` 的 LZMA 压缩和签名节点；
- `u-boot.dtb` 占位 FDT（我们自己不需要 SPL 解析 FDT）；
- `env.img` 中的 `mtdparts`/`sys_bootargs`（可以先改为硬编码）；
- `sd_update.txt`、U-Boot 脚本和环境变量逻辑。

如果 SPL 已经具备读 NAND、加载 zImage/DTB 和跳转 Linux 的能力，甚至可以只保留
一级自写 SPL，连单独的 BOOT 阶段都省掉。不过保留 BOOT 更利于调试、菜单、
升级和失败回退。

### 11.3 BOOT 加载 Linux 仍要遵守 ARM/Linux 约定

不再需要 FIT 或 `resource.img`，但仍需满足 Linux 自己的启动要求：

- kernel 使用 ARM zImage（或按启动协议支持的 Image）；
- DTB 单独加载到内存，按 ARM Linux 启动协议传入；
- `bootargs` 要包含 rootfs/UBI/console 等参数，例如当前板子必须保证：
  - `console=ttyFIQ0`
  - `root=ubi0:rootfs rootfstype=ubifs ubi.mtd=6`
  - 与 flash 布局一致的 `mtdparts=...`
  - 需要时保留 `log_buf_len=1M`、`earlycon=...` 等；
- 分区偏移必须与实际 SPI NAND 布局一致。

也就是说，BOOT 层可以只是：

```text
自定义头 + zImage + DTB
```

或者两个固定偏移分别放 zImage 和 DTB，不再需要 FIT 的
`kernel`/`fdt`/`resource` 多镜像结构。Buildroot 产出的 UBIFS `rootfs.img`
不需要因为 bootloader 改变而改变。

### 11.4 烧写/恢复是否还需要 Rockchip 打包看使用方式

如果继续使用 Rockchip Maskrom、`upgrade_tool` 或 `./rkflash.sh update` 做恢复，
那么 `update.img`、`download.bin`、分区表以及 Maskrom USB 协议仍受 Rockchip
工具链约束。至少第一级 IDBlock 和供恢复用的 loader 要合法，否则 BOOT 键救砖
流程会失效。

如果改成完全自定义的升级方式，例如：

- Linux 下 `flash_erase` + `nandwrite` 更新分区；
- 网络/SSH/TFTP/OTA 更新；
- SD 卡放自定义升级文件由 SPL/BOOT 处理；
- 自定义 recovery；

那么正常启动和升级阶段可以不要 `update.img`、`env.img`、`sd_update.txt` 及
Rockchip `di/uf` 流程，只需保留自己的分区镜像格式和擦写逻辑。

但仍建议保留一条可恢复路径：至少保留可进入的 Maskrom，以及一个已知可用的
Rockchip loader（例如现有 `download.bin`）和对应的恢复流程。实测中 SPI NAND 上
`upgrade_tool di -u` 不可靠，整包 `uf` 才稳；自定义方案如果只依赖 `di` 写单分区，
需要先自己验证回读。

### 11.5 推荐演进路线

1. 保留 rkbin DDR + `boot_merger`/`mkimage -T rksd` 生成合法 IDBlock，只替换其中
   的 SPL 为自己的 SPL；
2. 自写 SPL 从固定 NAND 偏移加载自定义 BOOT 镜像；
3. 自写 BOOT 加载裸 zImage + DTB，硬编码 `bootargs`，按 ARM 启动协议跳转 Linux；
4. 验通后再考虑简化分区、去掉 `env.img`、替换升级/恢复流程；
5. 每一步都保留可回退的原始 `update.img` 或 Maskrom 恢复手段。

## 12. FIT 体系的初衷与取舍

FIT 的核心目的可以概括为：

> 让 bootloader 用一个自描述、可校验、可配置的容器，把多个启动镜像统一
> 打包和选择，而不是靠固定偏移和一堆独立镜像。

FIT 是 U-Boot 生态的格式，不是 ARM 或 Rockchip 硬件要求。

### 12.1 FIT 出现前的痛点

FIT 之前 U-Boot 主要使用 legacy `uImage`：

```text
64 字节 uImage header + 单一 payload
```

头部只有 `load`、`entry`、`size`、`os`、`arch`、`compression`、单个 hash
等字段。由此带来几个问题：

1. **一个文件只能装一个镜像**
   - kernel、DTB、initramfs、logo、ATF/OP-TEE、MCU firmware 要分开存放；
   - 地址、长度、压缩方式只能写在 loader 代码或环境变量里；
   - 修改镜像大小或地址可能就要改 loader。
2. **多镜像启动链不统一**
   - 启动 kernel 需要 kernel + ramdisk + fdt；
   - SPL 启动 U-Boot 需要 U-Boot + 自己的 DTB；
   - 有的 SoC 还需要 ATF/OP-TEE 等多个 loadable；
   - 缺少统一描述“这些镜像属于同一个配置、应该怎么加载”的结构。
3. **安全启动和签名困难**
   - 安全启动需要保证 kernel、DTB、initramfs、firmware 都被校验，
     且不能随意替换；
   - 单镜像分别签名容易出现只校验一部分、配置被替换、回滚保护难做；
   - FIT 允许在配置节点上签名，一次覆盖所选的 kernel、fdt、loadables，
     并支持 `rollback-index` 等机制。
4. **通用 bootloader 不想写死每块板的加载布局**
   - 同一份 SPL/U-Boot 要支持多板、多存储、多启动配置；
   - FIT 把 `load`、`entry`、`compression`、`type`、`os`、hash、
     配置选择放进镜像元数据，loader 按元数据执行。

### 12.2 为什么用设备树语法

FIT = **Flattened Image Tree**，本质上是一个 **FDT/device tree 格式的容器**。

U-Boot 本来就有 FDT/libfdt 和 `dtc` 工具链，所以 FIT 直接复用：

- `.its` 文本描述文件（Image Tree Source）；
- 用 `dtc`/`mkimage` 编译成 `.itb` 二进制（Image Tree Blob）；
- 结构就是 `/images`、`/configurations` 等节点；
- 镜像节点支持 `data`、`load`、`entry`、`type`、`arch`、`os`、
  `compression`、`hash`、`signature`。

当前 `uboot.img` 的逻辑：

```text
images:
  uboot: standalone, os=U-Boot, lzma, load=0x00200000
  fdt:   flat_dt, U-Boot 自己的 DTB

configurations:
  conf:
    loadables = "uboot"
    fdt = "fdt"
```

SPL 读取它的过程：找默认配置 `conf` → 从 `loadables` 找到 `uboot` →
按 `load` 地址加载/解压 → 加载配置里的 `fdt` → 校验 hash → 跳转入口。

当前 `boot.img` 也是同样思路：

```text
images:
  fdt      -> 板级 DTB
  kernel   -> zImage
  resource -> rk-kernel.dtb + logo.bmp（multi-file）

configurations:
  conf:
    kernel = "kernel"
    fdt    = "fdt"
```

`boot_fit` 用一个入口把内核、DTB、resource 一起加载和校验。

### 12.3 FIT 解决的四类问题

- **多镜像统一管理**：一个 FIT 可以包含 kernel、DTB、ramdisk、
  U-Boot proper/ATF/OP-TEE/MCU firmware、resource/logo 等，每个镜像
  有独立属性和压缩方式。
- **完整性校验**：每个镜像可带 `hash` 子节点（如 SHA256），加载前校验，
  对应启动日志中的 `## Checking ... sha256 + OK`。
- **安全启动/签名**：`signature` 节点和配置级签名可用 RSA/ECDSA 对镜像
  或配置签名，配合 OTP/`rollback-index` 防回滚。不过当前板子没有开启
  `CONFIG_SPL_FIT_SIGNATURE`，启动日志为 `## Verified-boot: 0`。
- **多配置选择与压缩**：一个 FIT 可包含多个 `configurations`，按板型、
  平台或 A/B slot 选择不同组合；每个镜像可单独压缩（当前 U-Boot 用
  LZMA，kernel 在 FIT 中为 uncompressed zImage，DTB/resource 不压缩）。

### 12.4 FIT 的代价

- SPL/U-Boot 需要带 libfdt + FIT 解析代码；
- 需要集成对应压缩算法、hash/加密库；
- FDT 结构调试比固定偏移复杂；
- `load`/`entry`、配置选择、签名规则配置错误会导致启动失败；
- SPL 为加载少量文件可能背负几十 KB 解析与校验代码。

因此 FIT 适合：

- 多镜像启动；
- 完整性校验/安全启动；
- 多板型/多配置共用 loader；
- A/B、回滚、恢复；
- 使用 U-Boot 通用启动框架。

对“固定一块板、自己写 loader、完全控制布局”的项目，FIT 不是必需的。
一个简单自定义头即可：

```c
struct boot_hdr {
    u32 magic;
    u32 load_addr;
    u32 entry;
    u32 size;
    u32 crc32;      /* 或 sha256 */
    u32 version;
};
```

代价是以后若需要安全启动、A/B、回退、多镜像配置，就要自己重新实现 FIT
已经解决的问题，或者再引入类似机制。

### 12.5 对当前项目的意义

当前板子使用 FIT 不是因为 RV1106 BootROM 需要，而是因为：

- vendor SPL 编译了 `CONFIG_SPL_LOAD_FIT=y`，所以 `uboot.img` 要做成 FIT；
- vendor U-Boot 使用 `boot_fit`，所以 `boot.img` 要做成 FIT；
- Rockchip vendor 启动链统一用 FIT 承载 hash、DTB、resource、loadables。

换成自写 SPL/BOOT 后：

- 第一级 IDBlock 仍受 BootROM 约束；
- SPL 之后的镜像格式可自行选择；
- 不用 FIT 也可以，但需自己负责完整性、版本、压缩、配置选择和恢复；
- 如果未来要做安全启动或复杂升级，可以借鉴 FIT 的设计，或裁剪一个
  最小 FIT 解析器回来。

## 13. 直接启动 Linux

“直接启动 Linux”指不再经过 U-Boot 的 `bootm`/`boot_fit` 和 FIT 解析，
由自写 SPL/BOOT 直接把 zImage 与 DTB 放入内存，设置好 bootargs 与 CPU
寄存器后跳进内核。

### 13.1 当前板子的内核产物

实测当前构建产物：

```text
zImage:
  output/boards/pro-max-nand-uvc/build/work/objs_kernel/arch/arm/boot/zImage
  大小 3509600 (0x358d60)
  偏移 0x24 处 magic = 0x016f2818

DTB:
  output/boards/pro-max-nand-uvc/build/work/sysdrv/bin/board_uclibc_rv1106/rv1106g-luckfox-pico-pro-max.dtb
  大小 73835
```

当前 `boot.img` 是 FIT，包含：

- `fdt`：上面的 73835 字节 DTB，hash 与之完全一致；
- `kernel`：上面的 zImage（compression=none，data-size=3509600）；
- `resource`：112128 字节多文件镜像，包含 `rk-kernel.dtb` 和 logo，
  仅 U-Boot 阶段需要，直接启动 Linux 可以不用。

U-Boot 环境变量中的实际加载地址来自 `rv1106_common.h`：

```config
kernel_addr_r=0x00008000
fdt_addr_r=0x00c00000
ramdisk_addr_r=0x000e0000
```

`boot.img` FIT 中 kernel/fdt 的 `load` 是 `0xffffff01`/`0xffffff00` 占位符，
Rockchip U-Boot 的 `fit_image_pre_process()` 会按 `kernel_addr_r`、
`fdt_addr_r` 改写成实际地址。板端 `/proc/iomem` 也确认：

```text
00008000-006b1fff : Kernel code
006ea000-0077e4ab : Kernel data
```

### 13.2 ARM Linux 启动协议

直接启动需要对内核满足 ARM 32-bit Linux 启动协议：

```text
r0 = 0
r1 = machine type（DT-only 平台可传 0xffffffff，或沿用 U-Boot 的 machid）
r2 = DTB 在 RAM 中的物理地址
```

CPU 状态要求：

- ARM 状态进入；
- SVC 模式；
- IRQ/FIQ 关闭；
- MMU 关闭；
- D-cache 关闭（I-cache 可开，最简做法是都关）。

调用方式示意：

```c
typedef void (*kernel_entry_t)(int zero, int arch, unsigned int params);

kernel_entry_t entry = (kernel_entry_t)kernel_addr;
entry(0, 0xffffffff, dtb_addr);
```

### 13.3 关键坑：zImage 加载地址与 loader 自身重叠

当前 `custom-boot` 链接在 `0x00200000`，而 zImage 大小 `0x358d60`。
如果按 U-Boot 的方式把 zImage 加载到 `0x00008000`：

```text
0x00008000 ~ 0x00360d60
```

这个范围包含 `0x00200000`，会覆盖正在运行的 loader。U-Boot 能这样做是因为
它在启动前会把自己重定位到高地址：

```text
Relocation Offset: 0x0fd80000
```

自写 loader 有两种解决方式：

**方式 A：把 zImage 放在高地址，最省事**

```text
custom-boot: 0x00200000（不动）
zImage:      0x02000000（32 MiB 处，ARM 文档也建议 32 MiB 以上）
DTB:         0x00c00000（12 MiB 处，与当前 U-Boot 一致）
```

zImage 自己负责解压，解压后的内核仍会落到低地址：

```text
Kernel code 0x00008000 ~ 0x006b1fff
Kernel data 0x006ea000 ~ 0x0077e4ab
```

解压过程覆盖 `0x00200000` 的 loader 和 `0x003ff000` 的栈没有关系，因为此时
CPU 已经在 zImage 中运行，不会再回到 loader。

**方式 B：完全沿用 U-Boot 地址**

如果一定要把 zImage 加载到 `0x8000`、DTB 放到 `0xc00000`，需要先像 U-Boot
一样把 loader 自己重定位到高内存再跳转。第一阶段没必要这样做。

### 13.4 bootargs 必须补齐

当前 DTB 的 `/chosen/bootargs` 只有静态部分：

```text
earlycon=uart8250,mmio32,0xff4c0000 console=ttyFIQ0 rootwait
snd_soc_core.prealloc_buffer_size_kbytes=16 coherent_pool=0 log_buf_len=1M
```

但板子实际 `/proc/cmdline` 还包含：

```text
user_debug=31
storagemedia=mtd androidboot.storagemedia=mtd androidboot.mode=normal
mtdparts=spi-nand0:256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)
ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs rk_dma_heap_cma=66M
androidboot.fwver=uboot-12/25/2026
```

说明：

- `user_debug=31` 来自内核 `CONFIG_CMDLINE="user_debug=31"` +
  `CONFIG_CMDLINE_EXTEND=y`，内核会自动带上，不需要写进 DTB；
- `mtdparts=...` 来自 `env.img`，没有它内核不会创建对应 MTD 分区；
- `ubi.mtd=6 root=ubi0:rootfs rootfstype=ubifs` 用于挂载 rootfs；
- `storagemedia=...`、`androidboot.*` 可先保持原样，避免用户空间脚本行为变化；
- `androidboot.fwver` 对内核启动不是必需，但为行为一致可保留。

直接启动时可以：

1. 预先准备一份把完整 `bootargs` 写进 `/chosen/bootargs` 的测试 DTB；或
2. 在 bootloader 里修改 DTB 的 `/chosen/bootargs` 属性。

建议先做离线准备好 DTB 的最小原型，再补运行时 FDT 修改。

### 13.5 还需要补 SPI NAND 读取

当前 `custom-boot` 位于 `uboot` 分区（512 KiB），放不下 3.5 MiB 的 zImage。
典型布局是：

```text
uboot 分区：custom-boot
boot 分区：自定义简单头 + zImage + DTB（或固定偏移分别存放）
```

`boot` 分区当前从 1 MiB 开始、大小 4 MiB。`custom-boot` 还需要：

1. 初始化或复用 SFC / SPI NAND 控制器；
2. 读取 `boot` 分区固定偏移；
3. 解析自定义头，或按固定偏移直接读取 zImage/DTB；
4. 处理 SPI NAND 页读、ECC、坏块（原型阶段可先假设 boot 分区无坏块）；
5. 准备带完整 bootargs 的 DTB；
6. 按 ARM Linux 启动协议跳转。

原型阶段也可以先用 Linux 的 `nandwrite` 把 zImage/DTB 写入 `boot` 分区，
验证失败再用整包 `update.img` 恢复。

### 13.6 相比 U-Boot 直接启动省掉的逻辑

- `boot.img` 的 FIT 头与 hash 校验；
- U-Boot 的 `bootm` / `boot_fit` FIT 解析；
- `resource.img`、logo、`rk-kernel.dtb` 二次提取；
- `env.img` 的 `mtdparts` / `sys_bootargs` 读取（可硬编码到 bootargs）；
- `bootm-no-reloc` 等 U-Boot 特殊参数。

内核本身、DTB、Buildroot 的 UBIFS rootfs 和分区布局都可以保持不变。
loader 只需要负责把 zImage 与 DTB 放入内存、准备 bootargs 并按协议跳转。

## 14. SPL 直接启动 Linux

SPL 可以直接跳转 Linux，不必经过 U-Boot proper。当前项目有两条路线：

### 14.1 复用 vendor SPL 的 thunder boot

仓库里已有 Rockchip `SPL_KERNEL_BOOT`（thunder boot）配置：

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

当前本板配置没有启用：

```config
# CONFIG_SPL_KERNEL_BOOT is not set
```

所以当前链路是：

```text
SPL -> U-Boot proper -> Linux
```

启用后正常启动变为：

```text
SPL -> 从 boot 分区加载 kernel/DTB -> 直接跳 Linux
```

`arch/arm/mach-rockchip/spl.c` 的 `spl_next_stage()` 在正常模式下选择内核：

```c
default:
    spl->next_stage = SPL_NEXT_STAGE_KERNEL;
```

而以下情况会回退 U-Boot proper：

- 按住恢复键 / BOOT 键；
- 串口发送 Ctrl+C；
- boot mode 为 `loader`、`fastboot`、`charging`、`UMS`、`DFU`；
- 其他恢复/低电场景。

`common/spl/spl_fit.c` 的 `spl_load_kernel_fit()` 从 `boot` 分区读取
FIT，取 `fdt`、`kernel`、`ramdisk`，加载校验后通过 `boot_jump_linux()`
进入内核。因此 vendor thunder boot 仍然依赖 FIT 格式的 `boot.img`，但正常
启动路径已经不再执行 U-Boot proper。

启用时不能只改一个宏，还需要配套的 DTS、loader ini、trust ini、FIT 大小
和分区布局；当前板子的普通配置与 thunder boot 配置是两套。

### 14.2 自写 SPL 直接启动 Linux

如果 SPL 也是自己写的，可以完全不要单独的 BOOT 阶段：

```text
BootROM -> IDBlock(rkbin DDR + 自写 SPL) -> 自写 SPL -> Linux
```

自写 SPL 需要完成：

1. 复用 rkbin 的 DDR 初始化固件；
2. 初始化或使用 SFC / SPI NAND；
3. 从固定偏移读取 zImage 和 DTB 到 RAM；
4. 准备 bootargs（可硬编码或修改 DTB）；
5. 关闭中断/MMU/cache，设置 `r0=0`、`r1`、`r2=dtb_addr`；
6. 跳转 zImage。

这样可以去掉 U-Boot proper、FIT、`env.img`、`resource.img` 和第二级
bootloader 分区，但需要自己负责：

- SPI NAND 驱动、ECC、坏块处理；
- 镜像完整性/版本检查；
- 失败回退、下载/恢复入口；
- 镜像更新流程。

### 14.3 SPL 直接启动时的地址约束

当前 vendor SPL 的链接与内存布局：

```text
SPL 链接地址：0x00000000 附近
SPL BSS / 栈：0x001fe000 一带
CONFIG_SPL_MAX_SIZE：0x28000（160 KiB）
当前 SPL 二进制：约 158 KiB（161666 字节）
```

因此不能把 zImage/DTB 放到会覆盖 SPL 自身的位置。直接启动 Linux 时可采用：

```text
zImage: 0x02000000（32 MiB 处）
DTB:    0x00c00000（12 MiB 处）
```

内核最终解压到：

```text
Kernel code: 0x00008000 ~ 0x006b1fff
Kernel data: 0x006ea000 ~ 0x0077e4ab
```

跳转后内核覆盖 SPL 代码区域没有关系，此时 CPU 已经在 zImage 中运行。
zImage 的加载地址必须避开 SPL 当前正在执行和使用的区域。

### 14.4 取舍

优点：

- 启动链最短，启动更快；
- 不需要 U-Boot、FIT、环境变量和脚本；
- 代码量可以很小，适合学习裸机启动全流程；
- 直接理解 DDR 初始化之后到 Linux 入口的过程。

代价：

- SPL 空间有限；
- 没有 U-Boot 命令行、网络、USB、文件系统等调试工具；
- 修改 SPL 意味着修改 `idblock` 分区，出错后更依赖 Maskrom 恢复；
- 失败回退、A/B、升级、串口交互要自己实现。

实际工程常用组合：

```text
正常启动：vendor SPL（SPL_KERNEL_BOOT）直接进 Linux
异常/恢复：回退 U-Boot proper，保留 Maskrom 救砖
```

### 14.5 本项目的实验路线

**路线 A：先试 vendor thunder boot**

给 Pro Max 增加一组类似 `spi_nand_tb` 的板级配置，启用
`CONFIG_SPL_KERNEL_BOOT=y`，配套 DTS、loader ini、trust ini、FIT 大小和
分区，验证 SPL 直接从 `boot` 分区加载 FIT 启动 Linux，同时验证恢复键/
loader mode 仍可回退 U-Boot。这条路线最快验证“SPL 直接启动 Linux 在本板
可行”。

**路线 B：自写 SPL 直接启动 Linux**

在 `project/custom-boot` 基础上继续：

- 把 vendor SPL 的 FIT 加载替换成自写 SPL；
- 先复用 rkbin DDR 初始化和 IDBlock 打包；
- 自写 SPL 直接读 `boot` 分区的裸 zImage + DTB；
- 硬编码或生成完整 bootargs；
- 按 ARM Linux 启动协议跳转；
- 保留 `brom`/Maskrom 恢复路径。

最终启动链：

```text
BootROM
  -> rkbin DDR init + 自写 SPL（IDBlock）
  -> 自写 SPL 读取自定义 kernel/DTB 格式
  -> ARM Linux
```

路线的学习价值更高；路线 A 更接近现有 Rockchip 工程方案。

## 15. 相关文件

- `project/custom-boot/README.md`
- `project/custom-boot/start.S`
- `project/custom-boot/uart.c`
- `project/custom-boot/main.c`
- `project/custom-boot/link.ld`
- `project/custom-boot/boot.its`
- [RV1106 U-Boot 启动流程](uboot-rv1106.md)
- [修改设备树](../customization/device-tree.md)
