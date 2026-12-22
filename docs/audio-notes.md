# 音频栈现状与 ALSA 说明

本文记录当前 SDK 的音频构建路径和 ALSA 升级状态；平台后续重点关注音频。原则是
**优先使用标准上游 ALSA/内核接口，不把 vendor 逻辑塞进 libasound**。

## 1. 当前构建路径

### Buildroot rootfs 中的 ALSA

Buildroot 2025.02.21 自带标准 `alsa-lib 1.2.13`。`luckfox_pico_w_defconfig`
启用了 ALSA 工具/BlueZ ALSA 等（如 `BR2_PACKAGE_ALSA_UTILS`、`BR2_PACKAGE_BLUEZ_ALSA`），
因此对应 target 的 rootfs 会由 Buildroot 正常构建/安装 `libasound.so.2.0.0` 和
`alsamixer`/`aplay` 等工具；默认 `luckfox_pico_defconfig` 不启用 ALSA 组件。

### media 侧的 ALSA（已升级到 1.2.13）

- `media/alsa-lib/alsa-lib-1.2.13.tar.bz2`：标准上游源码包
  （sha256 `8c4ff37553cbe89618e187e4c779f71a9bb2a8b27b91f87ed40987cc9233d8f6`），
  与 Buildroot 2025.02.21 固定版本一致。
- 已删除旧的 `alsa-lib 1.1.5` 源码包、三个旧预编译库 tarball、vendor 补丁和
  `project/patches/media/alsa-lib` 目录；当前 media 侧 **0 个 ALSA patch**。
- `media/cfg/cfg.mk` 默认 `CONFIG_ALSA_LIB ?= n`，当前 target 默认不编译它；需要时在
  BoardConfig 中使用 `export CONFIG_ALSA_LIB=y` 启用。
- `media/alsa-lib/Makefile` 启用后直接从干净源码构建；非 glibc（uClibc）工具链自动加
  `--without-versioned`（与 Buildroot 行为一致），安装到 media 输出：
  `include/alsa/*`、`root/usr/lib/libasound.so.2.0.0`。
- 已用当前 uClibc 工具链验证源码构建通过（约 23s），生成 `libasound.so.2.0.0`
  大小约 1.2MB，不再包含旧的 `ALSA_LIB_ADD_GAIN` 环境变量逻辑。
- `media/libv4l/` 也使用标准源码/仓库自带预编译包，不再维护旧 `libv4l`/`argp` patch。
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
   `ALSA_LIB_ADD_GAIN`，左移除最后两路外的采集样本（隐藏增益 hack）。已删除；旧预编译
   库中的该字符串也随旧 tarball 一起清理，采集增益应由应用/ALSA 控件显式完成。
6. `0006-alsa-lib-fix-the-overflow-if-DCB_FILTER_16BIT-is-def.patch`：把 DCB 滤波器
   的 `a1_y_prev` 从 `int16_t` 改为 `int32_t`，随 `0004` 一起删除。
7. `0007-pcm-Fix-two-bugs-in-snd_pcm_area_silence.patch`：上游 2018 修复
   `snd_pcm_area_silence()` 的尾部指针/24-bit 循环问题，会留下随机静音数据/爆音；
   该修复已包含在 ALSA 1.2.13 中，patch 已删除。

## 3. 后续音频工作建议

- 当前 media 侧与 Buildroot 均已对齐标准 **alsa-lib 1.2.13**；升级 Buildroot 时同步升级
  `media/alsa-lib` 源码版本，保持两边版本一致。
- 标准 ALSA 1.2.13 在 uClibc/GCC 8.3 下已能直接构建，不再需要 vendor ALSA patch；
  只有出现确定的 uClibc 编译阻塞时才在 `project/patches/media/` 新增最小 patch，并记录
  原因。
- 32-bit 采集/回放链路的增益、DC 阻断、降噪等音频处理放在应用、ALSA plugin 或 DSP
  层；内核层保留 I2S/PDM/ADC/DAC/mixer 标准接口，避免修改 `media/alsa-lib` 私有行为。
- 如后续开启 `CONFIG_ALSA_LIB=y`，请使用当前标准 1.2.13 源码和工具链直接编译；不要再
  引入旧预编译 vendor tarball。
