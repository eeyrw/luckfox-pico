# 外部 I2S DAC（PCM5102A）研究记录与接入步骤

> **这篇讲什么**：把内部 ACodec 改为外部 I2S DAC（PCM5102A）时的参考调研、硬件接线、
> 设备树/内核配置和验证步骤。先了解当前音频现状见 [音频栈与 ALSA](audio.md)。

本文记录在 Luckfox Pico Pro Max（RV1106G3 / SPI NAND / Buildroot）上，把内部
ACodec 声卡替换为外部 I2S DAC（以 PCM5102A 为例）的调研结果、设备树改法、内核配置
和验证步骤。PCM5102A 没有 I2C/SPI 控制接口，只需要 I2S 数据/时钟和少量硬件 strap。

相关背景见 [音频栈与 ALSA](audio.md)（RV1106 只有一个 I2S0，当前被内部
ACodec 占用，I2S0 外部引脚未启用）。

## 1. 参考实现调研

### 1.1 HiFiBerry DAC（PCM5102A 版本）

HiFiBerry 的 DAC 产品分为两类，注意不要混淆：

- **HiFiBerry DAC / DAC Light / DAC Zero**：使用 **PCM5102A**，无 I2C/SPI，走纯 I2S；
- **HiFiBerry DAC+ / DAC+ Pro / DAC2**：使用 PCM512x，带 I2C 控制和板载 EEPROM。

Raspberry Pi 的 `arch/arm/boot/dts/overlays/hifiberry-dac-overlay.dts` 主要做三件事：

1. 启用 I2S controller（`i2s_clk_producer`）；
2. 在根节点添加无控制接口的 codec 节点：
   ```dts
   pcm5102a-codec {
       #sound-dai-cells = <0>;
       compatible = "ti,pcm5102a";
       status = "okay";
   };
   ```
3. 把 sound 节点绑定到该 codec/I2S（旧版用 `compatible = "hifiberry,hifiberry-dac"`
   和 `i2s-controller`，由 Raspberry Pi 的机器驱动
   `SND_BCM2708_SOC_HIFIBERRY_DAC` 完成连接；该 Kconfig 同时 `select
   SND_SOC_PCM5102A` 和 `SND_RPI_SIMPLE_SOUNDCARD`）。

Raspberry Pi 也有把 `hifiberry-dac` 改成标准 `simple-audio-card` 的 PR；更接近
Rockchip 平台的参考是 Radxa 的 RK3588 overlay：

```text
https://github.com/radxa-pkg/radxa-overlays/blob/main/arch/arm64/boot/dts/rockchip/overlays/rk3588-i2s2-2ch-m1-hifiberry-dac.dts
```

它直接使用：

```dts
pcm5102a_codec: pcm5102a-codec {
	compatible = "ti,pcm5102a";
	#sound-dai-cells = <0>;
	status = "okay";
};

sound_ext_card: sound-ext-card {
	compatible = "simple-audio-card";
	simple-audio-card,format = "i2s";
	simple-audio-card,mclk-fs = <256>;
	simple-audio-card,name = "snd_rpi_hifiberry_dac";

	simple-audio-card,dai-link@0 {
		reg = <0>;
		format = "i2s";
		cpu {
			sound-dai = <&i2s2_2ch>;
		};
		codec {
			sound-dai = <&pcm5102a_codec>;
		};
	};
};
```

### 1.2 RV1106 + PCM5102 的社区验证

Luckfox 仓库 issue #260（RV1106 TC358743 HDMI Audio 讨论串）中，有人给出了在 RV1106
上可播放的 PCM5102 配置，关键点是：

- 使用 `simple-audio-card`；
- `simple-audio-card,bitclock-master` 和 `frame-master` 指向 CPU DAI（RV1106 出
  BCK/LRCK，PCM5102 只能做 slave）；
- 使用无控制接口的 stub codec（例子里是 `linux,spdif-dit`）；
- **PCM5102 的 SCK 拉低到 GND**（三线模式，PCM5102 内部 PLL 从 BCK/LRCK 恢复时钟）；
- 原帖里还写了 `system-clock-frequency = <3072000>`（= 64 × 48kHz）；该值只对应
  48kHz，本文不采用固定值，改用 `mclk-fs = <256>` 让每次 PCM 打开时按采样率设置
  I2S 内部 MCLK，更适合多采样率播放。

另外 Luckfox issue #283 中工程师也确认：当 RV1106 使用 I2S 引脚驱动外部 codec 时，
必须把 `acodec_sound` 和 `acodec` 都设为 `disabled`，因为 RV1106 只有一个 I2S0。

