# 音频栈、波束形成/AI 降噪与 ALSA 说明

> **这篇讲什么**：当前 SDK 的音频构建路径、内部 codec/ALSA 状态、多麦波束形成（BF）和
> AI 降噪（AINR）的调研与实测。需要外部 I2S DAC 时看 [外部 I2S DAC（PCM5102A）](external-i2s-pcm5102.md)。

本文记录当前 SDK 的音频构建路径、多麦波束形成（BF）、媒体侧 AI 降噪（AINR）现状与
实测结果，以及 ALSA 状态；平台后续重点关注音频。原则是**优先使用标准上游 ALSA/内核
接口，不把 vendor 逻辑塞进 libasound**。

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
  patch）已整体删除；详见 [media/README.md](../../media/README.md)。
- `media/Makefile.param` 自动发现板级 Buildroot staging sysroot
  （`output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/output/staging`），
  将其 `usr/include`/`usr/lib` 注入 `RK_MEDIA_OPTS`。media 组件需要 libasound、
  libdrm、libv4l 时直接使用 Buildroot 提供的头文件和库。
- `media/cfg/cfg.mk` 不再有 `CONFIG_ALSA_LIB`、`CONFIG_LIBV4L`、`CONFIG_LIBDRM`
  开关；`project/patches/media` 目录不存在，media 侧 **0 个 ALSA patch**。
- 已删除旧的 `alsa-lib 1.1.5` 源码包、三个旧预编译库 tarball 及 7 个 vendor patch；
  libasound 中不再有 `ALSA_LIB_ADD_GAIN` 等私有行为。
- 应用侧 `project/solutions/uvc/app/` 含 UAC 相关模块和 `uvc_mpi_cfg.conf`；视频
  ISP/MPP 说明见 [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)。

## 2. 当前 Pro Max 板级音频、硬件通道与设备树现状（2026-12-22 实测）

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

### 2.2 硬件音频通道与接口能力

Pro Max 当前可用声卡是“SoC 内部 ACodec + I2S0 内部连接”的结构，不是外部 I2S
codec，也不是 USB 声卡。先把 RV1106 的音频 IP、模拟引脚和数字通道对应关系列清楚。

#### 2.2.1 总体拓扑

```text
                           RV1106G3 SoC
 +--------------------------------------------------------------------------------+
 |  ALSA card0 "rv-acodec" (simple-audio-card)                                    |
 |    playback: ffae0000.i2s --(internal I2S)-- ff480000.acodec (DAI)             |
 |    capture : ff480000.acodec (DAI) --(internal I2S)-- ffae0000.i2s             |
 |                                                                                |
 |  +---------------------------+          +-----------------------------------+  |
 |  | I2S0_8CH @ 0xffae0000     |  I2S0    | ACodec @ 0xff480000               |  |
 |  | rockchip,rv1106-i2s-tdm   |<-------->| rockchip,rv1106-codec             |  |
 |  | 8ch TX / 8ch RX (TDM 16ch)| internal | 2x ADC (L/R) + 1x DAC / LINEOUT   |  |
 |  | I2S/LJ/RJ/PCM/TDM         |  link    | ALC/AGC, MICBIAS, HPMIX           |  |
 |  +-------------+-------------+          +----+-----------+------------------+  |
 |                |                             |           |                     |
 |     external I2S0 pins                 MIC0P/N       MIC1P/N    LINEOUT MICBIAS |
 |     GPIO2_A0..A7                       (ADC L)       (ADC R)    (DAC)           |
 |     not muxed on Pro Max                    \           /          |      |      |
 |                                              +-- P4-P9 pads -------+------+      |
 |  DSM/PWM codec @ 0xff340000: disabled (P/N on GPIO1_D2/D3)                      |
 +--------------------------------------------------------------------------------+
```

| 音频模块/通道 | 硬件能力 | Pro Max 当前状态 |
| --- | --- | --- |
| ACodec ADC | 2 路 24-bit ADC（左/右）；支持差分或单端麦克风/line 输入；RV1106 最多 2 个差分 MIC 或 2 个单端 MIC | `okay`，默认 `DiffadcL` 只用 ADC L，ADC R 关闭；模拟输入只到 P4–P9 焊盘 |
| ACodec DAC | 1 路 24-bit DAC、1 路 LINEOUT（不是双路独立立体声 lineout）；HPMIX 是 LINEOUT 前级增益 | `okay`，单路 LINEOUT 引出到 P4–P9 焊盘，无板载功放/音箱 |
| ACodec MICBIAS | 共用一路 MICBIAS，0.8–0.975×AVDD，最大约 3mA | 默认 On、0.9×AVDD，只引到 P4–P9 焊盘 |
| ADC/DAC 采样率 | 模拟 ACodec 标称 8/12/16/24/32/44.1/48/96kHz | 驱动 DAI 声明 8–192kHz，但模拟 ACodec 应以 datasheet 的 96kHz 上限为准；192kHz 仅属于 I2S0 数字接口能力 |
| I2S0 | 唯一 I2S/PCM/TDM 控制器：常规最多 8ch TX + 8ch RX，TDM 最多 16ch；16–32bit；≤192kHz；主/从；I2S/LJ/RJ 及 4 种 PCM 模式 | `okay`，仅用于 ACodec 内部数字链路；未配置 `i2s0_pins`，外部 I2S 引脚未启用 |
| DSM/PWM | `codec-digital@ff340000`，从 I2S0 内部取数，P/N 差分 PWM 输出到 GPIO1_D2/D3 | 所有当前板级 DTS 均为 disabled；若启用也会占用 I2S0 内部路径 |
| USB Audio | 内核 `CONFIG_SND_USB_AUDIO=y`，可接 USB 声卡；UAC gadget 属于应用侧 UVC/UAC 功能 | 无板载 USB 声卡，UAC default 未开启 |

