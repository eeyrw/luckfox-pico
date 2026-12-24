# `fluidsynth_rt` — RV1106 Cortex-A7 实时 FluidSynth 合成器

从 RPi2 工程 `/home/yuan/rpi2-audio/app/fluidsynth_rt` 移植，保留其 Cortex-A7 /
NEON 优化、单线程 ALSA hw 直写、SCHED_FIFO、mlockall、母带 FX 与实时统计逻辑。

## 与 RPi2 版本的主要差异

- 工具链/rootfs：使用当前 Board 的 Buildroot 2025.02.21 sysroot 和
  `arm-rockchip830-linux-uclibcgnueabihf`（uClibc）；
- GLib 依赖：由 `audio_rt` solution 的 `buildroot/libglib2.config` 中 `BR2_PACKAGE_LIBGLIB2=y` 提供（rootfs 已有
  `libglib-2.0` / `libgthread-2.0`），不把 GLib vendored 进 app；
- 默认值调整为当前 Pro Max：
  - SoundFont：`/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2`
  - ALSA PCM：`hw:CARD=rvacodec,DEV=0`
  - CPU：`0`（RV1106 单核）
  - worker CPU / virtual-in CPU：`0`
  - polyphony：默认 `64`（测试完整 `1812_Overture.mid` 0 XRUN；轻曲可手动调高）
- `third_party/fluidsynth`：FluidSynth 2.4.8 源码保持原样（含 RPi2 的 Cortex-A7
  NEON/float/DSP 优化），只静态编译其核心库；
- 保留 `--headphones` 仅作 RPi2 兼容选项，Luckfox RV1106 默认不使用。

## 构建

先确保 audio_rt solution 的 Buildroot fragment 已合并（`BR2_PACKAGE_LIBGLIB2=y`）并完成 rootfs 构建，然后：

```bash
# 通过统一 app 入口构建
./project/scripts/debug/app.sh fluidsynth_rt build

# 或直接 make
make -C project/solutions/audio_rt/app RK_APP_OUTPUT=$PWD/output/out/apps/fluidsynth_rt
```

产物：`output/boards/<board-id>/build/out/apps/fluidsynth_rt/bin/fluidsynth_rt`（兼容路径 `output/out/apps/fluidsynth_rt/bin/fluidsynth_rt`），链接 `libasound`、
`libglib-2.0`、`libgthread-2.0`，`libfluidsynth` 静态链接。

## 部署与运行

SoundFont 与 MIDI 不放进 rootfs/Git，按需放到板端 `/usr/local/fluidsynth`（rootfs 可写 UBIFS）：

```bash
# rootfs 需要 libglib2 运行库；当前 Pro Max rootfs 已包含
# /usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2
# /usr/local/fluidsynth/midi/...（从主机 midi合集 拷贝）
./project/scripts/debug/app.sh fluidsynth_rt deploy
```

运行示例（内核已启用 `CONFIG_SND_SEQUENCER`，默认打开 `/dev/snd/seq` 输入端口；
仅文件播放可加 `--no-seq`）：

```bash
BOARD_HOST=172.32.0.93
ssh root@$BOARD_HOST '/oem/usr/bin/fluidsynth_rt --seconds 5 \
  --sf2 /usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2 \
  --device hw:CARD=rvacodec,DEV=0 \
  --midi-file "/usr/local/fluidsynth/midi/12_Days_Of_Christmas.mid" --profile'

# 实时 MIDI：先启动 app，再用 aplaymidi 发到 128:0
ssh root@$BOARD_HOST '/oem/usr/bin/fluidsynth_rt --seconds 0 --device hw:CARD=rvacodec,DEV=0'
ssh root@$BOARD_HOST 'aplaymidi -p 128:0 /usr/local/fluidsynth/midi/12_Days_Of_Christmas.mid'
```

详细参数见 `--help`、原始 RPi2 说明 `README.rpi2.md` 与项目文档
`docs/topics/fluidsynth-rt.md`。