### 1.3 我们仓库内核的实际情况

本仓库 `sysdrv/source/kernel/sound/soc/codecs/pcm5102a.c` 已经包含上游的
PCM5102A codec 驱动，兼容字符串是 `ti,pcm5102a`，DAI 名称为 `pcm5102a-hifi`，
只声明 2ch playback（8k~192kHz，S16_LE/S24_LE/S32_LE），没有寄存器配置逻辑。

但当前 vendor 5.10 内核的 Kconfig 是：

```kconfig
config SND_SOC_PCM5102A
	tristate
```

它**没有 prompt**，并且当前 Pro Max 构建 `.config` 中也没有启用。实测在配置
fragment 里直接写 `CONFIG_SND_SOC_PCM5102A=y` 会被 `olddefconfig` 丢弃。
因此有两条路：

- **方案 A（按 HiFiBerry 用 `ti,pcm5102a`）**：给 `sound/soc/codecs/Kconfig`
  补一个最小 prompt patch，再在板级 fragment 打开 `CONFIG_SND_SOC_PCM5102A=y`。
- **方案 B（不改 Kconfig，最快验证）**：使用标准 stub codec：
  - `linux,spdif-dit`，并打开 `CONFIG_SND_SOC_SPDIF=y`；或
  - `rockchip,dummy-codec`，并打开 `CONFIG_SND_SOC_DUMMY_CODEC=y`（该符号有
    prompt，fragment 可直接生效）。

三种 codec 对 PCM5102A 实际效果一样：只是给 `simple-audio-card` 提供一个 2ch
playback DAI，PCM5102A 本身没有可配置寄存器。本文以方案 A 为主线，方案 B 给出
替换方式；如果只是想先听响，建议先按方案 B 验证。

## 2. 硬件接线

Pro Max 暴露的 I2S0 引脚（GPIO2）：

```text
  RV1106 I2S0                           PCM5102A
  ------------                          ---------
  GPIO2_A0 (I2S0_SCLK)  ------------>   BCK   (Bit Clock)
  GPIO2_A1 (I2S0_LRCK)  ------------>   LRCK  (Word Select)
  GPIO2_A4 (I2S0_SDO0)  ------------>   DIN   (Data In)
  GPIO2_A2 (I2S0_MCLK)  ---可选---->    SCK   (System Clock，三线模式时悬空，模块 SCK 接 GND)
  GND                   ------------    GND
  3V3/5V（按模块要求）   ------------    VIN/VCC
```

要点：

- **三线模式（推荐先试）**：将 PCM5102 模块的 `SCK` 接 GND，不接 GPIO2_A2；
  PCM5102A 内部 PLL 从 BCK/LRCK 产生时钟。DTS 中仍然保留
  `simple-audio-card,mclk-fs = <256>`（给 Rockchip I2S 驱动作为内部时钟/分频基准，
  不是要求外部接 MCLK）。
- **四线模式**：如果模块要求外部系统时钟（或你希望由 RV1106 提供 MCLK），把
  `GPIO2_A2 (I2S0_MCLK)` 接到 PCM5102 的 `SCK`，保持 `mclk-fs = <256>`，16k/48k
  等采样率会自动生成对应 `256 × fs` 的 MCLK。
- 检查模块硬件 strap：
  - `FMT` 设为 I2S（常见模块默认接地即 I2S）；
  - `XSMT` 不能处于静音/掉电状态（通常需要拉高；按模块原理图确认）；
  - 模块供电和数字电平符合 3.3V 要求，GND 与 RV1106 共地。
- 引脚复用冲突：GPIO2_A0/A1 可被 `I2C4_M0`/`UART1_M1` 使用，GPIO2_A4/A5 可被
  `UART1_M1` 使用，GPIO2_A6/A7 可被 `I2C3_M0` 使用。当前 Pro Max 中 `i2c3` 是
  disabled、`uart1` 默认 disabled、`i2c4` 使用 m2（GPIO3），因此不冲突；后续不要
  再把 UART1/I2C3_M0 等打开到这些引脚上。本文只申请 SCLK/LRCK/MCLK/SDO0 四个脚，
  不占用 SDI0/SDO1/SDO2/SDO3。
- **I2S0 只有一个**：禁用内部 ACodec 后，板载模拟 MIC/LineOut 声卡会消失，不能与
  外部 PCM5102 同时使用同一个 I2S0 声卡。如果以后既要播放又要录音，需要用外部
  ADC 接到同一 I2S0 的 SDI0（或改用 USB 声卡），并重新设计 DAI link。