#### 2.2.2 ACodec 模拟 ADC/DAC 通道

```text
                         ACodec analog front-end
  MIC0P/N (P4-P9) --+--- [ADC L] --+-- boost / ALC / AGC / HPF / dig vol --> I2S0 capture
                    |              |
  MIC1P/N (P4-P9) --+--- [ADC R] --+
                    |
  MICBIAS ----------+ (shared bias, default On = 0.9*AVDD)

  I2S0 playback --> [DAC L] --> [HPMIX pre-gain] --> [LINEOUT driver] --> LINEOUT
```

`ADC Mode` 与模拟引脚组合（RV1106 支持全部 6 种；RV1103 不支持 `DiffadcLR`）：

| `ADC Mode` | 启用 ADC | 输入方式 | 说明 |
| --- | --- | --- | --- |
| `DiffadcL` | ADC L | `MIC0P/N` 差分 | 当前固件默认值；只启用左路，功耗最低 |
| `SingadcL` | ADC L | `MIC0P` 单端 | 1 路单端输入 |
| `DiffadcR` | ADC R | `MIC1P/N` 差分 | 只启用右路 |
| `SingadcR` | ADC R | `MIC1P` 单端 | 1 路单端输入 |
| `SingadcLR` | ADC L + R | `MIC0P`、`MIC1P` 单端 | 2 路单端输入 |
| `DiffadcLR` | ADC L + R | `MIC0P/N`、`MIC1P/N` 差分 | 2 路差分输入，可用于双麦 BF/AINR |

- ACodec 模拟侧只有 **2 个 ADC + 1 个 DAC/LINEOUT**；驱动 DAI 声明
  playback 1–2ch、capture 1–4ch，其中 4ch capture 是 ASoC/DAI 侧上限，不等于有
  4 路模拟 ADC，额外通道需要结合数字 loopback/通道映射理解；
- 可用格式：`S16_LE`、`S20_3LE`、`S24_LE`、`S32_LE`；
- 模拟增益：MIC boost 0/12/20dB，ALC `-9..+37.5dB`（1.5dB step），数字
  `-97.5..+30dB`（0.5dB step），LINEOUT `-39..+6dB`（1.5dB step），HPMIX 0/6dB；
- 两路 MIC 共用同一路 `MICBIAS`，不是独立两路 bias 电源；
- Pro Max 没有板载麦克风/lineout 插座/功放，`CODEC_MIC0P/N`、`MIC1P/N`、
  `LINEOUT`、`MICBIAS` 均只到 P4–P9 焊盘。

#### 2.2.3 I2S0/TDM 控制器和外部引脚

RV1106 只有一个 I2S/TDM 控制器 `i2s0_8ch@ffae0000`，没有第二个独立 I2S 控制器；
当前 `rv1106.dtsi` 中也没有 PDM 控制器节点和板级 PDM 配置。外部引脚复用
（`i2s0_pins`，见 `rv1106-pinctrl.dtsi`）：

```text
  clock/control:   I2S0_MCLK = GPIO2_A2    I2S0_SCLK = GPIO2_A0    I2S0_LRCK = GPIO2_A1
  TX data:         SDO0 = GPIO2_A4         SDO1 = GPIO2_A7         SDO2 = GPIO2_A6         SDO3 = GPIO2_A3
  RX data:         SDI0 = GPIO2_A5         SDI1 = GPIO2_A3         SDI2 = GPIO2_A6         SDI3 = GPIO2_A7
                                            ^ shared with SDO3         ^ shared with SDO2    ^ shared with SDO1
```

硬件能力（RV1106 Datasheet Rev 2.0 / TRM Chapter 16）：

- I2S0：最多 **8ch TX + 8ch RX**（4 条数据 lane/方向，I2S 模式每条 lane 立体声），
  数据宽度 16–32-bit，采样率最高 192kHz；
- 支持主/从模式、3 种 I2S 格式（normal、left-justified、right-justified）以及
  4 种 PCM 格式（early、late1、late2、late3）；
- **TDM**：TRM 说明 TDM 模式最多 16ch，需要配置 `TFS = TDM_I2S`、
  `TDM_FSYNC_WIDTH_SEL0 = 1` 等；寄存器说明 TDM 模式仅 path0 生效；
- 引脚限制：`SDO1/SDI3`、`SDO2/SDI2`、`SDO3/SDI1` 共用 3 根引脚，因此外部全双工时
  不能把 4 条 TX + 4 条 RX 同时全部引出，需要按方向分配 lane；
- 当前驱动（`rockchip_i2s_tdm.c`）支持 `.set_tdm_slot`、`rockchip,bclk-fs`、
  `rockchip,tdm-fsync-half-frame`、`rockchip,i2s-tx-route`/`rx-route`；当前 Pro Max
  DTS 没有使用任何 TDM/路由属性，也没有 `i2s0_pins`，I2S0 只作为 ACodec 的内部
  数字音频链路；
