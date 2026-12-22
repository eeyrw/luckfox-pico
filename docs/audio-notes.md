# 音频栈现状与 ALSA patch 说明

本文记录当前 SDK 中与音频相关的构建资产、历史 ALSA patch 的实际作用，以及后续做音频
功能时的建议。平台后续会重点关注音频；原则是**优先使用标准上游 ALSA/内核接口，不把
vendor 逻辑塞进 libasound**。

## 1. 当前构建路径

- `media/alsa-lib/` 自带 `alsa-lib 1.1.5` 源码包和预编译库包：
  - `alsa-lib-1.1.5-arm-rockchip830-linux-uclibcgnueabihf.tar.bz2`（当前 RV1106/RV1103 uClibc 平台）
  - `alsa-lib-1.1.5-arm-rockchip830-linux-gnueabihf.tar.bz2`
  - `alsa-lib-1.1.5-aarch64-rockchip1031-linux-gnu.tar.bz2`
- `media/cfg/cfg.mk` 默认 `CONFIG_ALSA_LIB ?= n`，当前所有 target 都不启用 ALSA 源码构建。
- `media/alsa-lib/Makefile` 在 `pre-built` 存在时直接解压预编译 tarball；只有删除预编译包
  才会从 `alsa-lib-1.1.5.tar.bz2` 源码构建并应用
  `project/patches/media/alsa-lib/1.1.5/`（当前仅保留一个上游 silence bug 修复）。
- `media/libv4l/` 同样默认使用仓库预编译库，旧 `libv4l/argp` patch 已移除。
- 应用侧 `project/app/uvc_app_tiny/` 含 UAC 相关模块和 `uvc_mpi_cfg.conf`；UVC 视频链路
  的 ISP/MPP 说明见 [camera-isp-mpp-notes.md](camera-isp-mpp-notes.md)。

## 2. 历史 ALSA patch 都做了什么

原始 `project/patches/media/alsa-lib/1.1.5/` 共 7 个 patch，已审计并清理为只剩 0007：

1. `0001-no-mmu.patch`：无 MMU 平台分支，探测 `fork()` 并在缺失时用 `vfork()` 替代。
   当前 ARM Linux 有 MMU，不需要。
2. `0002-dlmisc.patch`：为 FLAT/Blackfin 等无 `dlfcn.h` 的平台提供 RTLD 空定义并条件
   包含头文件。uClibc 有动态加载，移除。
3. `0003-conditional-enabling-of-libdl-in-m4.patch`：`alsa.m4` 对无 dlopen 平台去掉
   `-ldl`。当前平台有 libdl，移除。
4. `0004-add-dcbfilter-16bit-process.patch`：在 `snd_pcm_readi()` 中增加 6 声道 16-bit
   直流阻断滤波器（`DCBDoing()` / `dc_filter_left/right1..3()`），代码整体包在
   `#ifdef DCB_FILTER_16BIT` 中，但补丁自己只写了注释掉的 `//#define DCB_FILTER_16BIT`，
   当前构建默认不生效。已删除；如后续产品需要 DC 阻断，建议在应用 DSP/ALSA 插件层
   用标准接口实现，不修改 libasound 源码。
5. `0005-add-gain-for-audio-input.patch`：在每次 `snd_pcm_readi()` 后调用 `add_gain()`；
   运行时读取环境变量 `ALSA_LIB_ADD_GAIN`，若设置则把除最后两个通道以外的 16-bit
   采集样本左移 `level` 位（隐藏的采集数字增益，`channels - 2` 是给音频回环通道留的）。
   预编译 `libasound.so` 中仍可见 `ALSA_LIB_ADD_GAIN` 字符串，说明旧预编译库包含该
   行为；环境变量未设置时函数空转。已从源码 patch 删除，后续重建预编译库应使用标准
   行为；采集增益改由应用/ALSA 控件或上层音频处理完成。
6. `0006-alsa-lib-fix-the-overflow-if-DCB_FILTER_16BIT-is-def.patch`：把 `0004` 中
   `a1_y_prev` 从 `int16_t` 改为 `int32_t`，修复 DCB 开启时的乘法溢出。随 `0004` 删除。
7. `0007-pcm-Fix-two-bugs-in-snd_pcm_area_silence.patch`：上游 2018 修复两个
   `snd_pcm_area_silence()` bug：
   - 64-bit 批量清零剩余样本时没有推进 `dst` 指针，导致重复清开头而非清尾部；
   - 24-bit 格式只有单样本代码、没有循环，连续多帧静音不完整，会产生随机尾部数据/
     爆音/噪声。
   保留在源码 fallback patch 集中；若后续升级到新版本 ALSA（Buildroot 2025.02.21 自带
   ALSA 1.2.13）则不再需要。

## 3. 后续音频工作的建议

- **优先升级/采用标准 ALSA**：当前 `1.1.5` 很旧，若启用 `CONFIG_ALSA_LIB=y` 或做音频
  功能，建议直接引入更新版 ALSA（对应 Buildroot 的 1.2.x 版本）并重建当前平台所需的
  prebuilt tarball，而不是在 1.1.5 上继续叠加 vendor patch。
- **隐藏环境变量/库内增益不要沿用**：`ALSA_LIB_ADD_GAIN` 这类库内左移会带来削波、
  与硬件 PGA/数字增益重复、行为不可见等问题；应在应用层或 ALSA mixer/plugin 中显式
  配置。
- **采集/回放与 DSP 分层**：DCB/降噪/增益等放在应用或标准 ALSA 插件；内核层保留
  I2S/PDM/ADC/DAC 与 mixer 控件，避免修改 libasound 私有逻辑。
- **重建预编译库时同步清理**：替换 `media/alsa-lib/*.tar.bz2` 后，确认源码构建与
  prebuilt 一致，并删除 `project/patches/media/alsa-lib` 中不再需要的 patch。
