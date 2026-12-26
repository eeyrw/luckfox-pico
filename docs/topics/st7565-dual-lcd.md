# 双 ST7565 192×64 LCD 调试记录（已放弃该屏幕）

> **后续**：该屏幕已换成 4.2" 300×400 ST7305 反射屏，接入进展与待办见
> [ST7305 屏幕接入与待办](st7305-lcd.md)。

> **状态（2026-12-25）**：屏幕已经可以正常显示测试图案，但以下问题始终没有解决：
>
> - 1px 棋盘格正相/反相都几乎看不出图案；
> - 1px 横条纹显示异常；
> - 左右半屏亮度/对比度不一致，换屏后依旧存在。
>
> 最终决定**放弃这块屏幕**，不再继续投入硬件/驱动排查。驱动、测试程序和
> pattern 仍保留在仓库中，作为后续复用或对照记录。

本文记录 LuckFox Pico Pro Max（RV1106G3 / SPI NAND / Buildroot / UVC solution）
上调试一块 192×64 双控制器 ST7565 兼容 COG 液晶的过程、结论和踩坑。

## 1. 硬件与接线

| 项目 | 内容 |
| --- | --- |
| 屏幕 | 192×64 单色负显蓝底白字 LCD，双控制器（厂商资料：ST7565×2，1/64 duty，1/9 bias） |
| 控制器 | 左右各 96 列，共两片兼容 ST7565S/ST7567 的 COG 控制器 |
| SPI | `spi0`，4MHz，mode 0，只用硬件 SCLK/MOSI |
| 片选 | 驱动用 GPIO 手动控制；index 0 = 物理左半屏 GPIO1_D2（参考代码 CS2，pin 9），index 1 = 物理右半屏 GPIO1_C0（参考代码 CS1，pin 12） |
| DC/A0 | GPIO2_B1，高电平 = 数据，低电平 = 命令 |
| RESET | GPIO1_C3（pin 51），低有效 |
| 背光 | 无背光接线 |

说明：

- 8MHz 时 SCK 质量差，降到 4MHz 后 SPI 波形正常；驱动初始化阶段还会临时降到
  500kHz 配置，再恢复 4MHz。
- `panel-cs-gpios`、`dc-gpios`、`reset-gpios`、`sitronix,*` 属性都定义在
  `project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`。
- 硬件 SPI 的 CS 没复用，`&spi0` 的 pinctrl 只有 `spi0m0_clk` 和 `spi0m0_mosi`。

## 2. 软件实现位置

| 文件 | 作用 |
| --- | --- |
| `project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/st7565-dual.c` | 独立维护的 DRM KMS 驱动源码（不是 patch） |
| `project/patches/linux/5.10.160/0006-drm-add-st7565-dual-panel-driver.patch` | 只负责 Kconfig/Makefile 注册 |
| `project/profiles/features.mk` | `st7565` feature：kernel source overlay + kernel defconfig fragment + rootfs overlay |
| `project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi` | LCD 节点、引脚、SPI 频率、对比度/bias 等 DT 参数 |
| `project/solutions/uvc/app/rk_lcd_preview/rk_lcd_pattern.c` | 1-bit pattern 循环测试程序 |
| `project/rootfs/overlays/overlay-luckfox-buildroot-pro-max-st7565/etc/init.d/S99z-lcd-preview` | 开机启动 pattern 或 preview |

当前 target（`BoardConfig-pro-max-nand-uvc.mk`）启用了 `st7565` feature，因此
默认固件会加载 `st7565-dual.ko` 并由 `S99z-lcd-preview` 自动启动：

- 若存在 `/oem/enable_lcd_preview`：启动 `/oem/usr/bin/rk_lcd_preview`，日志
  `/tmp/lcd_preview.log`；
- 否则启动 `/oem/usr/bin/rk_lcd_pattern /dev/dri/card0 2`，日志
  `/tmp/lcd_pattern.log`。

## 3. 驱动行为

### 3.1 数据路径

- 只暴露 `DRM_FORMAT_XRGB8888`（5.10 内核没有 1bpp fourcc）；
- XRGB8888 → gray8（`(3R + 6G + B) / 10`）；
- 默认 **关闭 dithering**（`dither=N`），使用固定阈值 `gray >= 128` 输出 1-bit；
- 像素极性：framebuffer 亮/高灰 → RAM bit 1 → 物理白点；framebuffer 暗/0 →
  RAM bit 0 → 蓝底；