- 若外接 I2S codec，不能只加一个 `i2s0_pins`：还要新增 simple-audio-card/DTS
  路由并处理与内部 ACodec（以及潜在的 DSM）共用 I2S0 的路由关系；当前 ACodec
  驱动初始化时会通过 GRF 选择 internal ACodec 路径。具体 PCM5102A 接入步骤见
  [外部 I2S DAC（PCM5102A）](external-i2s-pcm5102.md)。

#### 2.2.4 当前默认通道与数字回采（loopback）

```text
  Pro Max current default (no app):
    ALSA capture  hw:0,0  <-- ACodec ADC L (DiffadcL, mono) or max 2 ADC ch
    ALSA playback hw:0,0  --> ACodec DAI -> DAC L -> single LINEOUT

  I2STDM Digital Loopback Mode (I2S0 hardware, default Disabled):
    Disabled  : capture = local ADC/MIC only
    Mode1     : 4ch = ch0-1 MIC + ch2-3 playback reference
    Mode2     : 2ch = ch0 MIC(ADC L) + ch1 playback-right reference
    Mode2 Swap: 2ch = ch0 playback-left reference + ch1 MIC(ADC R)
```

- `I2STDM Digital Loopback Mode` 是 I2S0 控制器内部的数字回采，把 playback 数据
  混入 capture 流作为 AEC 参考，不是模拟侧 loopback；
- `uvc_app_tiny` 的 UAC 代码（`uac_amixer.h`）默认选择 `Mode2`
  （1 mic + 1 ref）；但 `COMPILE_FOR_UVC_UAC` 默认关闭，当前固件里该 control 为
  `Disabled`，所以没有硬件回采参考通道；
- 对 AINR 的含义：AINR 需要 16kHz/16bit/16ms 的单通道输入。默认 `DiffadcL` 只能
  提供左路模拟 MIC；要做双麦 BF 需改 `ADC Mode` 为 `SingadcLR`/`DiffadcLR` 并
  使用 MIC0+MIC1；要 AEC 参考则需外部回采或启用数字 loopback/对应 UAC 引用通道。
  使用 USB 声卡时走独立 ALSA card，不经过 ACodec/I2S0 这条链路。

> 依据：`rv1106.dtsi`、`rv1106-pinctrl.dtsi`、`rv1106-luckfox-pico-pro-max-ipc.dtsi`、
> `rv1106_codec.c/.h`、`rockchip_i2s_tdm.c/.h`、`rk_codec_digital.c`，以及 Rockchip
> RV1106 Datasheet Rev 2.0、RV1106 TRM V0.3（Chapter 16）、
> `Rockchip_Developer_Guide_Linux_RV1106_ACodec.pdf`。

### 2.3 设备树链路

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

### 2.4 控制项与硬件引出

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

## 3. media 音频 AI 降噪（AINR）现状与实测

### 3.1 组件和边界

`media/common_algorithm/common_algorithm/audio/rkaudio_algorithms/` 内置 Rockchip 的
采集端音频前处理算法（AEC/BF/ANR/AINR/AGC/EQ/SED 等）：

| 文件 | 作用 |
| --- | --- |
| `include/rkaudio_preprocess.h` | 采集端 AEC/BF/ANR/AINR 等统一下发和帧处理 API |
| `uclibc/libaec_bf_process.so` | 默认安装的普通版库，**不支持 AINR**（库内含 `AINR is close, please cantact RK owner`） |
| `uclibc/libaec_bf_process_ainr.so` | AI 降噪版本库（约 1.7MB），包含 RKNN/DNS/`RkAiNr*` 链路，安装时需重命名为 `libaec_bf_process.so` |
| `uclibc/libaec_bf_process_wakeup*.so` | Wakeup/多麦 NN 变体，当前 RV1106 默认未启用 |
| `librkaudio_common.so` | 音频算法公共 FFT/NEON 数学库 |
| `include/rkaudio_sed.h`、`uclibc/librkaudio_detect.so` | 声音事件检测 SED（婴儿哭/蜂鸣/玻璃碎），**不是降噪** |
| `conf/config_aivqe_ainr_nn.json` | AINR 的 VQE JSON 配置，AINR `status = enable`，模型路径指向 `rkaudio_model_ainr.rknn` |
| `conf/rkaudio_model_ainr.rknn` | AINR RKNN 模型，约 2.5MB |
| `conf/config_aivqe.json`、`config_aovqe.json`、`config_aoagc.json` | 普通 AEC/ANR/回声/AGC 配置，其中没有启用 AINR |

另外：
- `audio/rockaa/` 的 `librockaa.so`、`rockaa_capt`、`rockaa_play` 是 Rockchip 提供的
  离线/在线测试封装；它解析 JSON 配置并动态加载 `libaec_bf_process.so`、`librknnmrt.so`。
  `rockaa_capt` 不是独立算法，默认构建也没有安装（CMake 需 `ROCKAA_ENABLE`）。
- `audio/rkap_anr/`（`libRKAP_ANR.so`）和 `audio/rkap_3a/`（`libRKAP_3A.so`）是传统非 AI
  的 ANR/3A 库，当前 RV1106 默认未编入 media。
- `librkaudio_effect_eqdrc.so`、`rockaa_play` 属于播放端音效/EQ/DRC，不是采集端 AI 降噪。

