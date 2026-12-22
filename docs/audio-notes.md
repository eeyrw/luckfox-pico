# 音频栈现状与 ALSA 说明

本文记录当前 SDK 的音频构建路径和 ALSA 状态；平台后续重点关注音频。原则是
**优先使用标准上游 ALSA/内核接口，不把 vendor 逻辑塞进 libasound**。

## 1. 当前构建路径

### Buildroot rootfs 中的 ALSA

Buildroot 2025.02.21 自带标准 `alsa-lib 1.2.13`，这是当前 SDK 唯一的 ALSA 库来源：

- `project/buildroot/configs/luckfox_pico_defconfig` 启用 `BR2_PACKAGE_ALSA_LIB=y`，
  默认板型 rootfs 会由 Buildroot 构建并安装 `libasound.so.2`（不含 `alsa-utils`）；
- `luckfox_pico_w_defconfig` 还启用了 `BR2_PACKAGE_ALSA_UTILS`、
  `BR2_PACKAGE_BLUEZ_ALSA`、`PULSEAUDIO` 等，对应 rootfs 额外带
  `alsamixer`/`amixer`/`aplay` 等工具；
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

## 2. 旧 1.1.5 ALSA patch 清理记录（均不再需要）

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

## 3. 后续音频工作建议

- ALSA 仍以 Buildroot 2025.02.21 的 `alsa-lib 1.2.13` 为准；升级 Buildroot 时直接跟随
  其版本，不要再把 `alsa-lib` 复制回 `media/`。
- 在 uClibc/GCC 8.3 下若确实出现编译阻塞，只在
  `project/patches/buildroot/alsa-lib/1.2.13/` 添加最小 patch 并记录原因；
  `CONFIG_ALSA_LIB` 等 media 开关已移除，不再维护第二套源码构建。
- 32-bit 采集/回放链路的增益、DC 阻断、降噪等音频处理放在应用、ALSA plugin 或 DSP
  层；内核层保留 I2S/PDM/ADC/DAC/mixer 标准接口，避免修改 libasound 私有行为。
- 需要 `amixer`/`aplay` 等命令时启用对应 Buildroot defconfig 的 `ALSA_UTILS` 选项并重建
  rootfs；不要从 media 携带私有预编译包。