- 转置为 ST7565 的 page/column 布局：每字节竖直 8 个像素，每片 8 页 × 96 列 =
  768 字节。

### 3.2 初始化序列

已按参考例程（`/home/yuan/下载/安鑫VTM19264G8液晶源代码/main.c`）对齐：

1. RST 拉低 2ms → 拉高 2ms；
2. 两片发 `0xE2` 软件复位，延时 2ms；
3. 两片发 `0xAE` 关显示；
4. 先右半屏（chip1）后左半屏（chip0），每片依次发送：
   ```text
   0xA2  1/9 bias
   0x24  V5 regulator internal resistor ratio
   0x81  Electronic Volume mode
   0x29  EV = 0x29
   0xA0  ADC normal
   0xC8  COM scan reverse
   0x2F  booster + regulator + follower on
   0x40  display start line 0
   0xE0  read-modify-write mode
   ```
5. 清屏：每个 page 对每片控制器写满内部 **132 列** × 8 页的 `0x00`；
6. 两片 `set_pos(0,0)`；
7. 右半屏 `0xAF` → 左半屏 `0xAF` 开显示。

### 3.3 页/列地址与刷新

正常刷新 `st7565_flush_both()` 每页、每片都重新发送：

```text
0xB0 | page         page address
0x00 | col_low      column address low
0x10 | col_high     column address high
96 字节数据         只写可见 96 列
```

所以不会跨 page 连续写，也不会把 132 列 DDRAM 写满后误写到下一行。当前
`sitronix,column-offset = <0>`，可见区域使用每片内部列 `0..95`，内部 `96..131`
只在初始化清屏时清零。

## 4. Pattern 测试

`rk_lcd_pattern` 默认每 2 秒循环 18 个 raw 1-bit pattern：

```text
all_off, all_on, left_on, right_on,
checker_1px, checker_1px_inv, checker_2px, checker_4px,
vstripe_1px, hstripe_1px, hstripe_2px, hstripe_4px,
vstripe_2px, vstripe_4px,
block_checker_16, dot_grid_16, border_2px, checker_1px_frame
```

观察结果：

- `all_off` / `all_on` / `left_on` / `right_on` 能显示，说明驱动、SPI、片选和
  基本地址映射是通的；
- `vstripe_1px` 相对正常；
- `checker_1px`、`checker_1px_inv` 正反相都几乎看不出图案；
- `hstripe_1px` 显示不正常；
- 换成 2px/4px 的横条纹和棋盘格用于区分“像素太细视觉混色”还是“列串扰/面板
  问题”；
- 左右半屏亮度/对比度不一致，换过屏幕后仍然存在。

从驱动数据看：

- `checker_1px` 转换后的每列字节交替为 `0x55 / 0xAA`；
- `checker_1px_inv` 交替为 `0xAA / 0x55`；
- 每列竖直 8 个像素里 4 亮 4 灭，整页每列都是 50% 点亮密度；
- `vstripe_1px` 的每一列要么全亮（`0xFF`）要么全灭（`0x00`）。

这类图案属于被动矩阵 STN 的重负载工况。查询资料后的结论是：

- ST7565/ST7565S 手册在校准 C1/C2 和 V1~V5 时就使用横条纹等重负载图案；
- 1/64~1/65 duty、1/9 bias 的无源矩阵理论 ON/OFF RMS 电压比余量很小
  （约 13%），列交叉偏压/列串扰会明显压缩棋盘格和 1px 横条纹的对比度；
- 同一列点亮的像素数量会影响该列对比度，COG 屏的 V1~V5 电容、走线和两颗控制器
  一致性也会导致局部对比度差异；
- 但这只能解释“为什么这些图案最难显示”，不能排除屏幕本身/COG 绑定/电容/
  两颗控制器差异导致的硬件问题。

## 5. ST7565 / ST7565S / ST7567 命令差异

厂商资料写的是 **ST7565×2**，但模块常见兼容型号还有 ST7565S、ST7567。排查中发现
一个容易踩错的差异：

### 5.1 Set Booster `0xF8`

| 芯片 | `0xF8` 的含义 |
| --- | --- |
| 原始 ST7565（Ver 1.0a） | 落在 Test 命令 `1111 ****`，手册要求不要使用；booster 升压比由 CAP1/CAP2/CAP3 外部电容接法决定（2x/3x/4x） |
| ST7565S | Booster ratio set；数据 `0x00`=2x/3x/4x，`0x01`=5x，`0x03`=6x |
| ST7567 | Set Booster；数据 `0x00`=X4，`0x01`=X5 |