**能力边界**：
- AINR 用于抑制除人声外的环境噪声（风扇、空调、键盘、环境底噪、路噪、人群噪声等），
  适合语音通话、语音识别前处理、UVC/UAC 采集链路；
- 不负责消除扬声器回声（由 AEC/BF/FastAEC 负责），也不是婴儿哭声/蜂鸣/玻璃碎检测
  （`librkaudio_detect.so`）；
- 相比传统谱估计 ANR，AINR 对非平稳噪声更自然，但算力/NPU 占用更高，也存在吞字、
  人声损伤或特定噪声泛化不足的风险。

### 3.2 AINR 运行约束

从库日志、头文件和 Rockchip 文档确认：

- 采样率：16kHz；位深：16-bit；帧长：必须 16ms（256 samples），否则报
  `Error: Only support 16ms in AINR`；
- AINR 模块要求单通道输入；多麦场景通常先经 BF 波束形成输出单路，再将单路送入 AINR；
- 需要同时加载：AINR 版 `libaec_bf_process.so`、`librkaudio_common.so`、
  `librknnmrt.so`、`rk_dvbm.ko` + `rknpu.ko` 以及 `/dev/rknpu`；
- 缺少 `/dev/rknpu` 时实测报：
  ```text
  E RKNN: failed to open /dev/rknpu node, need to insmod rknpu dirver!
  E RKNN: failed to open device, fd: -2
  ```
  后续会初始化失败/段错误；
- JSON 常见流程：AEC + BF + AES + AGC + AINR；`ainr.model_path` 必须是板端实际存在的
  `/oem/usr/share/vqefiles/rkaudio_model_ainr.rknn` 路径。

### 3.3 当前默认构建/固件中的实际状态

AINR 目前处于“源码和预编译模型/库都在仓库里，但默认固件没有真正启用”的状态：

1. `media/common_algorithm/Makefile` 的 RV1106 分支只设置
   `-DRKAPPLUS_ENABLE=TRUE`、`-DRKAPPLUS_WAKEUP_ENABLE=FALSE`、`-DRKAPPLUS_AED_ENABLE=TRUE`，
   **没有设置 `-DRKAPPLUS_AINR_ENABLE=TRUE`**；因此默认 media 安装的是普通版
   `libaec_bf_process.so`，不是 AINR 版；`librockaa.so`/`rockaa_capt` 也未安装。
2. media 的汇总输出 `build/work/media/share/vqefiles/` 里确实有全部 JSON/RKNN（包含
   `config_aivqe_ainr_nn.json` 和 `rkaudio_model_ainr.rknn`），但
   `project/rootfs/scripts/luckfox-buildroot-oem-pre.sh` 在 OEM 打包前会执行：
   ```bash
   lf_rm "$HOOK_STAGE_OEM"/usr/share/vqefiles/*
   ```
   导致烧到板上的 `/oem/usr/share/vqefiles/` 为空，AINR 模型/配置不在板端。
3. 新固件默认不启动应用（不执行 `RkLunch.sh` 里的 `insmod_ko.sh`），因此开机后
   `/oem/usr/ko/rknpu.ko` 不会自动加载，`/dev/rknpu` 不存在；需要手动执行
   `cd /oem/usr/ko && insmod rk_dvbm.ko && insmod rknpu.ko`，或由应用启动脚本加载模块。
4. `project/solutions/uvc/app/` 的 UAC 代码还在（`uvc_app/uac/uac.cmake` 等），但
   `COMPILE_FOR_UVC_UAC` 默认未启用、CMake 构建项未打开，默认只构建视频 UVC。
5. 硬件上 Pro Max 只能在 `P4`–`P9` 焊盘飞线接模拟音频，或使用 USB 声卡，见第 2 节。

### 3.4 板端实测（2026-12-22）

在 Pro Max 上用临时目录 `/tmp/ainr-test`（测完已清理）做了离线 AINR 验证：使用
`rockaa_capt`（由 `audio/rockaa/utils/rockaa_capt.c` 交叉编译）、AINR 版
`libaec_bf_process_ainr.so` 重命名为 `libaec_bf_process.so`、`librockaa.so`、
`librkaudio_common.so`、`librknnmrt.so`、改好模型路径的
`config_aivqe_ainr_nn.json` 和 5 秒 16kHz/16-bit 的 1mic+1ref WAV 文件：

```bash
cd /tmp/ainr-test
LD_LIBRARY_PATH=/tmp/ainr-test ./rockaa_capt \
  -I test_16k_1a1_5s.wav -O out_ainr.wav \
  -c 2 -C 1 -b 16 -r 16000 -Z 1 \
  -F config_aivqe_ainr_nn.json
```

参数：`-c 2` 总通道数、`-C 1` 远端回采通道数（1 mic + 1 ref）、`-I` 离线 WAV 输入、
`-F` JSON 配置。

实测结果（同一 5 秒文件、同一板子，1.6.0 与 RKNN2 2.3.0 runtime 各跑 3 次）：

| runtime | 平均单帧耗时 | 单帧 CPU 负载 | NPU 累计耗时 | 数据搬运耗时 |
| --- | --- | --- | --- | --- |
| 项目自带 1.6.0 | 6.150 / 6.158 / 6.187 ms | 约 38.5% | 1.178 / 1.180 / 1.184 s | 约 0.424 s |
| RKNN2 2.3.0 | 6.090 / 6.142 / 6.094 ms | 约 38.2% | 1.160 / 1.174 / 1.160 s | 约 0.425 s |

