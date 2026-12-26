# ST7305 DRM 驱动代码导读（初学者版）

> 本文面向第一次接触 DRM、SPI 屏幕驱动的读者，带读当前项目里的
> `st7305_drv.c`。建议先看 [ST7305 硬件接入与待办](st7305-lcd.md)，了解
> 屏幕接线和当前状态。
>
> 驱动源码位于
> `project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/`，
> 基于 `IotaHydrae/st7305-kernel-drivers`（GPL-2.0+）整理，适配本板
> 4.2" 300×400 面板和 Linux 5.10.160。

## 1. 先搞懂几个词

| 名称 | 通俗解释 |
| --- | --- |
| **DRM / KMS** | Linux 图形显示框架。用户态通过 DRM ioctl 把 framebuffer 交给驱动显示；KMS 管 mode、connector、CRTC、plane |
| **framebuffer** | 一块显存，里面按像素排列图像。本驱动只接受 `DRM_FORMAT_XRGB8888`，每个像素 4 字节 |
| **plane / CRTC / connector** | plane 是“图从哪里来”，CRTC 是扫描输出，connector 是“输出口/屏幕”；本驱动用 `drm_simple_display_pipe` 简化成一条单平面管线 |
| **atomic commit** | 用户态一次提交完整显示状态（哪个 FB、显示区域、模式），驱动在 `pipe_update()` 里处理 |
| **SPI + DC** | 屏幕通过 SPI 收数据；额外一根 DC/A0 线区分“这是命令”还是“这是数据” |
| **1bpp** | 每个像素只有 1 bit（黑或白）。ST7305 屏是单色反射屏，不支持 RGB |
| **MIPI DBI / DCS** | DBI 是显示模组的命令/数据总线规范（支持 SPI/并口），DCS 是其命令集；**不是 MIPI DSI** 高速差分接口 |
| **DDIC / panel descriptor** | 面板描述表：分辨率、地址窗口、每页字节数、初始化函数、像素打包方式等 |
| **TE (Tearing Effect)** | 屏幕每帧输出的同步脉冲；驱动在脉冲边沿后写显存，避免写到一半屏幕正在刷新导致撕裂 |
| **dithering** | 抖动算法，用黑白点密度模拟灰度 |

## 2. 文件地图

当前驱动由 5 个源码文件组成：

```text
project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/
├── st7305_drv.c        # 主驱动：probe、初始化、DRM 管线、刷新、TE
├── dither.c            # 抖动算法实现
├── dither.h            # 抖动模式枚举和接口声明
├── st7305-pack.h       # XRGB/灰度 -> ST7305 RAM 字节打包
└── st7305-rotation.h   # 0/90/180/270 度坐标变换
```

注册文件：

```text
project/patches/linux/5.10.160/0008-drm-add-st7305-panel-driver.patch
  -> drivers/gpu/drm/tiny/Kconfig  添加 CONFIG_DRM_ST7305
  -> drivers/gpu/drm/tiny/Makefile 添加 st7305.o
                                     st7305-y := st7305_drv.o dither.o
```

模块关系：

```text
st7305.ko
  ├── 由 st7305_drv.c + dither.c 编译
  ├── 依赖 drm_mipi_dbi（drm_mipi_dbi.ko 或 built-in）
  └── 依赖内核 DRM / CMA helper
```

设备树节点：

```dts
&spi0 {
    pinctrl-0 = <&spi0m0_clk &spi0m0_mosi &spi0m0_cs0>;
    st7305: st7305@0 {
        compatible = "wlk,w420hc018mono-12z"; /* 选择面板 descriptor */
        reg = <0>;
        spi-max-frequency = <4000000>;
        pinctrl-0 = <&st7305_pins>;
        reset-gpios = <&gpio1 RK_PC3 GPIO_ACTIVE_LOW>;
        dc-gpios = <&gpio2 RK_PB1 GPIO_ACTIVE_HIGH>;
        te-gpios = <&gpio1 RK_PD2 GPIO_ACTIVE_HIGH>;
    };
};
```

## 3. 一条主线：从设备树到 `probe`

### 3.1 设备树匹配

驱动底部：

