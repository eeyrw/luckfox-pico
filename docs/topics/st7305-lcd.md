# 4.2" 300×400 ST7305 反射屏接入与待办

> **状态（2026-12-26）**：屏幕模组尚未到货，软件链路已先接入并完成
> 内核/模块/DRM 初步验证；硬件显示和 TE 待屏幕到货后验证。

## 1. 硬件结论

| 项目 | 内容 |
| --- | --- |
| 模组 | 4.20" 300×400 单色反射式 TFT |
| 驱动 IC | 卖家确认 ST7305；参考面板配置 `wlk,w420hc018mono-12z` |
| 接口 | 4-wire SPI（SCLK/MOSI/CS + DC/RESET） |
| TE | 输出帧同步信号，接 Pro Max 空闲 GPIO 做输入中断 |
| 背光 | 无背光 |
| 原屏幕 | 双 ST7565 192×64 已放弃，代码保留在仓库中 |

### 已确认接线

| ST7305 模组 | Pro Max 引脚 | 说明 |
| --- | --- | --- |
| SCL/SCLK | `GPIO1_C1` | SPI0_M0_CLK |
| SDA/MOSI | `GPIO1_C2` | SPI0_M0_MOSI |
| CS | `GPIO1_C0` | 原生 `SPI0_M0_CS0` |
| DC/A0 | `GPIO2_B1` | GPIO 输出，高 = data |
| RES/RSTB | `GPIO1_C3` | GPIO 输出，低有效 |
| TE | `GPIO1_D2` | 原双 ST7565 的 CS2 释放出来；GPIO 输入，上升沿中断 |
| VCC | 3.3V | |
| GND | GND | 必须共地 |

SPI 初始频率设为 **4 MHz**（原 ST7565 在 8MHz 时信号裕量偏差）。等显示和 TE
验证正常后，再尝试提高到 10/20MHz。

## 2. 驱动与面板参数

使用参考工程 `IotaHydrae/st7305-kernel-drivers` 中适配 Luckfox Linux 5.10.160 的
ST7305 DRM 驱动，整理进板级 kernel source overlay：

```text
project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/
  st7305_drv.c
  dither.c
  dither.h
  st7305-pack.h
  st7305-rotation.h
```

注册 patch：

```text
project/patches/linux/5.10.160/0008-drm-add-st7305-panel-driver.patch
```

Kconfig/Makefile 注册 `CONFIG_DRM_ST7305`，模块名 `st7305.ko`，依赖
`drm_mipi_dbi.ko`。

当前选用的 300×400 ST7305 面板 descriptor：

```text
compatible   = "wlk,w420hc018mono-12z"
resolution   = 300x400
caset        = 0x12..0x2a
raset        = 0x00..0xc7
page_size    = 75
page_count   = 200
bufsize      = 15000 bytes/frame
pack_row     = st7305_pack_row
set_bit_is_black = true
partial_refresh  = true
init         = w420hc018mono_12z_init
```

TE 行为：

- 初始化时发送 `MIPI_DCS_SET_TEAR_ON (0x35)` + `0x00`（V-blanking only）；
- `te-gpios` 注册上升沿中断；
- 每次写 GRAM 前等待 TE，200ms 超时后打印警告并跳过 TE，直到面板重新初始化；
- 没有 `te-gpios` 时驱动会发送 `0x34`（TE off）；
- 参考驱动当前使用 `IRQF_TRIGGER_RISING`，上板后需验证实际 TE 波形/边沿。

## 3. 已完成改动

### 内核与配置

- 新增 `project/boards/rv1106/luckfox-pico-pro-max/linux/config/rv1106-st7305.config`：
  - `CONFIG_DRM_ST7305=m`
  - 关闭 `FB_TFT`、`SPI_SPIDEV`、`FRAMEBUFFER_CONSOLE`、`DRM_FBDEV_EMULATION`
  - 禁用旧 `CONFIG_DRM_ST7565_DUAL`
- 驱动源码 overlay 和 `0008-drm-add-st7305-panel-driver.patch` 已加入。
- 当前 `rv1106-st7305.config` 和旧 ST7565 fragment 一起使用，以保留工作区里
  尚未提交的 `PCF8574/HD44780` 配置（`CONFIG_GPIO_PCF857X/AUXDISPLAY/HD44780`）；
  后续整理提交时再考虑拆分独立 HD44780 fragment。

### Feature、target 与设备树

- `project/profiles/features.mk` 新增 `st7305` feature：
  - 注册 kernel source overlay；
  - 追加 `rv1106-st7565-dual.config rv1106-st7305.config`；
  - 追加 rootfs overlay `overlay-luckfox-buildroot-pro-max-st7305`。