- 模型成功加载：`model input num: 15, output num: 15`、`Created Ainr project.`；
- 313 帧、5 秒音频，输出 WAV 约 160256 字节（正常生成）；
- 2.3.0 runtime 平均单帧约快 0.8%~1.0%、NPU 累计耗时约快 1.4%，数据搬运基本不变；
  差异很小，主要意义是版本/算子兼容性，不是显著的 AINR 性能提升；
- 当前 AINR 模型对 1.6.0 与 2.3.0 两个 runtime 均兼容；实测完成后已清理临时目录并
  卸载临时加载的 `rk_dvbm`/`rknpu` 模块。

### 3.5 主机侧 RKNN2 工具（当前环境）

RKNN2 SDK 位于 `/home/yuan/rknn2/`：

- `rknn-toolkit2-v2.3.0-2024-11-08/`：RKNN-Toolkit2 2.3.0、`rknpu2` runtime、文档和示例；
  - RV1106/uClibc runtime：
    `rknpu2/runtime/Linux/librknn_api/armhf-uclibc/librknnmrt.so`（2.3.0）；
  - Docker 镜像：`rknn-toolkit2:2.3.0-cp38`；
  - Toolkit2 2.3.0 可以正常 `rknn.load_rknn()` 加载本仓库的
    `rkaudio_model_ainr.rknn`；
  - `init_runtime(target='rv1106')` 需要 ADB 连接板子，当前板子默认没有 ADB 通道，
    所以板端验证仍建议走 C/C++ 的 `librknnmrt.so`；
- `rknn_model_zoo-v2.3.0-2024-11-08/`：含 `yamnet`、`wav2vec2`、`whisper`、
  `zipformer`、`mms_tts` 等音频相关示例，但没有现成的 AINR 降噪示例，不能替代 media 的
  `libaec_bf_process` 前处理链路。

当前仓库自带的是 media/iva 下的 `librknnmrt.so`（1.6.0），尚未替换为 RKNN2 2.3.0；
如后续升级需同步验证 IVA/其他 NPU 模型。

### 3.6 后续启用/验证步骤

1. **离线先听效果**：按 3.4 节临时准备 `rockaa_capt` + AINR 库/模型/JSON + 16k WAV，
   加载 `rk_dvbm.ko`/`rknpu.ko` 后跑离线/在线测试；建议先确认输入通道数和配置 JSON
   的 JSON 字段（`aec`/`bf`/`anr`/`ainr`/`agc`）与麦克风阵列一致。
2. **正式进入默认固件**：
   - 在 `media/common_algorithm/Makefile` 的 RV1106 分支增加
     `-DRKAPPLUS_AINR_ENABLE=TRUE`（同时保持 `RKAPPLUS_WAKEUP_ENABLE=FALSE`），让
     CMake 安装 AINR 版库（重命名为 `libaec_bf_process.so`）；
   - 修改 `project/rootfs/scripts/luckfox-buildroot-oem-pre.sh`（以及对应 nocsi/legacy
     脚本），不要无差别清空 `vqefiles`；至少保留 `config_aivqe_ainr_nn.json` 与
     `rkaudio_model_ainr.rknn`，或者按 target/feature 精细选择；
   - 启动时加载 `rk_dvbm.ko`、`rknpu.ko`（可由应用启动脚本/`RkLunch.sh` 调用
     `insmod_ko.sh` 或专门的音频初始化脚本）；否则 AINR 无法使用 NPU；
   - 如需 `rockaa_capt` 方便板端调试，可在 CMake 增加 `-DROCKAA_ENABLE=TRUE` 并安装
     `rockaa` 工具。
3. **应用接入**：
   - Rockit MPI：`RK_MPI_AI_SetVqeAttr(..., AIO_VQE_CONFIG_LOAD_FILE, ...)` 指定 JSON，
     再 `RK_MPI_AI_EnableVqe(...)`；注意 16kHz/16-bit/16ms 帧和 input/ref 通道布局；
   - 或直接调用 `rkaudio_preprocess_init(16000, 16, src_chan, ref_chan, &param)` /
     `rkaudio_preprocess_short(...)`，并链接 AINR 版 `libaec_bf_process`、
     `librkaudio_common`、`librknnmrt`；
   - Pro Max 需先从 `P4`–`P9` 接麦克风或使用 USB 声卡；`uvc_app_tiny` 若要做 UAC，
     需打开 `COMPILE_FOR_UVC_UAC` 并补齐音频采集/VQE 初始化链路。
4. 如果确认只用传统低算力降噪而不使用 NPU，可评估在 RV1106 打开 `rkap_anr`（传统
   ANR）或 `rkap_3a`（传统 AEC/ANR/AGC）；但它们目前默认未构建，且效果与 AINR 不同。

## 4. 双麦波束形成（BF）：硬件能力、算法来源与实测

### 4.1 结论：没有独立“硬件 BF”IP，BF 是 CPU NEON 软件算法

核对 RV1106 Datasheet Rev 2.0、RV1106 TRM V0.3（Chapter 16 I2S、Chapter 17
Digital Audio Codec、Chapter 21 Audio Codec）以及本仓库内核/媒体源码后，结论是：