```c
static const struct of_device_id st7305_of_match[] = {
    { .compatible = "sitronix,st7305", .data = &ydp290h001_v3_desc },
    { .compatible = "osptek,ydp154h008-v3", .data = &ydp154h008_v3_desc },
    { .compatible = "osptek,ydp213h001-v3", .data = &ydp213h001_v3_desc },
    { .compatible = "osptek,ydp290h001-v3", .data = &ydp290h001_v3_desc },
    { .compatible = "osptek,ydp420h001-v3", .data = &ydp420h001_v3_desc },
    { .compatible = "wlk,w290hc019mono-12z", .data = &ydp290h001_v3_desc },
    { .compatible = "wlk,w420hc018mono-12z",
      .data = &w420hc018mono_12z_desc },
    {},
};
```

Spirit/规则：

- DT 节点 `compatible` 匹配哪一项，就用哪一项的 `.data` 作为面板描述符；
- 本板使用 `wlk,w420hc018mono-12z`，对应 **300×400、ST7305、15000 字节帧缓存**；
- **注意**：`"sitronix,st7305"` 默认指向 `ydp290h001_v3_desc`（168×384），
  不是本板的 300×400。不要随便改成通用名，否则分辨率和初始化参数会不对。

### 3.2 `st7305_probe()`

核心步骤：

1. 读取可选 DT 属性 `rotation`（0/90/180/270）。
2. 分配 `struct st7305`。
3. 用 `devm_drm_dev_alloc(..., struct mipi_dbi_dev, drm)` 分配一个
   `mipi_dbi_dev`（内含 DRM device、简单的显示管线）。
4. 根据 compatible 取得 `st7305_panel_desc`。
5. 分配 `scanline`、`dither_errors`，若支持局部刷新再分配 `sent_pages`。
6. 取 GPIO：
   - `reset-gpios`：GPIO 输出，低有效复位；
   - `dc-gpios`：命令/数据选择；
   - `te-gpios`（可选）：TE 输入。
7. 初始化 TE：
   - `gpiod_to_irq(te)` 取中断号；
   - `devm_request_irq(..., IRQF_TRIGGER_RISING, "st7305-te", st7305)`；
   - 初始化 `te_seq` 计数和 `te_wq` 等待队列。
8. `mipi_dbi_spi_init(spi, dbi, dc)`：把 SPI 设备和 DC GPIO 绑定到
   `mipi_dbi`，后续 `mipi_dbi_command()` 就能自动切 DC 发命令/数据。
9. 设置 `dbi->swap_bytes = true`，防止 5.10 的 DBI 代码走 16-bit 交换路径。
10. 设置 `dbi->read_commands = NULL`：本面板不需要读命令，只写。
11. `mipi_dbi_dev_init_with_formats(...)`：用 `st7305_pipe_funcs`、只支持
    `DRM_FORMAT_XRGB8888`、300×400 mode、`bufsize=15000` 建立 DRM 管线和
    connector。
12. `drm_dev_register()` 注册 `/dev/dri/card0`。
13. 创建 sysfs 参数组 `config/dither_type`。
14. 打印日志：

```text
st7305 spi0.0: 300x400 mipi-dbi@4MHz, rotation 0 - ready
```

注意 `drm_fbdev_generic_setup(drm, 0)` 在本项目里实际是空操作，因为内核
`CONFIG_DRM_FBDEV_EMULATION=n`，不会创建 `/dev/fb0`；用户态程序通过
`/dev/dri/card0` 使用 DRM atomic API。

## 4. 面板描述符：为什么 W420 是 15000 字节

`w420hc018mono_12z_desc` 关键字段：

```c
static const struct st7305_panel_desc w420hc018mono_12z_desc = {
    .mode = &w420hc018mono_12z_mode,   /* 300x400 */

    .caset[0] = 0x12, .caset[1] = 0x2a, /* 列地址窗口 */
    .raset[0] = 0x00, .raset[1] = 0xc7, /* 行/页地址窗口 */

    .page_size = 75,                   /* 一页 75 字节 */
    .page_count = 200,                 /* 共 200 页 */
    .bufsize = 75 * 200,               /* 15000 字节 */

    .set_bit_is_black = true,          /* 像素位极性 */
    .partial_refresh = true,           /* 支持局部刷新 */

    .init = w420hc018mono_12z_init,
    .pack_row = st7305_pack_row,
};
```

这些数字从哪来：