- Pro Max 目标切换为 `st7305`：
  - `BoardConfig-pro-max-nand-uvc.mk`
  - `BoardConfig-pro-max-nand-audio-rt.mk`
  - `BoardConfig-pro-max-sd.mk`
- `project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`：
  - `&spi0` 增加 `spi0m0_cs0`，`num-cs = <1>`；
  - 旧 `st7565@0` 替换为 `st7305@0`；
  - `compatible = "wlk,w420hc018mono-12z"`；
  - `spi-max-frequency = <4000000>`；
  - `reset-gpios = GPIO1_C3 (ACTIVE_LOW)`；
  - `dc-gpios = GPIO2_B1 (ACTIVE_HIGH)`；
  - `te-gpios = GPIO1_D2 (ACTIVE_HIGH)`；
  - 新增 `st7305_pins` pinctrl。
- 保留了工作区未提交的 `rv1106g-luckfox-pico-pro-max.dts` HD44780 节点和
  `rv1106-st7565-dual.config` HD44780 配置，未改动。

### 模块加载与启动脚本

- `project/solutions/uvc/modules/insmod_ko.sh`：
  - 先加载 `drm_mipi_dbi.ko`；
  - 优先加载 `st7305.ko`，兼容旧的 `st7565-dual.ko`。
- `project/solutions/uvc/rootfs/overlay/usr/sbin/luckfox-kmod-load.sh`：
  - 已加载判断同时接受 `/sys/module/st7305` 或 `/sys/module/st7565_dual`。
- 新增 rootfs overlay：
  ```text
  project/rootfs/overlays/overlay-luckfox-buildroot-pro-max-st7305/
    etc/inittab
    etc/init.d/S99z-lcd-preview
  ```
  `S99z-lcd-preview` 默认运行 `/oem/usr/bin/rk_lcd_pattern /dev/dri/card0 2`；
  存在 `/oem/enable_lcd_preview` 时启动 `rk_lcd_preview`。

### 用户态 300×400 程序

以下程序从 192×64 改为 300×400：

- `project/solutions/uvc/app/rk_lcd_preview/rk_lcd_preview.c`
- `project/solutions/uvc/app/rk_lcd_preview/rk_lcd_pattern.c`
- `project/solutions/uvc/app/rk_lcd_preview/rk_lcd_gray_once.c`

`rk_lcd_pattern` 已改左右半屏分界为 `LCD_W / 2`；预览程序和文字测试位置仍是
初步适配，屏幕到货后再按实际视觉效果调整（例如相机画面纵横比）。

## 4. 当前板端与构建状态

### 软件验证结果

已临时把新 `boot.img` 写入板子 `boot` 分区（旧 boot 备份）：

```text
output/debug-backups/pro-max-nand-uvc-boot-20261226-141733.img
```

板端运行新内核 `5.10.160 #66`，手动 `insmod` 新模块后：

```text
st7305 spi0.0: bufsize: 15000 (bytes)
st7305 spi0.0: Device supports TE
[drm] Initialized st7305 1.0.0 20251022 for spi0.0 on minor 0
st7305 spi0.0: 300x400 mipi-dbi@4MHz, rotation 0 - ready
```

- `/dev/dri/card0` 创建成功；
- connector status=`connected`，mode=`300x400`；
- `/sys/bus/spi/devices/spi0.0` modalias=`spi:w420hc018mono-12z`；
- `st7305-te` 中断已注册，但屏幕未接，IRQ 计数为 0；
- 运行 300×400 `rk_lcd_pattern`，DRM 原子提交成功，日志能看到 pattern 轮播；
- 第一次刷新 200ms 后出现：
  ```text
  st7305 spi0.0: TE wait timed out after 200 ms; skipping TE until panel reinit
  ```
  这是屏幕未接、没有 TE 脉冲时的预期行为，不是驱动异常；
- 模块和用户态程序临时放在板子 `/tmp`，重启后会丢失。

### 构建进度

| 阶段 | 状态 |
| --- | --- |
| `./build.sh kernel` | 已成功，生成新 `boot.img` / DTB |
| `./build.sh modules` | 已成功，生成 `st7305.ko` + `drm_mipi_dbi.ko` |
| `./build.sh uboot` | 已成功（因配置快照变化重打） |
| `./build.sh rootfs` | 被中断，尚未完成 |
| `./build.sh media` | 待重新运行（配置快照变化） |
| `./build.sh firmware` | 尚未成功，当前 `image/update.img` 仍是旧固件 |

当前 ST7305 相关改动全部在工作区，**尚未提交**。

## 5. 待办清单