## 3. 具体修改步骤

以下步骤默认在仓库根目录执行，且当前 target 为 Pro Max：

```bash
./build.sh info
# 确认 BoardConfig 为 BoardConfig-pro-max-nand-uvc.mk
```

### 3.1 修改 Pro Max 板级 DTS

修改文件：

```text
project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi
```

修改点如下（也可以直接保存下面的 diff 后用 `git apply` 应用）：

```diff
--- a/project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi
+++ b/project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi
@@ -11,6 +11,7 @@
 
 	acodec_sound: acodec-sound {
 		compatible = "simple-audio-card";
+		status = "disabled";
 		simple-audio-card,name = "rv-acodec";
 		simple-audio-card,format = "i2s";
 		simple-audio-card,mclk-fs = <256>;
@@ -19,6 +20,29 @@
 		};
 		simple-audio-card,codec {
 			sound-dai = <&acodec>;
+		};
+	};
+
+	pcm5102a: pcm5102a-codec {
+		compatible = "ti,pcm5102a";
+		#sound-dai-cells = <0>;
+		status = "okay";
+	};
+
+	i2s0_dac_sound: i2s0-dac-sound {
+		compatible = "simple-audio-card";
+		simple-audio-card,name = "PCM5102A";
+		simple-audio-card,format = "i2s";
+		simple-audio-card,mclk-fs = <256>;
+		simple-audio-card,bitclock-master = <&i2s0_cpu>;
+		simple-audio-card,frame-master = <&i2s0_cpu>;
+
+		i2s0_cpu: simple-audio-card,cpu {
+			sound-dai = <&i2s0_8ch>;
+		};
+
+		simple-audio-card,codec {
+			sound-dai = <&pcm5102a>;
 		};
 	};
 
@@ -76,13 +100,15 @@
 /***************************** AUDIO ********************************/
 &i2s0_8ch {
 	#sound-dai-cells = <0>;
+	pinctrl-names = "default";
+	pinctrl-0 = <&i2s0_dac_pins>;
+	rockchip,playback-only;
 	status = "okay";
 };
 
 &acodec {
 	#sound-dai-cells = <0>;
-	pa-ctl-gpios = <&gpio1 RK_PA1 GPIO_ACTIVE_HIGH>;
-	status = "okay";
+	status = "disabled";
 };
 /***************************** CPU ********************************/
 &cpu0 {
@@ -356,6 +382,14 @@
 };
 
 &pinctrl {
+	i2s0_dac_pins: i2s0-dac-pins {
+		rockchip,pins =
+			<2 RK_PA0 2 &pcfg_pull_none>, /* I2S0_SCLK */
+			<2 RK_PA1 2 &pcfg_pull_none>, /* I2S0_LRCK */
+			<2 RK_PA2 2 &pcfg_pull_none>, /* I2S0_MCLK */
+			<2 RK_PA4 2 &pcfg_pull_none>; /* I2S0_SDO0 */
+	};
+
 	spi0 {
 		spi0m0_clk: spi0m0-clk {
 			rockchip,pins = <1 RK_PC1 4 &pcfg_pull_none>;
```

说明：

- `simple-audio-card,bitclock-master` / `frame-master` 必须指向 CPU side 的
  `i2s0_cpu` 子节点，明确 RV1106 是 I2S master，PCM5102A 是 slave；
- `simple-audio-card,mclk-fs = <256>` 让 Rockchip I2S 驱动按 `采样率 × 256` 设置
  内部 MCLK，并据此生成 BCK/LRCK（不要用固定 `system-clock-frequency = <3072000>`，
  它只适用于 48kHz）；
- 如果 PCM5102 的 SCK 固定接 GND（三线模式），可以把 `i2s0_dac_pins` 中的
  `RK_PA2` 一行以及 DTS 中的 MCLK 连线省略；保留也不会影响 PCM5102，因为 MCLK
  未接到模块；
- `rockchip,playback-only` 是可选优化，让 I2S DAI 不暴露 capture；如果后续要接
  外部 I2S ADC，需要去掉它并增加 capture DAI link；
- 必须把原 `acodec_sound` 置 `disabled`，并把 `&acodec` 置 `disabled`，否则
  ACodec 继续占用 I2S0 内部通路；
