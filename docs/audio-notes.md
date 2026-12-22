# 音频栈现状与 ALSA 说明

本文记录当前 SDK 的音频构建路径和 ALSA 状态；平台后续重点关注音频。原则是
**优先使用标准上游 ALSA/内核接口，不把 vendor 逻辑塞进 libasound**。

## 1. 当前构建路径

### Buildroot rootfs 中的 ALSA

Buildroot 2025.02.21 自带标准 `alsa-lib 1.2.13`，这是当前 SDK 唯一的 ALSA 库来源：

- `project/buildroot/configs/luckfox_pico_defconfig` 启用完整 `BR2_PACKAGE_ALSA_UTILS`
  及全部子工具（`alsaconf`、`aconnect`、`alsactl`、`alsaloop`、`alsamixer`、`alsaucm`、
  `alsatplg`、`amidi`、`amixer`、`aplay`/`arecord`、`aplaymidi`、`arecordmidi`、`aseqdump`、
  `aseqnet`、`alsabat`、`iecset`、`speaker-test`），由 Buildroot 构建
  `alsa-lib 1.2.13` 与 `alsa-utils 1.2.13`；
- `luckfox_pico_w_defconfig` 同样启用完整 ALSA utils，并额外包含 BlueZ ALSA、
  PulseAudio 等音频组件；
- `luckfox_pico_slim_defconfig` 保持精简，按需在 defconfig 中增加 ALSA 组件；
- 需要修改 ALSA 配置时改对应 `project/buildroot/configs/*.defconfig` 并重建
  `rootfs`，不要修改解压后的 Buildroot 源码树。

### media 侧不再维护 ALSA/通用库

- `media/` 之前自带的 `alsa-lib`、`libv4l`、`libdrm` 目录（源码包、旧预编译 tarball、
  patch）已整体删除；详见 [media/README.md](../media/README.md)。
- `media/Makefile.param` 自动发现板级 Buildroot staging sysroot
  （`output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/output/staging`），
  将其 `usr/include`/`usr/lib` 注入 `RK_MEDIA_OPTS`。media 组件需要 libasound、
  libdrm、libv4l 时直接使用 Buildroot 提供的头文件和库。
- `media/cfg/cfg.mk` 不再有 `CONFIG_ALSA_LIB`、`CONFIG_LIBV4L`、`CONFIG_LIBDRM`
  开关；`project/patches/media` 目录不存在，media 侧 **0 个 ALSA patch**。
- 已删除旧的 `alsa-lib 1.1.5` 源码包、三个旧预编译库 tarball 及 7 个 vendor patch；
  libasound 中不再有 `ALSA_LIB_ADD_GAIN` 等私有行为。
- 应用侧 `project/app/uvc_app_tiny/` 含 UAC 相关模块和 `uvc_mpi_cfg.conf`；视频
  ISP/MPP 说明见 [camera-isp-mpp-notes.md](camera-isp-mpp-notes.md)。

## 2. 当前 Pro Max 板级音频与设备树现状（2026-12-22 实测）

### 2.1 运行时设备

在 Pro Max（RV1106G3 / SPI NAND）板端确认只有一个 ASoC 声卡：

```text
/proc/asound/cards:
 0 [rvacodec]: rv-acodec - rv-acodec
/proc/asound/pcm:
 00-00: ffae0000.i2s-rv1106-hifi ff480000.acodec-0 : playback 1 : capture 1
/dev/snd:
 controlC0  pcmC0D0p  pcmC0D0c
/sys/devices/platform/acodec-sound/sound/card0
```

- playback/capture 各 1 个 PCM 设备，均为 card 0 device 0；
- ASoC 组件为 `ffae0000.i2s`（`rockchip,rv1106-i2s-tdm`）和
  `ff480000.acodec`（`rockchip,rv1106-codec`）；
- 内核已启用 `CONFIG_SND_SOC_RV1106=y`、`CONFIG_SND_SOC_ROCKCHIP_I2S_TDM=y`、
  `CONFIG_SND_SIMPLE_CARD=y`；另启用 `CONFIG_SND_USB_AUDIO=y` 支持 USB 声卡；
- 旧 rootfs 上通过 `/proc/asound` 与
  `LD_LIBRARY_PATH=/oem/usr/lib rk_mpi_amix_test --list_contents` 获取以上信息；
  烧写本次构建的完整固件后，板端已具备完整 `alsa-utils` 与 `libasound`，
  `aplay -l`/`arecord -l` 均识别 `card 0 rvacodec [rv-acodec]`。

### 2.2 设备树链路

- 板级 DTS：`project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`
  - `acodec-sound`：`simple-audio-card`，name `rv-acodec`，format `i2s`，
    `mclk-fs = <256>`，CPU DAI 为 `&i2s0_8ch`，Codec DAI 为 `&acodec`；
  - `&i2s0_8ch { status = "okay"; }`，`&acodec { status = "okay";
    pa-ctl-gpios = <&gpio1 RK_PA1 GPIO_ACTIVE_HIGH>; }`；
  - 未配置 `i2s0_pins`（内部 ACodec 占用 I2S0，外部 I2S 引脚不启用）；
  - 未启用 `codec-digital`/DSM 声卡，`&dsm` 保持默认 disabled；Ultra/Pi/86Panel/Zero
    的 dtsi 虽然定义了 `dsm-sound`，当前也都将 `&dsm` 设为 disabled。