- ST7305 的列地址按 **12 像素**为一个单位，每个单位是 3 字节；
- 300 像素 = 25 个单位 = 25 × 3 = **75 字节/页**；
- 一页包含 2 行像素，400 行 = **200 页**；
- 所以整屏 GRAM：75 × 200 = **15000 字节**；
- `caset 0x12..0x2a`：25 个单位（0x2a - 0x12 = 24，共 25 个地址）；
- `raset 0x00..0xc7`：200 页（0xc7 = 199）。

不同面板的分辨率/电压/初始化不同，所以不能用同一个 descriptor。当前支持
的面板包括 1.54" 200×200、2.13" 122×250、2.9" 168×384、4.2" 300×400
（ST7305 的 W420，以及 ST7306 兼容的 YDP420 使用不同打包函数）。

## 5. 初始化流程

### 5.1 `enable` -> `st7305_panel_enable`

当 DRM 第一次 enable pipe 时调用：

```text
st7305_pipe_enable()
  -> st7305_panel_enable()
       -> memset(tx_buf, 0, 15000)
       -> needs_full_refresh = true
       -> te_timed_out = false
       -> desc->init() 或 st7305_default_init()
       -> panel_ready = true
```

### 5.2 硬件复位

`st7305_reset()` 使用 raw GPIO 值：

```c
gpiod_set_raw_value(dbi->reset, 0); /* 拉低复位 */
msleep(10);
gpiod_set_raw_value(dbi->reset, 1); /* 释放复位 */
msleep(10);
```

W420 初始化开头还会先拉高 reset 10ms，再执行一次复位。

### 5.3 W420 初始化命令分组

`w420hc018mono_12z_init()` 里的命令可以按功能理解：

| 命令 | 作用 |
| --- | --- |
| `0xD6 0x17 0x02` | 从 NVM 加载面板参数 |
| `0xD1 0x01` | 使能内部 booster |
| `0xC0 0x11 0x04` | 设置 gate 电压 VGH/VGL |
| `0xC1 / 0xC2 / 0xC4 / 0xC5` | 设置 source 正负电压（VSHP/VSLP/VSHN/VSLN） |
| `0xD8 0xA6 0xE9` | 设置振荡器 |
| `0xB2 0x12` | 设置 HPM/LPM 帧率（HPM 32Hz，LPM 1Hz） |
| `0xB3 / 0xB4` | gate 均衡 |
| `0x62 0x32 0x03 0x1F` | gate timing |
| `0xB7 0x13` | source 均衡 |
| `0xB0 0x64` | 400 条 gate line |
| `0x11` | 退出 sleep，延时 255ms |
| `0xC9 0x00` | 选择 source 电压 |
| `0x36 0x48` | 设置显存地址模式/扫描方向（MX + GS） |
| `0x3A 0x11` | 像素格式（1bpp） |
| `0xB9 0x20` | gamma 模式 |
| `0xB8 0x29` | panel 设置（2-line interlace / layout） |
| `0x20` | 退出反显模式（与本面板极性配合） |
| `0x2A 0x12 0x2A` | 设置列地址窗口 |
| `0x2B 0x00 0xC7` | 设置页地址窗口 |
| `0x35 0x00` | 开 TE（仅 V-blanking） |
| `0xD0 0xFF` | 自动 power down 设置 |
| `0x38` | 退出 idle，进入高功耗/正常模式 |
| `0x29` | 打开显示 |

这些数值通常来自面板厂/参考代码，不应随意修改；画面偏置、反色、闪屏时
先检查 descriptor 和初始化序列是否对应实际模组。

## 6. 一帧画面是怎么送到屏幕的

主数据流：

```text
用户态准备 XRGB8888 framebuffer
  │ DRM atomic commit（带 damage 区域）
  ▼
st7305_pipe_update()
  │ 判断是否需要全屏刷新/只刷新 dirty rect
  ▼
st7305_fb_dirty(fb, rect, dither_type)
  │ 1. st7305_buf_copy() 拷贝 FB 内容并转换
  │ 2. 按需裁剪不变的首尾 page
  │ 3. st7305_wait_te() 等 TE
  │ 4. mipi_dbi_command_buf(0x2C, pixels, len)
  ▼
mipi_dbi_typec3_command()
  │ DC=0 写命令 0x2C
  │ DC=1 写像素数据
  ▼
SPI 控制器 -> ST7305 GRAM -> 屏幕
```

### 6.1 `st7305_pipe_update()`

