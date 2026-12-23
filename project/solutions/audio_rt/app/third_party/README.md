# third_party/fluidsynth

- Upstream: FluidSynth 2.4.8
  <https://github.com/FluidSynth/fluidsynth/archive/refs/tags/v2.4.8.tar.gz>
- License: LGPL-2.1-or-later（见同目录 `LICENSE`；库以静态方式链接进本 app，
  后续如需修改 FluidSynth 源码，请同时遵守 LGPL 对用户的重新链接权利）。
- 说明：这里只把 FluidSynth 作为用户态 app 的第三方源码 vendored 进来，**没有**
  启用 Buildroot 的 `BR2_PACKAGE_FLUIDSYNTH` 包；构建脚本 `scripts/build.sh`
  会按 `Makefile` 中的裁剪选项将核心库静态编译到 `build/fluidsynth/src/libfluidsynth.a`。
- 已关闭：ALSA/OSS/Pulse/PipeWire/JACK/SDL/PortAudio 等自带音频驱动，DBus、
  readline、libsndfile、libinstpatch、network、systemd、OpenMP 等；app 自己
  控制 ALSA PCM 输出、MIDI sequencer 输入和线程/CPU 亲和性。
- **本地性能补丁**（针对 Cortex-A7/NEON，保持 FX 与 4 阶插值质量不变）：
  - `src/rvoice/fluid_rvoice_dsp.cpp`：16-bit 样本 4 阶插值 NEON 向量化并展开 2 个
    输出样本；
  - `src/rvoice/fluid_rvoice_mixer.c`：常幅值 `fluid_rvoice_buffers_mix` 快速路径，
    跳过 amp ramp 并允许 NEON 向量化；
  - `src/rvoice/fluid_iir_filter_impl.cpp`：无 sweep 时的稳态快路径 + Transposed
    Direct Form II 滤波结构。
- 依赖：GLib 2/GThread（由 `audio_rt` solution 的 `buildroot/libglib2.config` 中 `BR2_PACKAGE_LIBGLIB2=y` 提供）；
  构建时还需要 `cmake`/`ninja`/pkg-config。