- 原理上 `acodec_probe` 会写 `PERI_CON1[6]=1` 选择内部 ACodec；`&acodec` 禁用后
  该位保持 reset 默认 0（文档定义为 audio controller works with external ACODEC
  through PAD），因此不需要额外改 GRF 驱动。当前板端实测 `PERI_CON1` 中 bit6 为 1
  正是 ACodec 驱动写入的结果，禁用后启动应回到外部路径。

#### 3.2.1 新建 Kconfig patch

在 `project/patches/linux/5.10.160/` 新建最小 Kconfig patch：

```text
project/patches/linux/5.10.160/0002-sound-soc-codecs-expose-pcm5102a-kconfig.patch
```

内容：

```diff
diff --git a/sound/soc/codecs/Kconfig b/sound/soc/codecs/Kconfig
--- a/sound/soc/codecs/Kconfig
+++ b/sound/soc/codecs/Kconfig
@@ -1065,7 +1065,7 @@
 	select REGMAP_SPI
 
 config SND_SOC_PCM5102A
-	tristate
+	tristate "Texas Instruments PCM5102A CODEC"
 
 config SND_SOC_PCM512x
 	tristate
```

同时在 `project/patches/README.md` 的 Kernel 列表补一条原因说明（vendor 5.10 内核的
PCM5102A symbol 没有 prompt，无法通过 fragment 启用；这是标准上游已有的 codec
驱动，只补可见性，不修改行为）。

#### 3.2.2 新建板级 kernel fragment 并接入构建

新建：

```text
project/boards/rv1106/luckfox-pico-pro-max/linux/config/rv1106-pcm5102a.config
```

内容：

```config
CONFIG_SND_SOC_PCM5102A=y
```

在 `project/boards/rv1106/luckfox-pico-pro-max/board.mk` 增加：

```bash
export RK_KERNEL_DEFCONFIG_FRAGMENT=rv1106-pcm5102a.config
```

注意不要修改 `sysdrv/source/kernel/` vendor 基线；构建脚本会通过
`project/patches/linux/5.10.160/` 和 kernel fragment 生成板级 `kernel_src/` 工作树。

### 3.3 方案 B：不改 Kconfig，先用 stub codec 验证（最快）

如果暂时不想增加 Kconfig patch，跳过 3.2，使用下面任一种 stub codec。

#### 3.3.1 B1：`linux,spdif-dit`（Luckfox issue #260 使用的方式）

1. 新建 `project/boards/rv1106/luckfox-pico-pro-max/linux/config/rv1106-pcm5102a.config`：

   ```config
   CONFIG_SND_SOC_SPDIF=y
   ```

2. 在 `project/boards/rv1106/luckfox-pico-pro-max/board.mk` 增加：

   ```bash
   export RK_KERNEL_DEFCONFIG_FRAGMENT=rv1106-pcm5102a.config
   ```

3. 把 3.1 中 DTS 的 codec 节点改为：

   ```dts
   pcm5102a: pcm5102a-codec {
   	compatible = "linux,spdif-dit";
   	#sound-dai-cells = <0>;
   	status = "okay";
   };
   ```

   sound 节点不变（仍用 `simple-audio-card`）。

#### 3.3.2 B2：`rockchip,dummy-codec`

1. 上述 fragment 改为：

   ```config
   CONFIG_SND_SOC_DUMMY_CODEC=y
   ```

2. DTS codec 节点改为：

   ```dts
   pcm5102a: pcm5102a-codec {
   	compatible = "rockchip,dummy-codec";
   	#sound-dai-cells = <0>;
   	status = "okay";
   };
   ```

> 当前构建验证过 `CONFIG_SND_SOC_DUMMY_CODEC=y` 可以被 `olddefconfig` 保留；
> `CONFIG_SND_SOC_PCM5102A=y` 未打 Kconfig patch 时会被丢弃。

### 3.4 增量编译与烧写

只重跑 kernel 和 firmware，不需要重跑 rootfs/media/uboot：

```bash
./build.sh kernel
./build.sh firmware
```

> 如果 kernel 源文件同步或上次构建状态异常，确认 stage stamp 报错信息；默认
> `./build.sh kernel` 会重新同步 patch 并做增量编译。不要无必要时执行
> `./build.sh clean all`。

烧写（SPI NAND 推荐完整 update.img，避免只换 boot 与旧 rootfs 不一致）：

```bash
# 板端系统正常启动时，主机触发进入 Loader
./project/scripts/debug/enter-loader.sh --wait
# 确认 Loader 设备可见后
./rkflash.sh update
```