- SoC 公共 DTS：`sysdrv/source/kernel/arch/arm/boot/dts/rv1106.dtsi`
  - `acodec@ff480000`：`rockchip,rv1106-codec`、`rockchip,grf`、`acodec,micbias`、
    `init-mic-gain = <0x22>`（左右 MIC 均 20dB）；时钟为 `pclk_acodec`/
    `mclk_acodec`/`mclk_cpu`；
  - `i2s@ffae0000`：`rockchip,rv1106-i2s-tdm`，8 通道 TX/RX，`#sound-dai-cells = <0>`；
  - `codec-digital@ff340000`：DSM/PWM 数字输出，Pro Max 未启用。
- 板级 bootargs 保留 `snd_soc_core.prealloc_buffer_size_kbytes=16`（在
  `rv1106-luckfox-pico-pro-max-ipc.dtsi` 的 `chosen` 中）。

### 2.3 控制项与硬件引出

`rk_mpi_amix_test --list_contents` 当前列出 26 个 control，常用默认值：

- `ADC Mode` = `DiffadcL`（默认左声道差分，右声道不用）；
- `ADC Main MICBIAS` = `On`，`ADC MICBIAS Voltage` = `VREFx0_9`（0.9*AVDD）；
- `ADC MIC Left/Right Gain` = `2`（20dB），`ADC ALC Left/Right Volume` = `6`（0dB）；
- `ADC Digital Left/Right Volume` = `195`，`ADC HPF Cut-off` = `Off`；
- `DAC LINEOUT Volume` = `26`（0dB 默认校准值），`DAC HPMIX Volume` = `1`，
  `DAC Control Manually` = `None`，`I2STDM Digital Loopback Mode` = `Disabled`；
- 还有 ALC AGC 左右音量/最大最小/开关/采样率、ADC MIC 左右开关等控件；
- `pa-ctl` 对应 GPIO1_A1（Linux gpio-33），运行时在播放/静音时由驱动切换，
  当前空闲状态为输出低。

**硬件注意**：在 Pro Max 原理图（Luckfox-Pico-SCH）中，RV1106 的
`CODEC_MIC0P/N`、`CODEC_MIC1P/N`、`CODEC_LINEOUT`、`CODEC_MICBIAS` 只引出到
`P4`–`P9` 焊盘/测试点，没有板载麦克风、音频座或外置功放；`SPK_CTRL`
（GPIO1_A1）也没有接到板上功放器件，DTS 里的 `pa-ctl-gpios` 是沿用 EVB/其他板型的
控制脚定义。官方 Wiki/社区也确认 Pro/Max 没有引出标准 MIC/SPK 接口，带 MIC/SPEAK
座的是 Ultra/Ultra W。因此当前板子可以通过 P4–P9 飞线或外部 USB 声卡做音频实验，
但默认硬件不会直接出声/拾音；后续若做音频平台验证，需要先确定外部接线
（或使用 USB UAC），不要误以为 DTS 启用了声卡就代表板载有可用 MIC/SPK。

## 3. 旧 1.1.5 ALSA patch 清理记录（均不再需要）

原始 `project/patches/media/alsa-lib/1.1.5/` 共 7 个 vendor patch，已全部删除：

1. `0001-no-mmu.patch`：无 MMU 平台探测/替代 `fork()`；当前 ARM Linux 有 MMU，不需要。
2. `0002-dlmisc.patch`：无 `dlfcn.h` 的 FLAT 平台提供 RTLD 空定义；uClibc 有动态加载。
3. `0003-conditional-enabling-of-libdl-in-m4.patch`：无 dlopen 平台从 `alsa.m4` 去掉
   `-ldl`；当前平台有 libdl。
4. `0004-add-dcbfilter-16bit-process.patch`：在 `snd_pcm_readi()` 中加入 16-bit 六声道
   直流阻断滤波器，但整个功能包在默认关闭的 `#ifdef DCB_FILTER_16BIT` 中。属于 vendor
   音频特效，不在 libasound 中继续保留。
5. `0005-add-gain-for-audio-input.patch`：在 `snd_pcm_readi()` 后读取环境变量
   `ALSA_LIB_ADD_GAIN`，移除最后两路外的采集样本（隐藏增益 hack）。已删除；采集增益
   应由应用/ALSA 控件显式完成。
6. `0006-alsa-lib-fix-the-overflow-if-DCB_FILTER_16BIT-is-def.patch`：把 DCB 滤波器
   的 `a1_y_prev` 从 `int16_t` 改为 `int32_t`，随 `0004` 一起删除。
7. `0007-pcm-Fix-two-bugs-in-snd_pcm_area_silence.patch`：上游 2018 修复
   `snd_pcm_area_silence()` 的尾部指针/24-bit 循环问题，该修复已包含在 ALSA 1.2.13 中，
   patch 已删除。

## 4. 后续音频工作建议

- ALSA 仍以 Buildroot 2025.02.21 的 `alsa-lib 1.2.13` 为准；升级 Buildroot 时直接跟随
  其版本，不要再把 `alsa-lib` 复制回 `media/`。
- 在 uClibc/GCC 8.3 下若确实出现编译阻塞，只在
  `project/patches/buildroot/alsa-lib/1.2.13/` 添加最小 patch 并记录原因；
  `CONFIG_ALSA_LIB` 等 media 开关已移除，不再维护第二套源码构建。
- 32-bit 采集/回放链路的增益、DC 阻断、降噪等音频处理放在应用、ALSA plugin 或 DSP
  层；内核层保留 I2S/PDM/ADC/DAC/mixer 标准接口，避免修改 libasound 私有行为。
- 需要增删 ALSA 工具时只改对应 Buildroot defconfig 的 `ALSA_UTILS` / `ALSA_UTILS_*`
  选项并重建 rootfs；不要从 media 携带私有预编译包。