```c
if (!pipe->crtc.state->active || !fb)
    return;

if (st7305_requires_full_refresh(st7305, dither_type)) {
    rect = 全屏 0,0,300,400;
} else if (!drm_atomic_helper_damage_merged(old_state, state, &rect)) {
    return; /* 没有 dirty 区域，不刷新 */
}

st7305_rect_to_panel(&rect, rotation, 300, 400);
st7305_fb_dirty(fb, &rect, dither_type);
```

这里体现了 DRM 的好处：用户态可以只提交局部 damage 区域，驱动不用每次
都全屏刷新。

### 6.2 `st7305_requires_full_refresh()`

下面这些情况必须全屏刷新：

- 面板还没初始化（`!panel_ready`）；
- 上次刷新失败（`needs_full_refresh`）；
- 用户切换了 `dither_type`；
- 抖动模式是 Atkinson（误差扩散必须从左上角重新算）；
- 面板不支持局部刷新（`!partial_refresh`）。

否则可以使用 dirty rect 只刷新局部页。

### 6.3 `st7305_buf_copy()`

- 从 CMA framebuffer 拿到 CPU 虚拟地址；
- 如果 FB 是通过 dma-buf 导入的，处理 `begin_cpu_access`/`end_cpu_access`；
- 调用 `st7305_xrgb8888_to_mono()` 把 XRGB8888 转换成 ST7305 的 RAM 字节。

### 6.4 `st7305_xrgb8888_to_mono()`

对每个目标行：

1. 通过 `dither_type` 选择：
   - `DITHER_TYPE_NONE`：直接阈值判断，亮度大于等于 128 为白（或按极性）；
   - `BAYER_4X4/16X16`：查 Bayer 阈值表；
   - `BLUE_NOISE_32X32`：查预生成蓝噪声阈值表；
   - `ATKINSON`：误差扩散。
2. 把每个像素变成 0 或 255 的灰度值（或直接 packed bit）。
3. 调用面板 descriptor 的 `pack_row()` 写入目标 RAM 缓冲区。

XRGB8888 的亮度判断代码：

```c
/* 内存布局 B,G,R,X，所以 p[2]=R, p[1]=G, p[0]=B */
v = 3 * R + 6 * G + B;
white = (v >= 1280); /* 等价于 (3R+6G+B)/10 >= 128 */
```

## 7. ST7305 显存打包细节

这是驱动最容易看晕的地方，理解一张字节图就清楚了：

```text
ST7305 每个字节 = 4 列 × 2 行，共 8 个像素

        列 x    x+1   x+2   x+3
       ┌─────┬─────┬─────┬─────┐
行 y   │ b7  │ b5  │ b3  │ b1  │  (偶数行)
行 y+1 │ b6  │ b4  │ b2  │ b0  │  (奇数行)
       └─────┴─────┴─────┴─────┘
```

`st7305-pack.h` 的 `st7305_pack_row()` 就是按这个规则把一行像素填进字节：

- 偶数行 `parity=0`：mask = `0xaa`（bit 7/5/3/1）；
- 奇数行 `parity=1`：mask = `0x55`（bit 6/4/2/0）；
- 一个字节只改自己对应的 4 个 bit，其他位保持原值（因为两行共用同一字节）；
- `x` 不是 4 对齐时用 `st7305_pack_edge()` 处理；
- `polarity` 决定“白像素=1 还是 0”，不同面板可能不同：
  - `set_bit_is_black=false`：白=1；
  - `set_bit_is_black=true`（W420）：极性翻转。

如果 `dither_type == NONE`，且 x/width 对齐，会走快速路径
`st7305_pack_xrgb()`：直接读取 XRGB8888 每个像素并计算 4 个最高位，省掉
中间 gray8 数组。

### 7.1 `st7305_trim_pages()`

W420 支持局部刷新时，`st7305_fb_dirty()` 会把本次要发送的页与上次成功
发送的 `sent_pages` 比较，只找**首尾发生变化的连续页窗口**：

```text
first_page = 第一个变化页
end_page   = 最后一个变化页 + 1
```

然后把 `raset` 临时设成 `ras[0]+first_page .. ras[0]+end_page-1`，只发送这
一段 `len = (end_page - first_page) * page_size` 的数据。这样小改动不需要
每次写满 15000 字节。

## 8. TE 防撕裂到底怎么实现

