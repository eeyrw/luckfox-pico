# `fluidsynth_rt` 移植与 PREEMPT_RT 验证

> **这篇讲什么**：`fluidsynth_rt` 实时 MIDI 合成器的移植、构建、部署、性能数据和
> 与 [PREEMPT_RT 实时内核](preempt-rt.md) 的配合。

本文记录把 RPi2 工程 `/home/yuan/rpi2-audio/app/fluidsynth_rt` 移植到
Luckfox Pico Pro Max（RV1106G3 / Cortex-A7 单核 / Buildroot / uClibc）的过程，
以及在板端真实声卡 `rvacodec` 上播放 GeneralUser GS + MIDI 的实测结果。

## 1. 结论

- 合成器已移植为项目应用包 `project/solutions/audio_rt/app/`，源码包含 RPi2 的
  FluidSynth 2.4.8 vendored 源码及其 Cortex-A7/NEON/float DSP 优化；
- 交叉编译通过，产物 `output/boards/<board-id>/build/out/apps/fluidsynth_rt/bin/fluidsynth_rt`（兼容路径 `output/out/apps/fluidsynth_rt/bin/fluidsynth_rt`）
  ~1.2 MB，静态链接 `libfluidsynth`，动态链接 `libasound`、`libglib-2.0`、
  `libgthread-2.0`、`libstdc++`、`libgcc_s`、uClibc；
- 板端 `GeneralUser-GS.sf2`（30.8 MB）加载约 1.0 s，`mlockall` 成功；
- 内核已启用 `CONFIG_SND_SEQUENCER=y`，板端 `/dev/snd/seq` 可用；`aplaymidi`
  实时 MIDI 输入实测 `seq_events=43`、`seq_overflows=0`、`xruns=0`；
- RT 内核 `5.10.160-rt89` 上，真实硬件声卡
  `hw:CARD=rvacodec,DEV=0` 播放完整重负载
  `/usr/local/fluidsynth/midi/1812_Overture.mid`：
  - 默认 `polyphony=64`、`period_size=256`、`periods=2`（5.333 ms period /
    10.667 ms buffer）；
  - 音频 63.701 s / wall 63.712 s（1.000x），`xruns=0`，CPU 63.7%；
  - `peak=10124/32767`，synth avg 3.323 ms / p99 5.483 ms / max 17.021 ms；
- 默认复音改为 **64**：RV1106 单核上 `polyphony=160` 播放 1812 会持续过载，
  不是 RT 补丁或缓冲不足（见第 5 节）；
- RT 效果在带外部 CPU 负载的唤醒抖动测试中最明显：RT 内核 1 ms 周期
  `SCHED_FIFO 80` 任务最大抖动 32~44 us、无 >100 us 样本；旧非 RT 5.10.160
  内核最大抖动 848~1387 us、有 11~12 个 >100 us 样本。

## 2. 依赖与构建

### 2.1 GLib2（Buildroot 提供）

FluidSynth 2.x 硬依赖 GLib/gthread。基础 `luckfox_pico_defconfig` 不再内置
`libglib2`；`audio_rt` solution 通过自己的 Buildroot fragment 提供：

```conf
# project/solutions/audio_rt/buildroot/libglib2.config
BR2_PACKAGE_LIBGLIB2=y
```

构建结果：Buildroot 2025.02.21 的 `libglib2 2.82.5`，安装到板级 staging sysroot
和 rootfs，提供运行库：

```text
/usr/lib/libglib-2.0.so.0.8200.5
/usr/lib/libgthread-2.0.so.0.8200.5
/usr/lib/libgobject-2.0.so.0.8200.5
/usr/lib/libgio-2.0.so.0.8200.5
/usr/lib/libgmodule-2.0.so.0.8200.5
```

它们依赖的 `libintl`、`libiconv`、`libpcre2-8`、`libffi`、`libmount`、`libz`
在当前 rootfs 已存在。`luckfox_pico_slim_defconfig` 保持精简，未自动加入；若用
slim 构建，需要自行补 `BR2_PACKAGE_LIBGLIB2=y`；标准做法由 audio_rt solution 的 Buildroot fragment 提供。