- RV1106 的**音频硬件**只有：
  1. `I2S0_8CH`：最多 8ch TX + 8ch RX，支持 TDM；
  2. `Digital Audio Codec`（DSM/PWM 输出）；
  3. `Audio Codec`（ACodec）：2 路 ADC + 1 路 DAC/LINEOUT；
- 数据手册/TRM 中没有独立的 BF/AEC/ANR/VAD 加速器或寄存器块；`rockchip_vad.c` 也只
  匹配 `rk1808/rk3308/rk3568/rk3588`，`rv1106.dtsi` 没有 VAD 节点；
- 所谓“RV1106 beamforming”实际是 `media/common_algorithm` 里的 Rockchip 多麦阵列
  算法库 `libaec_bf_process.so` 中的 `Beamforming 3.0` 软件模块（`skv_beamforming_*`、
  `skv_BeamWEIGHTDOA_*`、`skv_swgsc_LMS_enhance_run` 等），在 Cortex-A7 的 CPU
  + NEON 上运行；当前普通版 `libaec_bf_process.so` 只依赖 `librkaudio_common.so`、
  `libc`、`libgcc`，**不需要 `librknnmrt.so` 或 `rknpu.ko`**；
- NPU 只用于神经网络子模块：AINR 模型（`rkaudio_model_ainr.rknn`）以及 Wakeup/SED
  模型。经典 BF、GSC、DOA、AEC、ANR、AGC 属于 CPU 软件处理；
- RV1106 硬件提供的是**多路音频输入能力**（ACodec 2 个 ADC、I2S0 多通道/TDM），
  而不是 BF 运算加速器。

```text
   MIC0 -> ADC L --\
                    +--> 2ch capture (16kHz/16bit/16ms) --+
   MIC1 -> ADC R --/                                     |
                                                         v
   playback -> I2S0 digital loopback (optional ref) --> AEC (optional)
                                                         |
                                                         v
                      Beamforming 3.0 (CPU NEON) --> 1ch output
                         |   (base BF/GSC auto when 2mic)
                         |-- optional DOA (side result, no audio change)
                         |-- optional ANR / AINR / AGC / EQ / ... after BF
                                                         |
                                                         v
                                              PCM out / UAC / network
```

### 4.2 当前仓库里的 BF 库与限制

- 普通版 `media/common_algorithm/common_algorithm/audio/rkaudio_algorithms/uclibc/libaec_bf_process.so`
  和 AINR 版 `libaec_bf_process_ainr.so` 都编入了 Beamforming 3.0；AINR 版额外带
  RKNN/DNS 模型链路；
- 库内字符串明确提示：
  - `This Beamform version is only used for 2 microphones!`
  - `We don't support more than two channels input audio`
  - `This AEC version is used for no more than 2 microphones!`
  因此**当前这份 uClibc 库最多支持 2 个麦克风**，不是 8 麦版本；I2S0 虽然能采 8ch，
  但软件 BF 库不接收 >2 路麦克风；
- 输入/输出：16kHz、16bit、每帧 16ms（256 samples），BF 输出为单通道；2mic 无回采
  时 `src_chan=2, ref_chan=0`；带 AEC 回采时常用 2mic+1ref（3ch）或
  `I2STDM Digital Loopback Mode=Mode1` 的 2mic+2ref（4ch）；
- JSON 入口（`rockaa`/Rockit VQE 读取）：
  - `bf.status = "enable"`、`bf.targ`、`bf.drop_ref_channel`；
  - `aec`、`fast_aec`、`aes`、`anr`、`agc`、`dereverb`、`howl`、`gsc`、`doa`、
    `ainr` 等子模块分别开关；无参考通道时 `aec` 必须关闭；
  - 多麦（2 麦）场景下即使 `model_en=0`，基础波束模块也会默认运行；
  - 直接 C API 入口是 `rkaudio_preprocess.h` 的
    `rkaudio_preprocess_init(rate, bits, src_chan, ref_chan, &param)` 和
    `rkaudio_preprocess_short(...)`，`param.bf_param->model_bf_en` 可设置
    `EN_Fix`/`EN_Doa`/`EN_GSC` 等子模块位，`Targ` 设置固定波束方向；
- 需要大于 2 麦的 BF 时，当前仓库没有可用库，需要 Rockchip 提供对应的多麦版本或使用
  外部/NPU 阵列算法；同样，RV1106 没有可单独打开的“硬件 BF”寄存器。

### 4.3 Pro Max 板端离线实测（2026-12-22）

用板端临时目录（测完已清理）和仓库自带
`rkaudio_algorithms/demo/test_16k_2mic_cmd.wav`、`rkaudio_test_2a1.wav` 各截取 5s，
使用 `rockaa_capt` + 普通版 `libaec_bf_process.so` + `librockaa.so` +
`librkaudio_common.so` 做离线测试（未放 `librknnmrt.so`，未加载 `rk_dvbm`/`rknpu`）：

```bash
# 纯 BF：2mic、无 ref；关闭 AEC，base BF 自动运行
LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt \
  -I two_mic_5s.wav -O out_bf.wav \
  -c 2 -C 0 -b 16 -r 16000 -Z 1 -F config_bf_only.json

# BF + DOA：只多输出 DOA 结果
LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt \
  -I two_mic_5s.wav -O out_bf_doa.wav \
  -c 2 -C 0 -b 16 -r 16000 -Z 1 -a -F config_bf_doa.json

# 2mic + 1ref：使用仓库默认 config_aivqe.json（AEC/ANR/AGC/...）
LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt \
  -I two_mic_ref_5s.wav -O out_full.wav \
  -c 3 -C 1 -b 16 -r 16000 -Z 1 -F config_aivqe.json
```