因此：

- 当前驱动**默认不发送 `0xF8`**，以适配原始 ST7565；
- `sitronix,booster` DT 属性保留为可选项，只有显式配置时才发送；
- DTS 中已注释掉 `sitronix,booster = <1>`；
- 历史提交 `b676e043b` 曾加入默认 X5，后来基于厂商“ST7565×2”资料在
  `1bbb2d967` 撤回为默认不发送。

如果后续确认芯片确实是 ST7565S/ST7567，可在 DTS 中打开：

```dts
sitronix,booster = <1>;   /* 发送 0xF8 0x01，选择 5x */
```

### 5.2 Duty 与 Bias

- 厂商资料：1/64 duty，1/9 bias；
- 原始 ST7565 数据手册：64 条显示 COM（COM0~COM63）+ COMS 指示符行，因此控制器
  标称 **1/65 duty**；厂商常按 64 行可见像素写成 1/64 duty；
- duty 由模块的 `SEL3/SEL2/SEL1` 硬件引脚选择，没有软件 duty 命令；
- `0xA2` 在 1/65 duty 下选择 **1/9 bias**，与厂商资料一致。

### 5.3 Set EV 与电阻比

当前 DT：

```dts
sitronix,regulator-ratio = <0x24>;   /* 1 + Rb/Ra = 5.0 */
sitronix,contrast = <0x29>;          /* EV = 41 */
```

ST7565/ST7565S/ST7567 的 V5 计算形式一致：

```text
V5 = RR × (99 + EV) / 162 × 2.1V
```

当前值：

```text
RR = 5.0, EV = 41
V5 = 5.0 × (99 + 41) / 162 × 2.1 ≈ 9.07V
```

参考值：

- ST7565 复位默认 EV = `0x20`（32），约 `8.49V`；
- 手册建议 EV 接近中间值 `0x1F`（31），约 `8.43V`；
- 参考例程使用 `0x29`（41），约 `9.07V`。

如果后续重新调试类似屏幕，可以把 EV 降到 `0x20`/`0x1F` 观察对比度和串扰变化，
但本次没有继续做该实验，直接决定放弃屏幕。

## 6. 左右亮度差排查

已做过的软件/驱动侧检查：

- 对齐参考初始化顺序和双 CS 切换顺序；
- 每个 page、每颗芯片都重新设置 page/column 地址；
- 初始化时清空完整 132 列 DDRAM；
- 检查 GPIO 配置和输出寄存器（GPIO1_C0/C3/D2、GPIO2_B1）正常；
- 4MHz SPI，降低到 500kHz 初始化；
- 关闭 dithering，排除灰度算法影响；
- 用 `all_on`、`left_on`、`right_on` 等 pattern 对比左右半屏；
- 更换过屏幕，左右亮度差依旧存在。

未解决的问题：

- 两颗 COG 控制器的 V1~V5 电容/走线/内部 booster 差异；
- 屏体/COG 绑定/FPC 接触或供电/地回流差异；
- 对比度、偏压和列负载共同作用导致的视觉亮度差。

最终判断继续排查需要逻辑分析仪/示波器测量 V1~V5、VOUT、C1/C2 节点和面板
FPC，收益不高，因此放弃该屏幕。

## 7. 部署踩坑：`/oem` 文件掉电变 0 字节

一次在板端用 `cat > /tmp/...` 后直接 `mv` 到 `/oem/usr/bin/rk_lcd_pattern`，没有
执行 `sync`，重启后文件变成 0 字节：

```text
-rwx------ 1 root root 0 /oem/usr/bin/rk_lcd_pattern
```

开机脚本执行失败，日志出现：

```text
rk_lcd_pattern: applet not found
```

处理方式：

- 覆盖 `/oem` 文件后必须 `sync`；
- 更可靠的是重新构建完整固件并执行 `./rkflash.sh update` 烧写整个 FLASH；
- 写入后检查 `ls -l`、`md5sum` 和进程状态。

## 8. 复现与调试命令

构建目标：

```bash
export PATH="/home/yuan/.local/opt/go/bin:$PATH"
./build.sh --board BoardConfig-pro-max-nand-uvc.mk kernel
./build.sh --board BoardConfig-pro-max-nand-uvc.mk modules
./build.sh --board BoardConfig-pro-max-nand-uvc.mk rootfs
./build.sh --board BoardConfig-pro-max-nand-uvc.mk firmware
```