只修改启动分区时也可以先试 `./rkflash.sh boot`，但涉及配置/dtb 变更建议用
`update.img` 验证；烧写和在线更新细节见
[编译与烧写](../getting-started/build-and-flash.md) 与 [在线调试与更新](../getting-started/debug-update.md)。

## 4. 启动后验证

板端执行：

```bash
# 1. 确认使用的新声卡
aplay -l
# 期望看到 card 0: PCM5102A [PCM5102A] 或者对应 codec 名称，
# 不应再看到 rv-acodec / rv-acodec card。

# 2. 查看内核绑定日志
dmesg | grep -i -E 'pcm5102|spdif|asoc|i2s|rv-acodec|acodec'

# 3. 可选：确认没有旧的 rv-acodec 声卡
cat /proc/asound/cards
```

进行播放测试：

```bash
# 使用一个 48kHz 16-bit stereo WAV（或板端已有测试音频）
speaker-test -D hw:0,0 -t sine -f 1000 -c 2 -r 48000 -l 1
# 或者
aplay -D hw:0,0 -c 2 -r 48000 -f S16_LE test_48k_2ch.wav
```

注意 PCM5102A 没有 ALSA mixer 控件（无 I2C/SPI 寄存器），`amixer -c 0 controls`
可能为空是正常的；音量/静音由 PCM5102A 的硬件 strap（XSMT）或应用侧软件增益控制。

## 5. 排查清单

| 现象 | 检查 |
| --- | --- |
| `aplay -l` 没有新声卡，仍有 `rv-acodec` | DTS 没改到实际构建文件、kernel 没重建、或 `acodec_sound`/`&acodec` 未禁用；检查 `./build.sh kernel` 和 dmesg |
| 声卡出现但 `aplay` 报 no sound / 无声卡设备 | 检查 `simple-audio-card` 的 `bitclock-master`/`frame-master` 是否指向 CPU、PCM5102A 是否供电、XSMT 是否拉高、GND 是否共地 |
| 声卡出现播放无声音 | 确认 PCM5102 的 FMT 是 I2S、SCK 三线模式是否正确接地；用示波器/逻辑分析仪看 GPIO2_A0 BCK、GPIO2_A1 LRCK、GPIO2_A4 DIN 是否有波形 |
| 只有 48kHz 正常、44.1kHz 变调 | 不要使用固定 `system-clock-frequency = <3072000>`；使用 `simple-audio-card,mclk-fs = <256>` |
| 构建日志说 `CONFIG_SND_SOC_PCM5102A` 未生效 | 方案 A 的 Kconfig patch 没被应用，或 fragment 没加入 `RK_KERNEL_DEFCONFIG_FRAGMENT`；可先用方案 B 的 `linux,spdif-dit`/`dummy-codec` 验证 |
| 原来的 MIC/LineOut 不见了 | 正常现象：RV1106 只有一个 I2S0，外部 DAC 与内部 ACodec 不能同时作为同一 I2S0 声卡；需要录音时改用外部 ADC（I2S SDI0）或 USB 声卡 |
| 引脚冲突/其他外设异常 | 检查是否同时启用了 UART1、I2C3_M0、I2C4_M0 等占用 GPIO2_A0/A1/A4 的外设；Pro Max 当前这些配置应保持禁用 |

## 6. 参考链接

- Raspberry Pi HiFiBerry DAC overlay：
  <https://github.com/raspberrypi/linux/blob/rpi-6.6.y/arch/arm/boot/dts/overlays/hifiberry-dac-overlay.dts>
- Raspberry Pi 将 hifiberry-dac 改为 `simple-audio-card` 的 PR：
  <https://github.com/raspberrypi/linux/pull/4374>
- Radxa RK3588 HiFiBerry DAC（PCM5102A）overlay：
  <https://github.com/radxa-pkg/radxa-overlays/blob/main/arch/arm64/boot/dts/rockchip/overlays/rk3588-i2s2-2ch-m1-hifiberry-dac.dts>
- Luckfox RV1106 PCM5102 / HDMI 音频讨论串（含 PCM5102 三线模式说明）：
  <https://github.com/LuckfoxTECH/luckfox-pico/issues/260>
- Luckfox Pico Ultra I2S / MAX98357 讨论（禁用 acodec_sound/acodec 说明）：
  <https://github.com/LuckfoxTECH/luckfox-pico/issues/283>
- 本仓库内核 PCM5102A 驱动：
  `sysdrv/source/kernel/sound/soc/codecs/pcm5102a.c`
- 本仓库音频硬件与 I2S0 通道说明：[音频栈与 ALSA](audio.md)

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