- [ ] **屏幕到货后核对型号/排线**：确认模组确实是 4.2" 300×400 ST7305，
      按第 1 节接线；优先确认 VCC=3.3V、GND 共地、TE 接 `GPIO1_D2`。
- [ ] 接线后先不整包烧写，保持当前临时环境验证：
      1. `insmod drm_mipi_dbi.ko` + `insmod st7305.ko`；
      2. 检查 `dmesg` 是否无报错、`/dev/dri/card0` 出现；
      3. 检查 `/proc/interrupts` 的 `st7305-te` 计数是否持续增长；
      4. 运行 `/tmp/rk_lcd_pattern /dev/dri/card0 2` 观察全灭/全亮/左右/棋盘格/
         竖条等图案；
      5. 若 TE 无中断，检查 `te-gpios` 引脚、pinctrl、上拉和面板 TE 是否使能，
         必要时用示波器/逻辑分析仪看 TE 波形和上升/下降沿。
- [ ] 若画面方向/反色/偏置不对：检查 300×400 descriptor 的
      `set_bit_is_black`、`MIPI_DCS_ENTER/EXIT_INVERT_MODE` 和
      `w420hc018mono_12z_init` 初始化序列；对照同款模组参考。
- [ ] 若画面错位/花屏：确认模组实际是 ST7305 还是 ST7306；若为
      `osptek,ydp420h001-v3`（ST7306），改用对应 `st7306_pack_row` 和
      `ydp420h001_v3_desc`。
- [ ] 显示正常后测试 TE 防撕裂效果，确认 `st7305_wait_te()` 确实等到中断
      （不再出现 timeout 警告），并对比开/关 TE 或高帧率更新时的画面。
- [ ] 在 4MHz 稳定后尝试提升 SPI 频率（10/20MHz），验证全屏刷新和 TE 等待
      是否稳定；若出现通信错误立即降回 4MHz。
- [ ] 视实际效果调整 300×400 预览程序：
      - `rk_lcd_preview` 的相机裁剪/缩放（当前按 300:400 直接缩放，横屏相机
        画面可能变形）；
      - `rk_lcd_preview -t` 测试文字/灰阶区域位置；
      - `rk_lcd_pattern` 图案列表和刷新间隔；
      - 可选旋转（DRM `rotation`/驱动 `rotation` 属性）。
- [ ] 完成构建和整包验证：
      ```bash
      ./build.sh rootfs
      ./build.sh media
      ./build.sh firmware
      ```
      确认 `image/update.img` 打包包含新 `st7305.ko`/`drm_mipi_dbi.ko`、
      新 `insmod_ko.sh`、`luckfox-kmod-load.sh`、新 `S99z-lcd-preview` 和
      300×400 的 `rk_lcd_preview`/`rk_lcd_pattern`。
- [ ] 整包烧写后验证开机自动加载 `st7305`、开机自启 pattern、`/dev/dri/card0`
      模式为 300×400、TE 中断正常、UVC/摄像头/网络/HD44780 均正常。
- [ ] 若需要回退：将
      `output/debug-backups/pro-max-nand-uvc-boot-20261226-141733.img` 写回
      `boot` 分区（只回退 boot，rootfs 未改），或烧回旧完整 `update.img`。
- [ ] 验证完成后提交 ST7305 改动；提交时保留/分离用户未提交的 HD44780 DTS
      和 fragment 修改，不要误提交。后续可把 HD44780 配置拆成独立 fragment，
      去掉 `st7305` feature 对 `rv1106-st7565-dual.config` 的临时依赖。
- [ ] 更新 `docs/topics/st7565-dual-lcd.md` 顶部“已放弃”说明并互链本文，
      以及更新 `project/custom-boot` 无关文档索引（如果新增 ST7305 调试记录）。

## 6. 相关文件

- 驱动源码：
  `project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/`
- 注册 patch：
  `project/patches/linux/5.10.160/0008-drm-add-st7305-panel-driver.patch`
- 内核 fragment：
  `project/boards/rv1106/luckfox-pico-pro-max/linux/config/rv1106-st7305.config`
- 设备树：
  `project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`
- feature：
  `project/profiles/features.mk`
- 模块加载：
  `project/solutions/uvc/modules/insmod_ko.sh`、
  `project/solutions/uvc/rootfs/overlay/usr/sbin/luckfox-kmod-load.sh`
- 用户态：
  `project/solutions/uvc/app/rk_lcd_preview/`
- 开机脚本：
  `project/rootfs/overlays/overlay-luckfox-buildroot-pro-max-st7305/`
- 旧 ST7565 记录：
  [双 ST7565 调试记录](st7565-dual-lcd.md)