> 当前板端已把上述运行库同步到 rootfs（没有全量重烧）；后续正式构建由
> Buildroot defconfig 自动产生。`app.sh fluidsynth_rt` 只部署应用二进制，GLib
> 仍作为通用系统库由 Buildroot/rootfs 提供，不放进 app 目录。

### 2.2 应用包与编译选项

```text
project/solutions/audio_rt/app/
├── Makefile
├── README.md / README.rpi2.md
├── .gitignore
├── src/main.cpp
└── third_party/fluidsynth/    # FluidSynth 2.4.8 + RPi2 Cortex-A7 优化
```

Makefile 使用当前板级 Buildroot sysroot 的 `glib-2.0`、`gthread-2.0`、
`alsa` pkg-config，以及 Buildroot 生成的 CMake toolchain file；FluidSynth 关闭
全部自带音频/MIDI 驱动、编译为静态库 `libfluidsynth.a`，保留：

```text
enable-floats=ON
-O3 -march=armv7-a -mfpu=neon -mfloat-abi=hard
-funsafe-math-optimizations -fno-math-errno -fno-signed-zeros
-fno-trapping-math -fopenmp-simd
```

检查 FluidSynth 核心库反汇编可见 NEON 向量指令；应用链接依赖检查：

```text
libgthread-2.0.so.0
libglib-2.0.so.0
libasound.so.2
libstdc++.so.6
libgcc_s.so.1
libc.so.0
ld-uClibc.so.1
```

构建命令：

```bash
./project/scripts/debug/app.sh fluidsynth_rt build
```

或直接：

```bash
make -C project/solutions/audio_rt/app \
  RK_APP_OUTPUT=$PWD/output/out/apps/fluidsynth_rt  # 兼容路径；也可指向 output/boards/<board-id>/build/out/apps/fluidsynth_rt
```

`app.sh` 已加入 `fluidsynth_rt` 快捷名称，`deploy` 会把二进制同步到板端
`/oem/usr/bin/fluidsynth_rt`。

### 2.3 相对 RPi2 版本的适配

- 默认 SoundFont：
  `/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2`
- 默认 ALSA PCM：`hw:CARD=rvacodec,DEV=0`
- 默认渲染 CPU / worker CPU / virtual-in CPU：`0`（单核）
- 默认复音：`64`（RPi2 默认 160 在 RV1106 单核上跑重负载会超时）
- `--headphones` 仅保留作为 RPi2 兼容参数，当前板子不使用
- 其余 RT/调度、ALSA 直写、母带 EQ/压缩、NRPN、统计与 `--profile` 功能保持原实现

## 3. 板端数据与部署

SoundFont 与 MIDI 合集已拷贝到板端 rootfs 的 `/usr/local/fluidsynth/`：

```text
/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2   # 30.8 MB
/usr/local/fluidsynth/midi/                           # 479 个文件（MIDI/wav 等）
```

选择 `/usr/local` 的原因：

- `/data -> userdata` 实际指向 `userdata` UBI 分区，只有约 2.2 MB 可用，放不下；
- `/usr/local` 位于 181 MB 的 rootfs 上，且 `update-rootfs.sh` 默认排除
  `/usr/local`，后续文件级同步 rootfs 不会删除这些文件；
- 拷贝后 rootfs 使用约 132.7 MB，剩余 48.6 MB；`/oem` 使用约 16.3 MB / 20.2 MB。

当前部署状态：

```text
板端 /oem/usr/bin/fluidsynth_rt
板端 /usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2
板端 /usr/local/fluidsynth/midi/...
```

重新拷贝数据的命令示例（主机侧）：