实测结果（5 秒音频，313 帧，16ms/帧）：

| 测试 | 平均单帧耗时 | 16ms 帧周期 CPU 负载 | 结果 |
| --- | --- | --- | --- |
| 纯 BF（2mic，无 ref） | 272us | 约 1.70% | 单通道 WAV 正常生成（160256 字节） |
| BF + DOA（2mic，无 ref） | 305us | 约 1.91% | 单通道 WAV 与纯 BF 输出相同；DOA 仅输出角度结果 |
| 完整 `config_aivqe.json`（2mic+1ref，AEC+FastAEC+BF+ANR+AGC+AES+Dereverb+Howling） | 1322us | 约 8.27% | 单通道 WAV 正常生成 |

- 库日志确认：`BEAMFORM-RELEASE-VERSION 3.0`、`This Beamform version is only used
  for 2 microphones!`、`This AEC version is used for no more than 2 microphones!`；
- 完整测试中 `model_en=0x4075`，其中 `BF` 基础波束默认工作，其他模块按 JSON 开关；
- 全程未加载 `rknpu`/`rk_dvbm`，说明 BF/AEC/ANR/AGC 不依赖 NPU；
- 测试 `gsc.status="enable"` 时库每帧报 `The gsc isn't support low power mode`，
  当前建议先用 `gsc.status="disable"` 的基础 BF，GSC 需后续单独验证；
- 另在板端执行 `amixer -c 0 cset name='ADC Mode' SingadcLR` 后，
  `arecord -D hw:0,0 -c 2 -r 16000 -f S16_LE -d 1` 可正常录出双通道 WAV
  （64044 字节），测完已恢复为 `DiffadcL`。

### 4.4 在 Pro Max 上真正用起来需要做什么

#### 4.4.1 硬件接线

- Pro Max 没有板载麦克风，需要从 `P4`–`P9` 焊盘引出 ACodec 的模拟输入：
  - 2 个差分 mic：`MIC0P/N` 接第一路差分，`MIC1P/N` 接第二路差分，选
    `ADC Mode = DiffadcLR`；
  - 2 个单端 mic：`MIC0P`、`MIC1P` 接两只单端 mic，选
    `ADC Mode = SingadcLR`；
  - 两路 mic 共用 `MICBIAS`（默认 0.9×AVDD，最大约 3mA），注意两只麦克风总偏置电流；
- 双麦阵列需要保证两只 mic 的模拟增益、灵敏度、相位/极性和物理间距一致。Rockchip
  文档以 2mic 线阵约 3.5cm 间距作为示例，实际间距要写入 DOA 的 `rad`（默认 0.0585m）；
- 若不使用 ACodec，也可以从 USB 声卡输入 2ch 或用外部 I2S/TDM 多麦 codec；但 RV1106
  只有一个 I2S0，当前它已被内部 ACodec 占用（外部 I2S 需要改 DTS/路由），且当前
  软件 BF 库仍只接受 2 个麦克风。

#### 4.4.2 Mixer、ALSA 采集与参考通道

```bash
# 2 个差分 mic
amixer -c 0 cset name='ADC Mode' DiffadcLR
# 或 2 个单端 mic
amixer -c 0 cset name='ADC Mode' SingadcLR

# 确认双通道 16k/16bit 采集
arecord -D hw:0,0 -c 2 -r 16000 -f S16_LE -d 5 /tmp/two_mic.wav

# 如需 2mic + 2ref 硬件数字回采（4ch，ch0-1 mic / ch2-3 ref）
amixer -c 0 cset name='I2STDM Digital Loopback Mode' Mode1
```

- 默认固件的 ACodec 是 `DiffadcL`，只启用左路单 mic，**必须先改成
  `SingadcLR`/`DiffadcLR`**，否则软件层只能拿到 1 路 mic，无法做双麦 BF；
- 该 mixer 设置不是 DTS 默认值；应用启动脚本或专门的音频初始化脚本需显式设置，
  或评估修改驱动默认 `adc_mode` 的方式；
- 纯 BF 无 AEC 时采集 2ch 即可；带 AEC 时需额外 ref（2mic+1ref 或
  `I2STDM Digital Loopback Mode=Mode1` 的 2mic+2ref）。

#### 4.4.3 软件接入路径

1. **离线/在线调试：`rockaa_capt`**

   当前默认 media 构建未安装 `rockaa_capt`（需要 `ROCKAA_ENABLE`），临时调试可交叉编译
   `audio/rockaa/utils/rockaa_capt.c` 并部署 `librockaa.so`、`libaec_bf_process.so`、
   `librkaudio_common.so`：

   ```bash
   # 离线 2mic BF-only（AEC 关闭）
   LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt -I two_mic.wav -O out_bf.wav \
     -c 2 -C 0 -b 16 -r 16000 -Z 1 -F config_bf_only.json

   # 在线采集 2mic BF-only
   LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt /tmp/cap2mic.wav -O /tmp/out_bf.wav \
     -D 0 -d 0 -c 2 -C 0 -b 16 -r 16000 -t 10 -Z 1 -F config_bf_only.json

   # 2mic + 1ref（AEC + BF）
   LD_LIBRARY_PATH=/tmp/bf-test ./rockaa_capt two_mic_ref.wav -O out_full.wav \
     -c 3 -C 1 -b 16 -r 16000 -Z 1 -F config_aivqe.json
   ```

   `config_bf_only.json` 可从 `config_aivqe.json` 复制，保留 `bf.status="enable"`，
   把 `aec`、`fast_aec`、`aes`、`anr`、`agc`、`dereverb`、`howl`、`gsc`、`doa`、
   `ainr` 全部设为 `disable`（`config_aivqe.json` 原文件已带 BF，但 AEC 需要 ref，
   无 ref 的 2ch 测试要关闭 AEC）。