### 8.1 硬件和中断

- TE 接在 `GPIO1_D2`（原 ST7565 的 CS2 释放出来）；
- 驱动在 probe 时把 `te-gpios` 申请为输入，并注册上升沿中断：

```c
irq = gpiod_to_irq(te);
devm_request_irq(dev, irq, st7305_irq_handler,
                 IRQF_TRIGGER_RISING, "st7305-te", st7305);
```

- 中断处理只做两件事：

```c
atomic_inc(&st7305->te_seq);
wake_up(&st7305->te_wq);
return IRQ_HANDLED;
```

### 8.2 初始化打开 TE

- 有 `te-gpios`：
  ```c
  mipi_dbi_command(dbi, MIPI_DCS_SET_TEAR_ON, 0x00); /* 0x35 0x00 */
  ```
  `0x00` 表示只在 V-blanking 产生脉冲（TEM=0）；
- 没有 `te-gpios`：
  ```c
  mipi_dbi_command(dbi, MIPI_DCS_SET_TEAR_OFF); /* 0x34 */
  ```

### 8.3 写显存前等待 TE

`st7305_wait_te()`：

```c
if (!te || te_timed_out)
    return;

seq = atomic_read(&te_seq);

/* 等待中断把 te_seq 加一；或者模块正在卸载 */
wait_event_timeout(te_wq,
                   removing || atomic_read(&te_seq) != seq,
                   msecs_to_jiffies(200));
```

- 如果 200ms 内没有等到 TE：
  - 打印 `TE wait timed out ...`;
  - 设置 `te_timed_out = true`；
  - 本次仍继续写屏（不卡死），但后续刷新在面板重新初始化前都跳过 TE。
- 面板重新 `enable` 时 `te_timed_out` 清零，重新尝试 TE。

### 8.4 为什么没接屏会看到 timeout

当前屏幕未接，TE 引脚没有脉冲，IRQ 计数一直是 0；第一次刷新等 200ms 后
超时并打印警告是预期行为。屏幕接上后可以检查：

```sh
grep st7305-te /proc/interrupts
```

计数应随刷新持续增长；如果仍为 0，检查 TE 接线、GPIO 复用、信号电平和
TE 命令是否真的生效。

## 9. 抖动、局部刷新和旋转

### 9.1 抖动模式

通过 sysfs 调试（路径以实际 SPI 设备为准）：

```text
/sys/bus/spi/devices/spi0.0/config/dither_type
```

取值见 `dither.h`：

| 值 | 模式 |
| ---: | --- |
| 0 | none，直接阈值（默认） |
| 1 | Bayer 4x4 |
| 2 | Bayer 16x16 |
| 3 | Blue noise 32x32 |
| 4 | Atkinson error diffusion |

写入 `dither_type_store()` 后会更新变量，并调用
`drm_atomic_helper_dirtyfb()` 请求重绘当前 framebuffer。Atkinson 每次都
全屏重算；Bayer/蓝噪声在支持局部刷新的面板上可以局部更新。

### 9.2 旋转

驱动 probe 时读取 DT `rotation`，支持 0/90/180/270 度。`st7305-rotation.h`
负责：

- 把 dirty rect 转换到面板原生坐标；
- 计算 framebuffer 扫描行和像素步长；
- 处理翻转/轴交换。

## 10. `drm_mipi_dbi` 到底帮了什么

`st7305_drv.c` 里看到大量 `mipi_dbi_*`，但屏幕是 SPI，不是 MIPI DSI：

- `mipi_dbi_spi_init()`：绑定 SPI device 和 DC GPIO，选择
  `mipi_dbi_typec3_command`（4-wire SPI + DC）；
- `mipi_dbi_command()` / `mipi_dbi_command_buf()`：
  - DC 拉低，通过 SPI 发命令字节；
  - DC 拉高，通过 SPI 发参数/显存数据；
  - SPI core 负责 CS0 片选；
- `mipi_dbi_dev_init_with_formats()`：建立 DRM device、simple display pipe、
  connector 和 framebuffer 格式列表；
- `mipi_dbi_pipe_update()` 等默认高层刷新逻辑，本驱动没有直接用，而是用
  自己的 `st7305_pipe_update()`，因为 ST7305 需要自定义 4×2 字节打包和 TE
  等待。

注意 `st7305_drv.c` 设置：