完整烧写：

```bash
export BOARD_PASSWORD=luckfox BOARD_HOST=172.32.0.93
source project/scripts/debug/board-common.sh
setup_board_auth
./project/scripts/debug/enter-loader.sh --wait
./rkflash.sh update
```

板端检查：

```bash
ps | grep rk_lcd | grep -v grep
head -20 /tmp/lcd_pattern.log
cat /sys/module/st7565_dual/parameters/dither
ls -l /oem/usr/ko/st7565-dual.ko /oem/usr/bin/rk_lcd_pattern
cat /sys/class/spi_master/spi0/statistics/bytes
dmesg | grep -i st7565
```

启动/停止 pattern：

```bash
/etc/init.d/S99z-lcd-preview stop
/etc/init.d/S99z-lcd-preview start
/etc/init.d/S99z-lcd-preview restart
```

## 9. 当前状态与历史提交

最终决定：不再继续使用/调试该 LCD 模组；仓库中保留驱动和测试程序。

关键提交（均已推送到 `origin/main`）：

```text
1bbb2d967 fix(st7565): do not send ST7567 Set Booster to ST7565 by default
b676e043b feat(st7565): program booster ratio before power on
3c90fa876 feat(st7565): add 2px/4px horizontal stripe patterns
e33520f95 feat(st7565): add 1px checkerboard framed pattern
0f4f0498c feat(st7565): add inverted and 2px/4px checkerboard patterns
2715c8a3b feat(st7565): add raw 1-bit pattern tests and disable dithering by default
```

最终烧写的完整固件（撤回 Set Booster 之后）：

```text
update.img sha256 = bc82b1af9e9feb34a024963a39e3b95eb5bcd9b8f4b238ba1a8cbb020e750c94
st7565-dual.ko md5 = 9e539e5ff5d0c489bec83f6ed793840b
```

板端确认：

- `st7565-dual.ko` 正常加载；
- `rk_lcd_pattern` 正常运行，18 个 pattern 每 2 秒循环；
- 默认不发送 `0xF8`；
- DT 不包含 `sitronix,booster`。

## 10. 后续若重试的建议

1. 先确认模块控制器丝印/厂商完整规格书到底是 ST7565、ST7565S 还是 ST7567；
2. 确认模块 CAP1/CAP2/CAP3 的升压接法，以及 VOUT/V5 负载能力；
3. 确认驱动与面板 FPC 的供电、地回流、V1~V5 滤波电容；
4. 尝试 EV 从 `0x29` 降到 `0x20`/`0x1F`，观察 1px 横条纹/棋盘格和左右亮度差；
5. 如果是 ST7567/ST7565S，可打开 DTS `sitronix,booster = <1>` 对比 X4/X5；
6. 用示波器/逻辑分析仪观察 CS/DC/SCK、VOUT/V5/V1~V4 以及两颗控制器供电；
7. 换用带 FPC 连接器、资料完整的同尺寸屏，避免继续在来源不明的 COG 屏上投入。

## 11. 参考资料

本地资料：

- `/home/yuan/下载/ST7567.pdf`（ST7567 数据手册）
- `/home/yuan/下载/Sitronix_ST7565S_v0.6b.pdf`（ST7565S 数据手册）
- `/home/yuan/下载/安鑫VTM19264G8液晶源代码/main.c`（厂商参考例程）
- 本次临时提取的原始 ST7565 手册：`newhavendisplay.com/content/app_notes/ST7565.pdf`

相关网页：

- ST7565 列串扰/条纹讨论：
  https://electronics.stackexchange.com/questions/476474/what-would-cause-streaking-in-graphics-lcd-display
- ST7565P 对比度不均匀（Newhaven 官方支持）：
  https://support.newhavendisplay.com/hc/en-us/community/posts/16192530148375
- ST7565R 显示异常/ghosting：
  https://forum.arduino.cc/t/problem-solved-st7565r-lcd-going-haywire-with-adafruit-code/84604
- ST7565 `0xF8` 属于 Test 命令的讨论：
  https://github.com/olikraus/u8g2/issues/309
- Microchip AN658（LCD 驱动/RMS/串扰基础）：
  http://ww1.microchip.com/downloads/en/AppNotes/00000658B.pdf
- ST7565S 控制器页面：
  https://www.crystalfontz.com/controllers/Sitronix/ST7565S/301
- ST7567 控制器页面：
  https://www.crystalfontz.com/controllers/Sitronix/ST7567/303