```bash
export BOARD_PASSWORD=luckfox
source project/scripts/debug/board-common.sh
setup_board_auth
ssh_rsh=$(ssh_rsh_command)

board_ssh 'mkdir -p /usr/local/fluidsynth/soundfonts /usr/local/fluidsynth/midi'
board_rsync -a --no-times --checksum --numeric-ids -e "$ssh_rsh" \
  '/home/yuan/下载/GeneralUser_GS_v2.0.3--doc_r6/GeneralUser-GS/GeneralUser-GS.sf2' \
  root@172.32.0.93:/usr/local/fluidsynth/soundfonts/
board_rsync -a --no-times --checksum --numeric-ids -e "$ssh_rsh" \
  '/mnt/C/Users/yuan/Desktop/midi合集/' \
  root@172.32.0.93:/usr/local/fluidsynth/midi/
```

## 4. 运行方式

板端当前真实可用的播放硬件声卡只有：

```text
card 0: rvacodec [rv-acodec], device 0
```

运行默认参数（当前内核 `CONFIG_SND_SEQUENCER=y`，默认会打开 ALSA sequencer
输入端口；如果只是文件播放也可以加 `--no-seq` 关闭）：

```bash
ssh root@172.32.0.93 \
  '/oem/usr/bin/fluidsynth_rt --seconds 5 --profile \
   --midi-file "/usr/local/fluidsynth/midi/12_Days_Of_Christmas.mid"'
```

实时 MIDI 输入（另开终端发送）：

```bash
ssh root@172.32.0.93 \
  '/oem/usr/bin/fluidsynth_rt --seconds 0 --device hw:CARD=rvacodec,DEV=0'
# 板端/另一 SSH 会话：
aplaymidi -l                         # 128:0 fluidsynth_rt MIDI IN
aplaymidi -p 128:0 /usr/local/fluidsynth/midi/12_Days_Of_Christmas.mid
```

重负载测试：

```bash
ssh root@172.32.0.93 \
  '/oem/usr/bin/fluidsynth_rt --no-seq --profile \
   --device hw:CARD=rvacodec,DEV=0 \
   --midi-file "/usr/local/fluidsynth/midi/1812_Overture.mid"'
```

输出统计示例（5 秒轻曲）：

```text
[fluid_rt] sf2=/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2
[fluid_rt] ALSA hw: rate=48000 period_size=256 periods=2 buffer=512 frames
[fluid_rt] loaded SoundFont id=1 in 0.98 s
[fluid_rt] mlockall(MCL_CURRENT|MCL_FUTURE) ok
[fluid_rt] scheduler=SCHED_FIFO priority=80 (requested cpu=0)
[fluid_rt] done: frames=240128 (audio=5.003 s, wall=4.995 s, realtime=1.002x)
[fluid_rt] stats: xruns=0 synth_errors=0 ... peak=6434/32767 cpu=19.8%
```

注意：

- `CONFIG_SND_SEQUENCER=y` 已加入 audio_rt solution 的
  `project/solutions/audio_rt/kernel/config/rv1106-preempt-rt.config`，只更新内核
  `boot` 分区后 `/dev/snd/seq` 即出现；无需额外加载模块；
- `--headphones` 是 RPi2 留下的参数，在 RV1106 上无对应声卡；当前使用
  `rvacodec` 真实硬件声卡。

## 5. 测试结果

测试环境：RV1106 Pro Max / SPI NAND / Buildroot / uClibc，
`hw:CARD=rvacodec,DEV=0`，48 kHz S16_LE 双声道，256 frame × 2 period
（5.333 ms period / 10.667 ms buffer），`SCHED_FIFO 80`，CPU0，`mlockall`。

### 5.1 复音数与 1812 负载

`1812_Overture.mid` 的 20 s 片段，RT 内核下不同配置：

| 配置 | XRUN | 实际耗时/音频 | CPU | 说明 |
| --- | ---: | ---: | ---: | --- |
| 默认 `polyphony=160` | 1063 | 32.0 s / 20 s（0.625x） | 94.4% | synth avg 7.92 ms > 5.33 ms period，持续算力不足 |
| `--polyphony 128` | 327（10 s） | 13.0 s / 10 s | 94.7% | 仍持续过载 |
| `--polyphony 96` | 2（10 s） | 10.2 s / 10 s | 92.7% | 接近预算，偶发 XRUN |
| `--polyphony 64` | **0**（10 s 及完整 63.7 s） | 63.712 s / 63.701 s | 63.7% | 单核稳定配置 |
| `--period-size 512 --polyphony 160` | 253（10 s） | 15.6 s / 10 s | 94.4% | 加大缓冲不能解决平均算力不足 |