```c
dbi->swap_bytes = true;
dbi->read_commands = NULL;
```

- `swap_bytes = true` 是为了避免 5.10 `mipi_dbi` 在写显存时自动切到
  16-bit 传输导致字节顺序问题；
- `read_commands = NULL` 表示不支持/不需要读回 ST7305 寄存器。

## 11. 调试入口和常见问题

### 11.1 常用检查命令

```sh
dmesg | grep st7305
ls -l /dev/dri/
cat /sys/class/drm/card0-SPI-1/status
cat /sys/class/drm/card0-SPI-1/modes
grep st7305-te /proc/interrupts
cat /sys/bus/spi/devices/spi0.0/config/dither_type
```

加载模块时需要先有依赖：

```sh
insmod drm_mipi_dbi.ko
insmod st7305.ko
```

集成阶段测试图案：

```sh
/oem/usr/bin/rk_lcd_pattern /dev/dri/card0 2
# 或
/tmp/rk_lcd_pattern /dev/dri/card0 2
```

### 11.2 常见现象

| 现象 | 先检查 |
| --- | --- |
| 模块加载失败，提示未知符号 `mipi_dbi_*` | 先加载 `drm_mipi_dbi.ko`，或把驱动改成 built-in |
| probe 失败/没有 `/dev/dri/card0` | DTS compatible、SPI0 是否 enable、CS/DC/RESET pinctrl、SPI 时钟 |
| connector mode 不对 | DT compatible 是否指向了 `wlk,w420hc018mono-12z`，不要用错 `sitronix,st7305` 默认 168×384 |
| 画面花屏/错位 | 是否误用了 ST7306 面板的 `st7306_pack_row`；检查 `page_size/count`、`caset/raset` |
| 画面偏色/反色 | `set_bit_is_black`、初始化里的 `ENTER/EXIT_INVERT_MODE`、面板供电 |
| TE 一直 timeout | TE 是否接 GPIO1_D2，pinctrl 是否 GPIO 输入，示波器看 TE 是否有脉冲，`0x35 0x00` 是否发送成功 |
| 刷新有撕裂 | TE 中断是否增长；`te_timed_out` 是否被置位；SPI 速度是否太慢导致写不完一帧 |
| 没 `/dev/fb0` | 当前关闭了 `DRM_FBDEV_EMULATION`，应使用 `/dev/dri/card0` 的 DRM atomic API 或应用 |

## 12. 推荐阅读顺序（源码对照）

按下面顺序读 `st7305_drv.c`，不容易迷路：

1. **`struct st7305_panel_desc`**（约 75 行）：先知道一个屏幕需要哪些参数；
2. **`st7305_of_match`**（约 794 行）：知道 DT compatible 如何选面板；
3. **`w420hc018mono_12z_desc` + `w420hc018mono_12z_init`**（约 651–734 行）：
   本板使用的面板配置；
4. **`st7305_probe`**（约 824 行）：设备怎么初始化；
5. **`st7305_panel_enable`**（约 185 行）：什么时候发初始化序列；
6. **`st7305_pipe_update` -> `st7305_fb_dirty`**（约 445 / 351 行）：
   一次刷新怎么走；
7. **`st7305_buf_copy` -> `st7305_xrgb8888_to_mono`**（约 303 / 224 行）：
   像素格式转换和打包；
8. **`st7305_pack_row` / `st7305_pack_xrgb`**（`st7305-pack.h`）：
   4×2 字节打包细节；
9. **`st7305_wait_te` / `st7305_irq_handler`**（约 326 / 119 行）：
   TE 同步；
10. **`dither_type_store`**（约 496 行）：用户态调抖动；
11. **`st7305_remove` / `st7305_shutdown`**（约 964 / 984 行）：
    卸载和关机路径；
12. **`drm_mipi_dbi.c` 的 `mipi_dbi_spi_init` / `mipi_dbi_typec3_command`**：
    最后再看通用 helper，理解 SPI+DC 发送。

## 13. 相关文档

- [ST7305 硬件接入状态与待办](st7305-lcd.md)
- [双 ST7565 192×64 LCD 调试记录（已放弃）](st7565-dual-lcd.md)
- 驱动源码目录：
  `project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/`
- 注册 patch：`project/patches/linux/5.10.160/0008-drm-add-st7305-panel-driver.patch`
