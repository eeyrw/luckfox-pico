# custom-boot sample

最小硬编码 bootloader 示例：由现有 vendor SPL 从 `uboot` 分区的 FIT 加载到
`0x00200000` 并执行。当前只验证加载、串口输出、交互命令和恢复路径，还不会加载
Linux。

硬编码项的原始语义、出处和推导过程见
[`docs/topics/custom-boot.md`](../../docs/topics/custom-boot.md)。

## 当前硬编码项

- 加载/入口地址：`0x00200000`
- 栈顶：`0x003ff000`
- 调试串口：UART2 `0xff4c0000`，115200 8N1
- 进入 Maskrom 的 boot mode 寄存器：`GRF 0xff020200`
- CRU 冷复位寄存器：`0xff3b0c08`

## 构建

工具链固定为 `arm-rockchip830-linux-uclibcgnueabihf`，默认使用当前板的 mkimage：

```bash
cd project/custom-boot
make
```

产物：

- `custom-boot.bin`：约 2 KB 裸机程序
- `uboot.img`：256 KiB，含 custom-boot 和占位 FDT 的 FIT 镜像

构建依赖：

- `output/boards/pro-max-nand-uvc/build/work/uboot/u-boot/tools/mkimage`
- 主机 `dtc`

## 上板验证

1. 备份板上 `mtd2`（uboot 分区）。
2. 将 `uboot.img` 写入 `/dev/mtd2`：

```sh
flash_erase /dev/mtd2 0 0
nandwrite -p /dev/mtd2 /tmp/custom_uboot.img
sync
```

3. 串口 115200 8N1 可以看到 SPL 加载并跳转：

```text
## Checking custom-boot 0x00200000 ... sha256(...) + OK
## Checking fdt 0x002007dc ... sha256(...) + OK
Jumping to U-Boot(0x00200000)

========================================
  custom-boot sample on Luckfox RV1106
  loaded by vendor SPL at 0x00200000
========================================
[OK] UART2 works from custom code
type 'h' for commands
cboot>
```

4. 串口命令：

| 命令 | 作用 |
| --- | --- |
| `h` / `help` | 帮助 |
| `i` / `info` | 打印加载地址、UART 地址、boot mode 寄存器、构建时间 |
| `x` / `dump` | 打印 `0x00200000` 前 8 个字 |
| `b` / `brom` | 写 `BOOT_BROM_DOWNLOAD` 并复位，进入 BootROM/Maskrom |
| `r` / `reset` | 正常复位，重新进入 SPL → custom-boot |

## 恢复原始 U-Boot

在 `cboot>` 输入 `b` 进入 Maskrom，然后可从主机确认：

```bash
lsusb | grep 2207
```

实测在 Maskrom 下 `upgrade_tool di -u uboot.img` 虽然返回成功，但 SPI NAND
分区内容没有可靠更新；使用整包恢复最稳：

```bash
./rkflash.sh update
```

整包恢复后确认 `mtd2` 前 256 KiB 的 sha256 与原始 `uboot.img` 一致，并正常进入
Linux 和 SSH。