因此本板默认 `polyphony=64`；轻负载 MIDI 可显式 `--polyphony 96/128` 提高声部数。

### 5.2 完整 `1812_Overture.mid`：RT 与旧非 RT 内核

同一应用、同一声卡、默认 `polyphony=64`、完整 1812 播放结果：

| 指标 | RT `5.10.160-rt89` | 旧非 RT `5.10.160` |
| --- | ---: | ---: |
| 音频/实际耗时 | 63.701 / 63.712 s（1.000x） | 63.701 / 63.714 s（1.000x） |
| XRUN | 0 | 0 |
| CPU | 63.7% | 60.5% |
| peak | 10124/32767 | 10124/32767 |
| synth avg / p99 / max | 3.323 / 5.483 / 17.021 ms | 3.159 / 5.198 / 19.634 ms |
| write p99 / max | 5.016 / 5.046 ms | 5.033 / 5.073 ms |
| period_gap p99 / max | 5.536 / 17.060 ms | 5.458 / 19.673 ms |

说明：

- 在无其他干扰、单核 64 复音条件下，两个内核都能做到 0 XRUN；
- RT 内核因 RT 机制/`PREEMPT_RT` 额外开销，CPU 约高 3 个百分点，但仍低于
  缓冲周期预算；旧内核的 max synth/gap 尖峰更高（19.6~19.7 ms）；
- SoundFont 冷加载约 2.9~5.8 s，页缓存热加载约 1.0 s。

### 5.3 外部 CPU 负载下的 RT 效果

1 ms 周期、`SCHED_FIFO 80`、5000 次 `clock_nanosleep` 唤醒抖动：

| 内核 / 场景 | min | avg | max | >100 us | >500 us |
| --- | ---: | ---: | ---: | ---: | ---: |
| RT 空载 | 4 us | 5 us | 44 us | 0 | 0 |
| RT + 2 个普通优先级 CPU 忙循环 | 5 us | 7 us | 39 us | 0 | 0 |
| 旧非 RT 空载 | 2 us | 6 us | 1387 us | 12 | 1 |
| 旧非 RT + 2 个普通优先级 CPU 忙循环 | 4 us | 6 us | 848 us | 11 | 1 |

同步在 2 个 CPU 忙循环下播放 `1812_Overture.mid` 前 15 s：

| 指标 | RT | 旧非 RT |
| --- | ---: | ---: |
| XRUN | 0 | 0 |
| CPU | 68.1% | 65.4% |
| synth avg / p99 / max | 3.540 / 5.694 / 20.822 ms | 3.422 / 5.503 / 15.558 ms |
| period_gap max | 20.863 ms | 15.597 ms |

合成器自身的 RT 线程在两种内核上都还能维持 0 XRUN，但 RT 内核的调度唤醒
抖动显著更低；应用运行期间 `dmesg` 未出现 RT 相关 `BUG`/`WARNING`/
`scheduling while atomic`/`rtmutex` 报告。

## 6. 其他改动与限制

- 修复 `project/scripts/debug/update-kernel.sh` 使用 `--image` 时
  `BOARD_ID` 未初始化的 bug，并避免 `--reboot` 后清理远程临时文件导致
  SSH 挂起；
- `/oem/usr/ko/` 中内核模块仍是旧内核构建的，尚未要求合成器使用；后续要验证
  ISP/NPU 等模块时按 [PREEMPT_RT 实时内核](preempt-rt.md) 重建并只更新 `/oem`；
- 当前只测试了内置 `rvacodec` 播放与文件 playback / `aplaymidi` 实时 sequencer
  输入，未接外部 I2S DAC/USB 声卡，也未做实时 MIDI 长时间压力测试。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