2. **Rockit/AI VQE 路径**

   ```bash
   rk_mpi_ai_test --sound_card_name=hw:0,0 --device_rate 16000 --device_ch 2 \
     --out_rate 16000 --out_ch 1 --vqe_enable 1 \
     --vqe_cfg /oem/usr/share/vqefiles/config_bf_only.json
   ```

   `RK_MPI_AI_SetVqeAttr(..., AIO_VQE_CONFIG_LOAD_FILE, ...)` + `RK_MPI_AI_EnableVqe()`
   使用 JSON；2mic 输入、BF 输出 1ch，因此 `--out_ch 1`。带 AEC 时
   `--device_ch 4` 配合 `I2STDM Digital Loopback Mode=Mode1`（2mic+2ref）或外接 ref；
   注意 JSON 需要保留在 `/oem/usr/share/vqefiles/`（当前 OEM pre hook 会清空，见 3.3）。

3. **直接 C API 路径**

   ```c
   #include "rkaudio_preprocess.h"
   /* param.model_en = RKAUDIO_EN_BF;  // 带 AEC 时再加 RKAUDIO_EN_AEC
    * bf = (SKVPreprocessParam *)param.bf_param;
    * bf->model_bf_en = EN_Doa | EN_Fix | ...;  // 按需选择子模块
    * bf->Targ = ...;                           // EN_Fix 时设置波束方向
    * bf->ref_pos / num_ref_channel / drop_ref_channel 按输入布局设置
    */
   rkaudio_preprocess_init(16000, 16, 2, 0, &param);   // 2mic, no ref
   rkaudio_preprocess_short(st, in, out, in_size / 2, &wakeup);
   ```

   链接 `-laec_bf_process -lrkaudio_common` 即可做 BF；AINR 版本才需要
   `-lrknnmrt`、`rknpu.ko` 和 `rk_dvbm.ko`。固定方向波束 `EN_Fix`、`Targ` 在
   直接 API 中最明确；`rockaa` JSON 里 `bf.targ` 存在，但实测 JSON 入口只设置了基础
   BF/DOA，未验证如何从 JSON 单独置 `EN_Fix` 位。

4. **UVC/UAC 应用注意**

   `uvc_app_tiny` 的 UAC 目前默认选 `HARDWARE_REF_MODE2`（2ch = 1mic + 1ref），而且
   `COMPILE_FOR_UVC_UAC` 默认关闭；要做双麦 BF，必须至少改为 `Mode1` 的
   `I2STDM Digital Loopback Mode`（4ch = 2mic + 2ref）或外部 2mic+ref 输入，并让
   VQE 配置接收 2mic + ref，否则只有 1 个 mic，BF 不会工作。

### 4.5 局限与建议

- 当前库最大 2mic；8ch I2S0/TDM 只是硬件采集能力，不能直接变成 8 麦 BF；
- BF/GSC/DOA/AEC/AGC 是 CPU 软件算法，不占 NPU；只有 AINR/Wakeup/SED 的 NN 模型
  需要 NPU；若同时开 AINR，先完成 BF 得到单路 16k/16bit/16ms，再送 AINR；
- 先接好 2 个相位/幅度一致的 mic，关闭 `gsc`（当前库开 GSC 会报
  `The gsc isn't support low power mode`），用纯 BF + `config_aivqe.json`（带 ref）
  调通，再逐步开启 DOA/ANR/AINR/AGC；
- 建议先在 Pro Max 上焊 P4–P9 的 2 个麦克风（或使用 2ch USB 声卡）做离线/在线
  验证；板端默认固件不会自动设置 `ADC Mode`、不会保留 vqefiles，也不会加载 rknpu。

## 5. 旧 1.1.5 ALSA patch 清理记录（均不再需要）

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

## 6. 后续音频工作建议

- ALSA 仍以 Buildroot 2025.02.21 的 `alsa-lib 1.2.13` 为准；升级 Buildroot 时直接跟随
  其版本，不要再把 `alsa-lib` 复制回 `media/`。
- 在 uClibc/GCC 8.3 下若确实出现编译阻塞，只在
  `project/patches/buildroot/alsa-lib/1.2.13/` 添加最小 patch 并记录原因；
  `CONFIG_ALSA_LIB` 等 media 开关已移除，不再维护第二套源码构建。
- 32-bit 采集/回放链路的增益、DC 阻断、降噪等音频处理放在应用、ALSA plugin 或 DSP
  层；内核层保留 I2S/PDM/ADC/DAC/mixer 标准接口，避免修改 libasound 私有行为。
- 需要增删 ALSA 工具时只改对应 Buildroot defconfig 的 `ALSA_UTILS` / `ALSA_UTILS_*`
  选项并重建 rootfs；不要从 media 携带私有预编译包。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
