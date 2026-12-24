# fluidsynth_rt —— 用户态 FluidSynth + CPU3 实时音频示例

> 说明：本文是 RPi2 原始工程说明，保留用于算法/参数/设计参考；当前 Luckfox RV1106 移植构建与运行方式见同目录 `README.md` 和 `docs/topics/fluidsynth-rt.md`。


本工程是实时音频应用的第一步：**不使用 Buildroot 的 `fluidsynth` 软件包**，
而是把 FluidSynth 2.4.8 源码 vendored 到 `third_party/fluidsynth/`，以静态库方式
链接进自己的用户态 app，并由 app 自己控制 ALSA PCM、MIDI sequencer、CPU 亲和性、
`SCHED_FIFO` 和 `mlockall`。后续可以在此 app 内继续做深度优化（自定义音频循环、
缓冲/调度、合成参数、按需裁剪 FluidSynth 等）。

## 1. 硬件/系统前提

- Raspberry Pi 2B v1.1（ARMv7，1GB RAM）
- I2S PCM5102A：声卡 `sndrpihifiberry`（`dtoverlay=hifiberry-dac`）
- 实时内核（2026-12-22 起默认）：Raspberry Pi 下游 `6.18.70-rt10-v7`（`rpi-6.18.y` @ `ca2c39bc` + `board/raspberrypi2/patches/linux/0002-rt-6.18.63-rt10-arm32.patch`，`PREEMPT_RT` + `HZ=1000`），当前 cmdline：
  `isolcpus=domain,managed_irq,3 irqaffinity=0-2 rcu_nocbs=3 net.ifnames=0 dwc_otg.fiq_enable=0 dwc_otg.fiq_fsm_enable=0`
  （仅隔离 CPU3 给音频主线程；CPU2 已释放回普通调度/中断；`/sys/devices/system/cpu/isolated=3`；最后两个 FIQ 参数是 PREEMPT_RT 下规避 Pi `dwc_otg` USB FIQ 硬锁的必需参数，见 `notes/01-启动与内核/03-实时性测试记录.md` §6.5）
- CPU governor：`performance`
- CPU3 共享外设中断隔离：内核补丁
  `board/raspberrypi2/patches/linux/0001-irqchip-bcm2836-skip-isolated-cpus-for-gpu-irq.patch`
  让 BCM2836 的共享 GPU IRQ 轮转跳过 `cpu_is_isolated()` 的 CPU；CPU3 上只剩
  `arch_timer` 和 IPI 等不可迁移的每 CPU 中断。
- rootfs 需要：
  - `libglib2`（FluidSynth 2.x 的硬依赖；`configs/rpi2_audio_defconfig` 已加入
    `BR2_PACKAGE_LIBGLIB2=y`，并明确 `# BR2_PACKAGE_FLUIDSYNTH is not set`）
  - `alsa-lib`
- 运行需要 root 权限（CAP_SYS_NICE / CAP_IPC_LOCK）用于 `SCHED_FIFO` 与 `mlockall`

## 2. SoundFont

默认路径：

```text
/data/soundfonts/SGM-v2.01-NicePianosGuitarsBass-V1.2.sf2
```

该 SF2（约 310MB）不进入 Git/rootfs，按需拷贝到板端 `/data`：

```bash
ssh -i ~/.ssh/id_ed25519_rpi2 root@192.168.10.20 \
  'mkdir -p /data/soundfonts'
rsync -a --chown=0:0 -e "ssh -i ~/.ssh/id_ed25519_rpi2" \
  '/home/yuan/下载/SGM-v2.01-NicePianosGuitarsBass-V1.2.sf2' \
  root@192.168.10.20:/data/soundfonts/
```

可用 `--sf2 PATH` 指定其他 SF2。SoundFont 在进入实时循环前一次性加载（约 2.8~3 秒）；
默认 `synth.dynamic-sample-loading=0`，全部 sample 常驻内存，避免播放过程中按需读盘。

## 3. 构建

```bash
cd /home/yuan/rpi2-audio/app/fluidsynth_rt
./scripts/build.sh
```

构建脚本调用 `make`：

1. 用 `output/host/share/buildroot/toolchainfile.cmake` 和 sysroot pkg-config 交叉编译
   vendored FluidSynth（`BUILD_SHARED_LIBS=OFF`、`enable-floats=ON`、`-O3` +
   `-funsafe-math-optimizations -fno-math-errno -fno-signed-zeros -fno-trapping-math
   -fopenmp-simd` 以启用 float/NEON 向量化；关闭 ALSA/OSS/Pulse/PipeWire/JACK/
   SDL/PortAudio/DBus/readline/libsndfile/libinstpatch/network/systemd/OpenMP，
   只生成 `build/fluidsynth/src/libfluidsynth.a`）；
2. 用 `arm-linux-g++` 编译 `src/main.cpp`，静态链接 `libfluidsynth.a`，动态链接
   `libasound`、`libglib-2.0`、`libgthread-2.0`；
3. `make check` 检查目标为 ARMv7 ELF、链接 ALSA/GLib 且没有动态 `libfluidsynth`。

产物：`build/fluidsynth_rt`（约 741KB）。

## 4. 部署与运行

```bash
./scripts/deploy.sh    # rsync 到 /data/app-demo/fluidsynth_rt

# 播放 MIDI 文件 5 秒并打印实时统计（默认 I2S PCM5102A）
./scripts/run.sh --seconds 5 --midi-file /data/midi/12_Days_Of_Christmas.mid

# 改用板载 3.5mm 耳机孔试听（等价于 --device hw:CARD=Headphones,DEV=0）
./scripts/run.sh --headphones --midi-file /data/midi/12_Days_Of_Christmas.mid

# 不指定 --seconds，MIDI 文件结束后等 voice 释放再自动退出
./scripts/run.sh --midi-file /data/midi/12_Days_Of_Christmas.mid

# 实时 MIDI 输入（ALSA sequencer）
./scripts/run.sh --seconds 0
# 日志会打印：
#   [fluid_rt] ALSA sequencer input port=128:0 (fluidsynth_rt)
# 另开 SSH 播放到该端口：
#   aplaymidi -p 128:0 /data/midi/12_Days_Of_Christmas.mid
# 外部 USB MIDI 键盘/控制器可用：
#   aconnect <MIDI_CLIENT>:<PORT> 128:0
```

命令行选项（`--help`）：

| 选项 | 默认 | 说明 |
|---|---|---|
| `--sf2 PATH` | `/data/soundfonts/SGM-v2.01-NicePianosGuitarsBass-V1.2.sf2` | SoundFont 路径 |
| `--device PCM` | `hw:CARD=sndrpihifiberry,DEV=0` | ALSA 播放设备 |
| `--headphones` | 关闭 | 快捷切换到板载耳机孔 `hw:CARD=Headphones,DEV=0` |
| `--rate HZ` | `48000` | 采样率 |
| `--period-size N` | `256` | 每 period 帧数（48kHz 下 5.333ms；硬件最小实际 64；低延迟可显式设 128/64） |
| `--periods N` | `2` | buffer 内 period 数；默认双缓冲 `256×2 = 512 frames = 10.667ms` |
| `--cpu N` | `3` | 主渲染线程绑定 CPU |
| `--priority N` | `80` | `SCHED_FIFO` 优先级（0 关闭 RT） |
| `--polyphony N` | `160` | FluidSynth 最大复音数；当前默认 160（128/192 折中，camera+GPU 并发完整 1812 实测 6/6 次 0 XRUN），密集曲目可按需调低/调高（会丢弃超出声部） |
| `--synth-cores N` | `1` | FluidSynth `synth.cpu-cores`；默认 `1` = CPU3 单线程渲染；`2` 可启用主线程(CPU3)+1 个 mixer worker(CPU2) |
| `--worker-cpu N` | `2` | `synth-cores>1` 时把 mixer worker 绑定到 CPU N（默认 2；CPU2 已不再隔离，可选启用） |
| `--gain G` | `0.2` | FluidSynth `synth.gain` |
| `--eq` / `--no-eq` | 开启 | 母带参数 EQ，最多 12 段动态频点；默认启用第 1–3 段（低架/中峰/高架），所有活动段增益为 0dB 时自动 bypass（bit-exact） |
| `--eq-low-db G` / `--eq-mid-db G` / `--eq-high-db G` | `0` | 兼容别名：第 1 段低架（默认 120Hz）/第 2 段中频峰值（1kHz,Q=1）/第 3 段高架（8kHz）增益 dB，范围 ±24 |
| `--eq-low-freq HZ` / `--eq-mid-freq HZ` / `--eq-high-freq HZ` / `--eq-mid-q Q` | `120/1000/8000/1.0` | 兼容别名：第 1–3 段频点/Q 参数 |
| `--eq-band SLOT:TYPE:FREQ:GAIN:Q` | 无 | 动态增加/覆盖一段 EQ，最多 12 段；`SLOT=1..12`，`TYPE=p`(peaking)/`ls`(low-shelf)/`hs`(high-shelf)，如 `--eq-band 4:p:250:3:1.4`；可重复 |
| `--comp` / `--no-comp` | 关闭 | 母带立体声联动压缩器 |
| `--comp-threshold-db D` | `-6` | 压缩器阈值 dBFS（-60..0） |
| `--comp-ratio R` | `2` | 压缩比（>=1） |
| `--comp-attack-ms MS` / `--comp-release-ms MS` | `10/150` | 包络 attack/release 时间 |
| `--comp-knee-db DB` / `--comp-makeup-db DB` | `6/0` | soft-knee 宽度与补偿增益 dB |
| `--master-vol-db DB` | `0` | FluidSynth master gain 相对 `--gain` 的 dB 偏移（-60..+6；通过 `fluid_synth_set_gain()` 实时设置，运行时变化带约 20ms 平滑） |
| `--seconds S` | `0` | 运行秒数；0 表示直到 Ctrl-C 或 MIDI 文件结束 |
| `--midi-file FILE` | 无 | 播放 SMF（BGM/MIDI 文件） |
| `--no-seq` | 关闭 | 不打开 ALSA sequencer 输入端口 |
| `--seq-name NAME` | `fluidsynth_rt` | sequencer client 名称 |
| `--no-reverb` / `--no-chorus` | 开启 | 关闭 FluidSynth 效果器 |
| `--profile` | 关闭 | 退出时打印逐 period 的 synth/write/gap 分布、最慢周期与 XRUN 周期详情 |
| `--nrpn-log` | 关闭 | 调试用：打印通过 NRPN 更新母带 FX 参数的目标值（实时路径中会 `printf`，性能测试时保持关闭） |
| `--virtual-in DEV` | 关闭 | 通过 ALSA loopback 暴露虚拟输入：把最终输出桥接到 `DEV`（如 `hw:Loopback,0,0`），外部从 `hw:Loopback,1,0` 录音 |
| `--virtual-in-cpu N` | `2` | 虚拟输入 bridge 线程绑定的 CPU；普通线程，不要放在音频 CPU3 |

## 5. 实时/低延迟设计

- **渲染线程与 CPU 分工**：默认 `synth.cpu-cores=1`、`polyphony=160`、`period_size=256`、
  `periods=2`：单线程 `fluid-rt` 绑定隔离 CPU3（`SCHED_FIFO 80`），负责 MIDI
  事件/voice 管理/参数更新并写出 ALSA PCM；CPU2 不再隔离，已释放回系统普通任务/
  中断使用。母带 FX 的 NRPN 也在同一渲染线程的 MIDI 事件路径中解析（见 §10.1），
  每个 period 合并重算一次，不引入额外线程或锁。`256×2`（period 5.333ms、buffer 10.667ms）给 note-on/voice-steal 突发
  留出抖动余量；160 复音是 128/192 的折中：既比 128 保留更多声部，又在 camera+GPU
  并发完整 1812 下比 192（10 次中 1 次单 XRUN）稳（6/6 次 0 XRUN）。如需更低延迟/
  更低 CPU 可显式 `--period-size 128 --polyphony 128`；需要更多声部可显式 192。
  需要双核 worker 时可显式 `--synth-cores 2 --worker-cpu 2`。不使用 FluidSynth
  自带 audio/MIDI 驱动线程。
- **Synth 稳态热路径优化**：FluidSynth 内部浮点类型设为 `float`（原默认 `double`），
  `fluid_rvoice_buffers_mix` 等混音循环在 `-O3` + `-funsafe-math-optimizations`
  下生成 NEON 向量指令；`fluid_real_t` 缓冲/系数表带宽减半。实测 RT 循环 synth
  平均 CPU 从 0.78ms/64-frame 降到 0.35ms（-55%）；配合 4 阶插值 NEON 展开、混音
  常幅值快路径和 IIR TDF2 稳态路径，完整曲目 I2S `64×2` XRUN 从 540 降到 1。
  注意 `-funsafe-math-optimizations` 允许浮点重结合/FMA，输出与严格 IEEE 构建存在
  极微小数值差异（实测峰值 `11295/32767` vs `11294/32767`）。
- **note-on 和弦突发/voice-steal 优化（vendored FluidSynth 本地补丁）**：
  1812 这类密集曲目在早期 2.667ms period 下，主线程的 10ms 级尖峰来自和弦同时 note-on
  （当前默认 256 frames = 5.333ms period）：
  单个事件 150~250µs，几十个叠加即超预算；事件队列还会把大量参数事件的 dispatch
  推迟到下一 period 形成第二个尖峰。针对性优化：
  - 消除每声部/每事件的 256-voice 线性扫描：`rvoice->owner` O(1) finished 回收、
    空闲 voice 栈、chan/key 双向链表（同音 note-on 判断与 note-off 扫描）、按 tick
    的 voice-steal 极小堆候选缓存（并核对 voice id 防止复用后误杀）；
  - SF2 加载期按 `voice_zone` 预合并 generator/modulator 模板（`fluid_gen_t`/
    `fluid_mod_t` 字段也改为 `fluid_real_t`，修复 `enable-floats` 未覆盖处）；
  - 新建 voice 在渲染线程内直接写 rvoice 参数（`direct_update`，外部线程仍走事件队列）；
    runtime 参数初始化走直线快路径；默认调制器直接拷贝，避免重复构造/查找；
  - Cortex-A7 VFPv4/NEON 没有 exp/pow 硬件指令，`powf(2,x)` 被编译器降为软件
    `exp2(double)`；`fluid_tc2sec` 改为 IEEE-754 指数位构造 + 129 项
    `2^(i/128)` 线性插值表（最大相对误差 3.5e-6），filter Q 的 `10^(dB/20)` 同法替换。
  这些改动把 1812 完整播放从方案 A 的 137 XRUN 降到 **0 XRUN**，并保留全部 FX 与
  低延迟双缓冲；详见 `notes/02-构建与配置/07-gprof交叉性能分析与实时音频排查教学.md`。
- **MIDI 文件 clock**：设置 `player.timing-source=sample`；FluidSynth 的 player
  sample timer 在 `fluid_synth_write_s16()` 渲染内部 block 时推进，不再创建独立 timer 线程。
- **MIDI 实时输入**：app 自己打开 ALSA sequencer 输入端口，在每个音频 period 前
  非阻塞 `snd_seq_event_input()` 抽取事件并调用 FluidSynth API（Note/CC/Program/Pitch
  bend/Channel/Poly pressure/SysEx）。
  - 输入池显式设为内核上限 **2000 cells**（内核默认仅 200）。`aplaymidi` 会把 SMF
    事件预排进队列；对 `1812_Overture.mid`，第一个 10ms 就有 245 个事件（41 个
    Program Change + 164 个 CC + 40 个 Note On）。默认 200-cell FIFO 在
    `--rate 44100 --headphones`（实际 period≈10ms）下会溢出，内核随后清空整个 FIFO
    并返回 `-ENOSPC`：开头 Program Change/CC 全部丢失，所有通道停在默认
    Grand Piano，128 复音下还会大量打印 `Failed to allocate a synthesis process`。
    现池大小足够吸收 burst，并在 `drain_seq_events()` 单独捕获 `-ENOSPC` 计入
    `seq_overflows`（正常应为 0），不会被当成 `-EAGAIN` 静默丢弃。
- **ALSA 直写 hw 设备**：`SND_PCM_ACCESS_RW_INTERLEAVED`，`S16_LE`，2 声道，48kHz；
  不走 `dmix`/`plughw` 软件转换；`start_threshold=buffer_size`（首次启动以及
  XRUN 后 `snd_pcm_prepare` 恢复时都先填满整个 buffer 再启动，避免小 period
  下恢复后只排队 1 个 period 就启动而连续再次欠载）。
  - Pi 2B `sndrpihifiberry` 硬件参数：`PERIOD_SIZE [32..65536]`，`PERIOD_BYTES` 最小
    **256 bytes**。S16_LE 立体声每帧 4 bytes，因此最小实际 period 为 **64 frames =
    1.333ms @48kHz**（请求 32 会被硬件约束到 64）；默认用 256 frames 双缓冲，给
    192 复音 note-on/voice-steal 突发留出更稳的抖动余量。
  - 默认 `period_size=256`、`periods=2`（双缓冲）→ ALSA buffer **512 frames = 10.667ms**
    （period 5.333ms）；需要更低延迟可显式用 `--period-size 128 --periods 2`
    （period 2.667ms / buffer 5.333ms）或极限 `--period-size 64 --periods 2`
    （period 1.333ms / buffer 2.667ms）。
  - **阻塞 `snd_pcm_writei` 的响应**：线程写满一个 period 后若 buffer 无空间，会睡眠
    在 PCM waitqueue，由 DMA period elapsed 中断（I2S 在 CPU1/2 处理）唤醒，因此
    `--profile` 的 `write_ms` 包含有意的缓冲节拍等待，不是慢 I/O。160 复音并发实测
    `write_ms` avg≈1.85ms、p99≈5.0ms、max≈5.28ms（不超过一个 period 5.333ms），
    而 XRUN 周期 `write_ms` 仅 0.13~0.33ms，说明 XRUN 来自 synth 计算尖峰而非
    `writei`/唤醒延迟。唤醒延迟仍受内核调度影响：本项目用 isolated CPU3 +
    `SCHED_FIFO 80` + 外设 IRQ 只落 CPU0-2 来压低唤醒后调度延迟；若取消隔离/RT
    优先级或让 IRQ 压到 CPU3，阻塞写唤醒会变差。耳机孔的 bcm2835 驱动
    `write_ms` 有时拉长到 ~19ms 是驱动/VCHIQ 问题（见 6.1）。
- **板载耳机孔**：`hw:CARD=Headphones,DEV=0`（bcm2835 PWM 音频，`dtparam=audio=on`
  已在 `config.txt` 开启）无需重编内核/rootfs，现有程序用 `--headphones` 或
  `--device hw:CARD=Headphones,DEV=0` 即可输出；受 bcm2835 驱动约束，ALSA 实际返回
  `period_size=480`、`periods=2`、`buffer=960`（48kHz 下 period 10ms / buffer 20ms，
  与 I2S 默认 256×2 同为双缓冲；耳机孔受驱动最小 period 10ms 限制），
  实测 MIDI 播放 `xruns=0`、`peak>0`。它和 I2S PCM5102A 是不同声卡，可以同时存在，
  播放时二者互不占用。
- **CPU3 实时线程**：
  - `sched_setaffinity` 绑定 CPU3；
  - `SCHED_FIFO` 优先级 80（可 `--priority 0` 关闭对照）；
  - `mlockall(MCL_CURRENT | MCL_FUTURE)` + `RLIMIT_MEMLOCK=infinity`，锁住程序/SF2
    sample/音频缓冲，避免实时循环 major/minor page fault；
  - 循环内不做 `printf`、`malloc/free`、文件 I/O 或阻塞等待。
- **统计输出**：结束时报告 `xruns`、`synth_errors`、`seq_events`、`seq_overflows`、
  `peak`、CPU 占比、实际周期/缓冲延迟、scheduler/affinity。`seq_overflows` 应保持
  0；非 0 表示 ALSA seq 输入 FIFO 曾溢出丢事件。

## 6. 实测结果（2026-12-19 起，板端 Pi 2B）

测试环境（2026-12-19 早期基线）：`sndrpihifiberry` 48kHz S16_LE、CPU3 隔离、governor performance、内核
`6.12.61-v7 #4 SMP PREEMPT`、SoundFont 为 SGM 310MB（加载约 2.85s）。当前默认 6.18.70-rt10（PREEMPT_RT）回归结果见 §6.5。

```text
[fluid_rt] ALSA hw: rate=48000 period_size=64 periods=2 buffer=128 frames
           (period=1.333 ms, buffer=2.667 ms)
[fluid_rt] loaded SoundFont id=1 in 2.85 s
[fluid_rt] affinity: 3
[fluid_rt] scheduler=SCHED_FIFO priority=80 (requested cpu=3)
[fluid_rt] mlockall(MCL_CURRENT|MCL_FUTURE) ok
[fluid_rt] done: frames=240000 (audio=5.000 s, wall=4.999 s, realtime=1.000x)
[fluid_rt] stats: xruns=0 synth_errors=0 seq_events=0 seq_overflows=0 peak=5891/32767
           cpu=22.1% (cpu=1.107s / wall=4.999s)
[fluid_rt] configured latency: buffer=2.667 ms (period=1.333 ms, period_size=64, periods=2)
```

- 请求 `--period-size 32` 时 ALSA 实际仍返回 `period_size=64`（受 `PERIOD_BYTES>=256`
  约束）；`period=32/periods=2`、`32/3` 和 `64/3` 的 3 秒播放测试均 `xruns=0`。
- 实时 sequencer 验证：app 运行中另开 `aplaymidi -p 128:0 /data/midi/12_Days_Of_Christmas.mid`，
  `seq_events=43`、`seq_overflows=0`、`xruns=0`，`peak > 0` 证明有实际音频输出。
- `--no-reverb --no-chorus` 对照：5 秒 `12_Days_Of_Christmas.mid` CPU 约 15.9%（效果器默认
  开启时约 16~22%，依赖 MIDI 音色/音符密度），XRUN 均为 0；关闭效果器不增加延迟，但可
  降低 CPU 占用。

### 6.1 耳机孔路径的 XRUN profile 结论（2026-12-19）

`--headphones --profile` 完整播放 `butter fly ver2.mid` 两次（均保留 reverb+chorus）：

| 指标 | 第 1 次 | 第 2 次 |
|---|---:|---:|
| XRUN | 0 | 9 |
| synth avg / p95 / p99 | 4.68 / 7.70 / 8.70 ms | 4.69 / 7.73 / 8.74 ms |
| synth_cpu 与 synth_wall | 基本相等（无抢占） | 基本相等（无抢占） |
| synth 非启动首周期 max | 11.29 ms | 11.25 ms |
| write p99 / max | 9.26 / 17.18 ms* | 9.28 / 18.16 ms* |
| period_gap p99 / max | 10.52 / 20.82 ms* | 10.52 / 21.24 ms* |

\* max 中包含启动阶段等待；第 2 次 XRUN 时的关键样本：XRUN 周期 `synth_ms` 为
6.6~9.8ms（全部 < 10ms），而 `write_ms` 出现 `11.1~12.5ms` 峰值，并伴随单次循环
`gap_ms` 达 `19.6~21.2ms > 20ms buffer`。同一负载第 1 次 0 XRUN、第 2 次 9 XRUN，
且 28 个 `synth_ms > 10ms` 的周期均未落在 XRUN 周期上。

结论：当前 XRUN 的直接触发在 **bcm2835 Headphones 间接驱动 / VideoCore VCHIQ 完成回调
偶发晚约 10ms（或合并两个 period 回调）**；`snd_pcm_writei` 阻塞等待被拉长到 ~12ms，
使一次循环超过 20ms ALSA buffer（`periods=2`），驱动 `bcm2835_playback_fifo` 以
`bytes >= buffer_size` 报 XRUN。Synth 侧平均 4.7ms、偶发 11ms 不是直接原因，但会吃掉
余量；后续可用 `--periods 3/4` 增大耳机孔 buffer 验证，同时把 FluidSynth 改为 float
样本/ARM NEON 降低计算峰值。

### 6.2 I2S PCM5102A 对比测试（保留全部 FX，`--profile`）

同一 MIDI 完整播放（约 257.6s）在 I2S `sndrpihifiberry` 上：

| 配置 | buffer | XRUN | 实时倍率 | synth avg / p99 / max* | write p99 / max |
|---|---:|---:|---:|---|---|
| 静音 10s，`64×2` | 2.667ms | 0 | 1.000x | 0.10 / 0.12 / 0.24ms | 1.238 / 1.318ms |
| 完整曲目，`64×2` | 2.667ms | 540 | 0.998x | 0.76 / 1.42 / 3.21ms | 1.221 / 1.273ms |
| 完整曲目，`64×8` | 10.667ms | 21 | 0.999x | 0.74 / 1.40 / 3.22ms | 1.222 / 1.563ms |
| 完整曲目，`64×2`（float+NEON+unroll+TDF） | 2.667ms | **1** | 1.000x | 0.35 / 0.64 / 2.44ms | 1.228 / 1.322ms |
| **完整曲目，`128×2`（2026-12-20 默认，float+NEON+unroll+TDF）** | **5.333ms** | **0** | 1.000x | 0.64 / 1.17 / 3.17ms | 2.508 / 2.647ms |

\* 不包含启动第一个周期（约 19ms）。

**2026-12-20 回归（完整 `butter fly ver2.mid` 257.66s，当时默认 `128×2`、FX 全开、
`--synth-cores 2 --worker-cpu 2`、CPU2/3 均隔离）**：
`xruns=0`、`realtime=1.000x`、CPU 28.4%（双核合计，cpu=73.293s/wall=257.675s）、
`peak=11295/32767`；`synth_wall avg=0.452ms, p99=0.727ms`，除启动首周期 21.712ms 外
最慢周期 1.643ms（voices=38@80.000s，无 XRUN）。相比旧版 `128×2` 的 synth avg 0.64ms/
p99 1.17ms/最慢 3.17ms 有进一步余量；`--synth-cores 1` 仍可用于单线程对照。

- I2S 的 `write_ms` 很小且稳定（p99≈1.22ms、max≈1.27~1.56ms），没有 Headphones 那样
  偶发 12ms 的写入阻塞，说明 **I2S 驱动/DMA 流本身是及时的**；
- 64-frame period 时间预算只有 1.333ms，但密集段（约 70~85 voices）单个 block 计算
  达 1.4~3.2ms，本地计算需求超过 100% 单核 → 任何浅 buffer 最终都会耗尽；buffer 从
  2.667ms 加到 10.667ms 只把 XRUN 从 540 降到 21，属于计算侧瓶颈；
- 修复前 `64×2` 在首次欠载后会进入连续 XRUN 风暴（62739 次，倍率 1.056x），根因是
  XRUN 后 `start_threshold=period_size` 只预填 1 个 period 就重启；改为
  `start_threshold=buffer_size` 后恢复正常（倍率 0.998x）；
- Synth 侧继续优化（`third_party/fluidsynth` 本地补丁 + float/NEON/-O3 构建）后，
  完整曲目 I2S `64×2` 从 540 XRUN 降到 **1 XRUN**：CPU 29.8%，synth avg 0.347ms、
  p99 0.636ms、非启动 max 2.44ms；唯一剩余 XRUN 在 80.0s 和弦处（17 个同时
  note-on，voices 38→62；该周期含 note-on 处理尖峰，非稳态插值/滤波循环）。
- 2026-12-20 当时默认改为 **`128×2` 双缓冲**（period 2.667ms、buffer 5.333ms），仍只保留 2 个
  period、不靠多 period 堆缓冲；完整曲目 **`xruns=0`**、CPU 26.1%、realtime 1.000x，
  synth avg 0.64ms/period、p99 1.17ms、最慢和弦周期 3.17ms，2 个 period 的 5.333ms
  buffer 可完全吸收。

### 6.3 重负载曲目 `1812_Overture.mid`（41 tracks，历史 `128×2` 基线，FX 全开）

| 配置 | XRUN | 实时倍率 | CPU | synth avg | 说明 |
|---|---:|---:|---:|---:|---|
| 旧版单核 polyphony=256 | 2675 | 0.885x | 87.1%（按音频时间≈98%） | 2.58ms/2.667ms period | voices 长期 240~256，持续超过单核实时预算 |
| 旧版单核 `--polyphony 128` | 124 | 0.994x | 58.7% | 1.52ms/2.667ms period | CPU 大幅下降，但音符突发/voice-steal 仍偶发 XRUN，且会截断声部 |
| **稳态 DSP 优化后单核 `--polyphony 128`** | **0** | **1.000x** | **46.6%（单核）** | **1.18ms/2.667ms period** | p95=1.38ms、p99=1.77ms、非启动最慢 3.86ms（voices=123）；`peak=11144` |
| **稳态 DSP 优化后单核 `--polyphony 192`** | **0** | **1.000x** | **63.5%（单核）** | **1.63ms/2.667ms period** | p95=1.99ms、p99=2.42ms、非启动最慢 4.69ms（voices=179）；`peak=11138`，与 256 复音峰值一致 |
| **稳态 DSP 优化后单核 `--polyphony 256`** | 40 | 0.998x | 77.4% | 2.01ms/2.667ms period | 28~48s 密集段 238~242 voices 稳达 ~3.1ms > 2.667ms period；p99=3.12ms；建议单核用 128/192，或默认双核 worker |

- 该 MIDI 192 个活动音符最多只有 51 个同时按键，但 SF2 多层/立体声/长释放叠加后 FluidSynth 声部达到 **256 上限**；41 tracks、大量声部同时渲染使平均 synth 达到 2.58ms/period，已基本吃满 CPU3 单核。
- 这是**持续算力不足**（平均需求接近/超过 2.667ms period），不是单纯缓冲不足，也不是 sequencer/驱动问题；加 buffer 无法消除持续过载。
- 后续若必须实时完整渲染 256 voices：需继续压缩 note-on/voice-steal 与稳态每声部成本，或评估多核渲染 worker（CPU0~2）配合 CPU3 输出线程。
- **方案 A 实测（历史配置：CPU2 隔离 + `--synth-cores 2 --worker-cpu 2`）**：
  cmdline 改为 `isolcpus=domain,managed_irq,2,3 irqaffinity=0-1 rcu_nocbs=2,3`，
  `/sys/devices/system/cpu/isolated=2-3`；主线程 `fluid-rt` FIFO80 绑定 CPU3，
  FluidSynth worker `mixer0` FIFO70 绑定 CPU2。完整 1812 播放：
  **`xruns=2675 → 137`**，`realtime 0.885x → 0.990x`，synth avg `2.58ms → 1.47ms`，
  进程总 CPU 时间 `65.5s → 68.5s`（双核总时间仅增加约 4.5%，核间同步开销很小）。
  但 main synth p99 仍 `2.95ms`、尖端 spike 仍达 `10~12ms`（和弦 note-on/voice-steal
  在 main 线程），每次 spike 超过 5.333ms buffer → 仍剩 137 次 XRUN；下一步需
  优化 note-on/voice-steal 或进一步增大 buffer。
- **note-on 突发优化后的实测（2026-12-20，历史配置：CPU2/3 隔离，`--synth-cores 2`，
  128×2，FX 全开）**：完整 `1812_Overture.mid`（66.499s，24937 periods）
  **`xruns=0`**、`realtime=1.000x`、`peak=11138/32767`（与优化前一致）、
  进程总 CPU=102.9%（双核合计，主线程 synth CPU 平均 1.438ms / 2.667ms period）、
  `synth_wall avg=1.448ms, p95=1.855ms, p99=2.135ms`；除启动首周期 10.982ms 外，
  最慢和弦周期为 47.443s 的 **4.373ms**（voices=241，非 XRUN；46.048s 为 4.369ms），
  全部落在 5.333ms buffer 内；`write_ms p99=2.507ms`，`period_gap p99=2.707ms`
  （只统计非启动周期）。优化过程：方案 A 基线 `137 XRUN`、spike 10~12ms；先做
  O(1) 扫描/索引/事件直写/float gen+mod，降到 `3 XRUN`、最慢 5.318ms；再加
  voice_zone 模板化与直线型 runtime 参数初始化，归零到 `0 XRUN`、最慢 4.373ms
  （多次运行 max 在 4.3~4.5ms 间小幅波动）。

- **2026-12-20 稳态 DSP 优化（插值/IIR/混音/rvoice）**：
  - 4th-order 插值改为生成 `interp_coeff_q15[256][4]` 查表并走 NEON `vmull.s16` 定点点积
    （保持 4 点 sinc 插值语义；相对误差 ~3.5e-5），同时简化相位/样本地址运算；
  - 因果/谐振 IIR 的稳态系数转换缓存、sustain 幅度缓存、amp 目标精确吸附
    （消除释放/衰减后浮点残差导致永远走 ramp 分支）、乘法替代 `/64`、
    `__builtin_fmaf` 重排，以及单核混音路径中 2 个稳态声部交错执行的
    `fluid_iir_filter_apply2`（隐藏 Cortex-A7 VFP 延迟，并把常量增益单独提快路径）；
  - mixer 将 4 个常幅度声部收集到 `local_buf` 批量渲染，再以“两目标缓冲 + 4 个独立
    NEON 累加链”混合；把内部 channel stride 从 8192 frames 收到 128 frames
    （`FLUID_MIXER_MAX_BUFFERS_DEFAULT=2`，API 仍按块循环输出），让 4 个内部目标缓冲
    活跃区集中在 L1；
  - rvoice 写入跳过无路由的 modEnvelope/LFO 计算、缓存 phase_incr、ADSR sustain
    快速返回、缓存 attenuation/min_attenuation 的 `cb2amp` 等。
  - 回归：默认双核完整 `1812_Overture.mid` 仍为 **0 XRUN**（`realtime=1.000x`，
    `peak=11138`，主线程 synth avg=1.175ms、p99=1.819ms、CPU 82.7%，除启动首周期
    10.978ms 外最慢和声周期 3.891ms）；`butter fly ver2.mid` 双核 60s 回归
    **0 XRUN**（`realtime=1.000x`，`peak=11295`，synth avg=0.358ms、p99=0.651ms，
    CPU 21.7%）；单核 128 复音完整 1812 为 **0 XRUN / realtime=1.000x / 峰值 11144**；
    单核 192 复音完整 1812 也为 **0 XRUN / realtime=1.000x / 峰值 11138**（CPU 63.5%，
    avg=1.63ms、p99=2.42ms），峰值已与 256 一致，可作为单核 1812 的推荐折中；
    单核 256 在密集段仍受 242 voices × 约 12.8µs/period 稳态算力限制。

- **当前板端默认（2026-12-21 起，随后在 §6.4 将 polyphony 调整为 160）**：应用默认 `--period-size 256 --periods 2
  --synth-cores 1 --polyphony 160`，即 I2S 48kHz 下 period 5.333ms / buffer 10.667ms；
  母带 EQ 默认开启但 0dB bypass，压缩器默认关闭；共享 GPU IRQ 补丁已让 CPU3 外设中断归零，
  boot cmdline 仅隔离 CPU3：`isolcpus=domain,managed_irq,3 irqaffinity=0-2 rcu_nocbs=3 net.ifnames=0 dwc_otg.fiq_enable=0 dwc_otg.fiq_fsm_enable=0`，
  CPU2 已释放回普通调度和中断处理。默认参数完整播放 1812 的验证结果见下；
  仍可通过显式 `--synth-cores 2 --worker-cpu 2` 使用 CPU2 worker 做对照。
- **旧默认回归（2026-12-20，`128×2` / 单核 128 / FX bypass）**：完整 1812
  `xruns=0`、`realtime=0.999x`、`peak=11138`、synth avg=1.554ms / p99=2.294ms；
  `aplaymidi` 实时输入完整播放 `seq_events=12959`、`seq_overflows=0`、`xruns=0`、
  `peak=10812/32767`、CPU=45.4%。`128×2` 仍是可用低延迟档，只是 note-on 突发余量更小。

### 6.4 2026-12-21 默认 `256×2` / 160 复音与 camera+GPU 并发压力测试

- 默认值调整为 `period_size=256, periods=2`（I2S 48kHz：period 5.333ms / buffer
  10.667ms）和 `polyphony=160`；160 是 128 与 192 之间的折中档（正常曲目如
  `歌劇魅影.mid` 稳定，完整重负载 1812 + camera+GPU 并发 6/6 次 0 XRUN）。
- 并发压力：板端同时运行 `sdl2_imgui_demo --seconds 0 --demo camera`（打开
  `/dev/dri/card0`、`/dev/video*`，5 线程，affinity 均为 CPU0-2）。camera 单独运行时
  CPU3 约 0% 忙；实测 CPU 900MHz、温度 51.4°C 无降频；`/proc/interrupts` 中 CPU3 的
  `ARMCTRL-level` 共享外设中断（mailbox/VCHIQ/vc4/DMA/USB/unicam/I2C/MMC/UART）
  全程保持 **0**，中断均在 CPU1/CPU2 —— CPU3 调度隔离与 GPU IRQ 隔离补丁在
  camera+GPU 并发下仍然有效。
- 完整 `1812_Overture.mid`、单核 CPU3、FX bypass、camera+GPU 并发下各复音数实测：

| `polyphony`（`256×2`，48kHz） | 轮数 | XRUN | CPU | synth avg / p99 | peak | 说明 |
|---|---:|---:|---:|---|---:|---|
| 128 | 1 | **0** | 59.4% | 2.999ms / 5.347ms | 11144 | 最低 CPU/最保守，声部截断最多 |
| 144 | 1 | **0** | 63.0% | 3.189ms / 5.557ms | 11142 | 安全备选 |
| **160（新默认）** | **6**（1 筛选 + 5 连续） | **0**（6/6） | 68.2%（67.7~68.6%） | avg 3.46ms（3.437~3.493）/ p99 5.97~6.10ms | 11142 | **折中默认**；over5ms 1.6~1.8%、over8ms 6~12、over10ms 1（启动周期） |
| 176 | 1 | 0 | 73.2% | 3.737ms / 6.346ms | 11143 | 单次通过；over5ms 5.6%，余量已明显收窄 |
| 192 | 10（另首次单跑 21 XRUN） | 合计 **1**（9/10 次 0，1 次 1） | 78.1%（77.4~79.2%） | avg 4.015ms（3.966~4.078）/ p99 6.62~7.11ms | 11138 | 偶发单次 XRUN，不能保证严格 0 |

- 192 的 10 轮重复结果：`xruns = 0,0,1,0,0,0,0,0,0,0`，唯一 XRUN 在第 3 轮 47.440s
  （voices=177，synth=10.559ms，write 很快）。首次单跑 21 XRUN（40.28~42.99s 密集段）
  未能按常态复现，判断为当时相机/GPU 或系统瞬时负载加重（首次单跑期间还并行做板端
  诊断）；但 10 轮说明 192 平均 synth 已占 period 75%，长期在预算边缘。
- 160 的 6 轮都出现 `warnings=0`、`realtime=1.000x`、peak=11142；camera 每轮前后
  存活、测试结束仍存活，CPU3 共享 ARMCTRL IRQ 非零数为 0。相对 192，160 少了
  32 个声部上限、CPU 低约 10 个百分点、p99 低于约 0.8ms，同时比 128 多 32 个声部。
- XRUN 周期 synth=5.7~10.6ms > 5.333ms period，而 write_ms 仅 0.13~0.33ms，不是
  I2S/驱动阻塞。并发下 synth 相对静默基线慢约 20~25%，原因是 GPU/camera 与 CPU3
  争用共享 L2/SDRAM/系统总线带宽。
- 建议：默认用 160（camera+GPU 并发完整 1812 6/6 次 0 XRUN）；要求最低延迟/最低
  CPU 用 `--period-size 128 --polyphony 128`；需要最多声部且能接受偶发单次 XRUN
  用 `--polyphony 192`。若必须 192 且严格 0 XRUN，需要继续降低 DSP/声部开销或
  释放 CPU 余量（单纯加大 period 会等比例增加每 period 计算量，无法解决平均算力不足）。

### 6.5 2026-12-22 默认内核升级到 6.18.70-rt10（PREEMPT_RT）回归

- 正式 Buildroot 构建并更新板端后运行 `6.18.70-rt10-v7`（`PREEMPT_RT`），
  `/sys/kernel/realtime=1`，`/proc/cmdline` 含 `dwc_otg.fiq_enable=0 dwc_otg.fiq_fsm_enable=0`，
  `/proc/interrupts` 无 `FIQ:` 行。
- 完整 1812 + camera/GPU 并发（默认 160 复音、`256×2`、FX bypass）：
  `xruns=0`、`realtime=1.000x`、`peak=11142/32767`、CPU=67.7%，
  synth avg=3.468ms / p99=6.086ms、write p99=5.037ms / max=5.060ms；
  camera 2159 帧（约 29.99fps）、GUI 59.68fps；无 BUG/WARNING/sleeping-in-atomic，
  CPU3 共享 `ARMCTRL-level` 外设 IRQ 列全部为 0。
- CPU3 cyclictest 20s 三次：Max=50/35/38us（Min=11~12 / Avg=14~15us）；
  手工试验内核阶段曾测 Max=23~25us，存在运行波动。
- 详见 `notes/01-启动与内核/03-实时性测试记录.md` §6.3/§6.6 与
  `notes/02-构建与配置/02-配置修改编译与更新详细教学.md` §3.4。

## 7. 后续优化方向

1. **进一步降低 ALSA 缓冲**：当前受 S16_LE/2ch 的 256-byte 最小 period 限制为 64 帧；
   后续可尝试 S32_LE（64-bit frame = 256 bytes → 32 frames/period，buffer 64 frames =
   1.33ms）或更高采样率，但需转换 FluidSynth float 输出并实测 XRUN。
2. **减少 `mlockall` 锁定范围**：目前连 310MB SF2 sample 一起锁住；后续可只锁 code +
   audio buffer + 需要的 sample，或缩编 SF2。
3. **FluidSynth 裁剪/编译优化**：`--enable-floats`、ARM NEON/浮点编译选项、精确裁剪
   不需要的 synth/command/file-renderer 代码。
4. **MIDI 事件时间戳/队列**：当前在 period 边界应用 sequencer 事件（≤ period 抖动）；
   未来可按 ALSA 时间戳或高精度 timer 提前调度。
5. **多线程/多核**：当前显式单线程在 CPU3；如果后续 polyphony/效果器负载上升，可评估
   把非实时加载/重采样放到其它核，而保持音频输出线程独占 CPU3。

## 8. 系统软设备与 IPC 架构决策

FluidSynth 本体**不编进内核**，继续作为 CPU3 上的用户态常驻软设备/服务运行；
MIDI 优先走已支持的 ALSA sequencer 端口，自定义控制/数据面可走 CPU2 上的 Unix
socket 接收线程 + 有界事件环。只有 legacy rawmidi 设备节点等需求才考虑
`snd-virmidi` 或极薄的字节桥接内核模块。完整决策与后续服务化待办见：
`notes/02-构建与配置/08-合成器系统软设备与IPC架构决策.md`。

## 9. SysEx / GS / GM / XG 处理说明

- ALSA sequencer 的 `SND_SEQ_EVENT_SYSEX` 负载包含完整 `F0 ... F7`；离线 SMF
  player 的 SysEx 则已经由 FluidSynth parser 去掉了 `F0/F7`。`src/main.cpp` 在
  sequencer 路径手动剥离首尾 `F0/F7` 后再调用 `fluid_synth_sysex()`，使两条输入
  路径与 FluidSynth 自身 ALSA 驱动语义一致。
- FluidSynth 2.4.8 实际支持：
  - **GM / GM2 System On** (`F0 7E 7F 09 01/03 F7`)：选择 GM bank 风格并执行系统
    reset（all sounds off、通道重置、basic channel Omni/Poly、reverb/chorus reset）；
  - **GS DT1**（`F0 41 10 42 12 ... checksum F7`）：校验 checksum；`40 00 7F 00`
    切换 GS/GM bank 风格并 system reset；`40 xx 15 yy` 修改 rhythm part 鼓通道类型；
    其他 GS DT1 参数大多静默忽略；
  - **XG System On / Reset**（`F0 43 10 4C 00 00 7E/7F 00 F7`）：选择 XG bank 风格
    并 system reset；其他 XG 参数目前忽略；
  - MIDI Tuning SysEx 也由 FluidSynth 处理。
- 默认 `synth.device-id=16`（`0x10`），匹配常见 GS reset 和 `0x10` 设备的 XG reset；
  XG 消息按 FluidSynth 文档对 device ID 做精确比较（`0x7F` 也接受），如果外部
  控制器使用其他 device ID 需要另行配置 FluidSynth `synth.device-id`。
- **广泛认可的 reset SysEx**（FluidSynth 原生支持，推荐优先使用）：
  - GM1 System On：`F0 7E 7F 09 01 F7`
  - GM2 System On：`F0 7E 7F 09 03 F7`
  - Roland GS Reset：`F0 41 10 42 12 40 00 7F 00 41 F7`
  - Yamaha XG System On/Reset：`F0 43 10 4C 00 00 7E 00 F7`
  - 这些消息均带完整系统重置语义（停声、清通道/控制器、清效果器并切换 bank-select
    模式）；GM1/GM2 为 Universal Non-Realtime SysEx，GS/XG 为厂商标准。
- **Panic 没有广泛认可的标准 SysEx**。MIDI 1.0 标准做法是发送 Channel Mode CC：
  对需要静音的每个通道发送 `CC120 All Sound Off`（立即停声、跳过 release），必要时
  再发 `CC121 Reset All Controllers`、`CC123 All Notes Off`；全部 16 通道都发即全局
  panic。FluidSynth 已逐通道支持 `CC120/121/123`；此外标准实时单字节 `0xFF` 是
  System Reset（不是 SysEx），部分设备/解析器会忽略。若要一条消息快速触发，本 app
  额外提供下面的私有快捷命令（不是通用标准）。
- **应用私有 panic/reset SysEx**（使用非商业 manufacturer ID `0x7D`，ALSA seq 和
  `--midi-file` 两条路径都生效；不含 F0/F7 的 payload 分别为 `7D 01` / `7D 02`）：
  - Panic：`F0 7D 01 F7`——立即停止所有通道的发声（All Sounds Off 语义），重置
    控制器（CC121，含 pitch bend/延音等），并清空 reverb/chorus 缓冲，避免尾音残留；
  - Reset：`F0 7D 02 F7`——等价于 GS Reset：停止所有声音、重置全部通道/CC/鼓通道、
    清空 reverb/chorus 状态，并把 FluidSynth bank-select 模式恢复为默认 `GS`；
  - 注意这两个 `7D` 消息是本 app 的私有扩展，不是 MMA/Roland/Yamaha 通用协议；如果
    要与通用设备/文件互通，reset 应使用上面的 GM/GS/XG 标准消息，panic 应发送全通道
    `CC120`（可加 `CC121/CC123`）。
- 应用目前不生成 SysEx 响应（identity/dump request 等），`response` 参数传 NULL；
  GS/XG reset 本身不需要响应，因此不影响模式切换。
- **文件边界状态注意**：`aplaymidi` 不会在一首 MIDI 结束后自动 reset；FluidSynth
  会保留 bank select（CC0/CC32）、各通道 program/CC、pitch bend、GS/GM/XG bank 风格、
  鼓通道分配和释放尾音等状态。如果上一首把某通道留在非 0 bank（或 XG/GS 模式不同），
  下一首又没有发 CC0/CC32 或 reset SysEx，Program Change 可能落到非预期 preset
  （缺少目标 bank 时可能回退成钢琴等默认音色）。切歌前建议发送
  GM System On (`F0 7E 7F 09 01 F7`) / reset，或重启 app/通过后续控制 IPC 做 reset。

## 10. 母带效果链（动态最多 12 段参数 EQ + 压缩器）

- 处理位置：`fluid_synth_write_s16()` 之后、`peak` 统计与 `commit/write_period()` 之前，
  直接处理 stereo interleaved `int16` master buffer；每 period 原地处理，不增加额外
  period/缓冲延迟。reverb/chorus 仍在 FluidSynth 内部处理，两者串联；最终经过
  FluidSynth 内部输出增益（`synth.gain`）→ 动态参数 EQ（最多 12 段）→ 压缩器 → int16 限幅。
- 默认行为：EQ 开启，默认第 1–3 段为低架 120Hz/中峰 1kHz(Q=1)/高架 8kHz，
  第 4–12 段默认关闭；所有活动段增益均为 0 dB 时自动 bypass，压缩器默认关闭；
  `--gain` 仍设置 FluidSynth 初始 `synth.gain`（默认 0.2），`--master-vol-db` 默认
  0 dB 偏移（不改变 `synth.gain`）。EQ/压缩器都 bypass 时输出与未加效果链完全一致
  （bit-exact）。
- Master gain（FluidSynth 自己的输出增益）：`--gain G` 设置基准 `synth.gain`（默认 0.2）；
  `--master-vol-db DB` 或 NRPN `0x200F` 设置相对基准的 dB 偏移，范围 `-60..+6 dB`，
  实际调用 `fluid_synth_set_gain(synth, clamp(G * 10^(DB/20), 0, 10))`。它位于 FluidSynth
  输出端、EQ/压缩器之前，因此会改变进入压缩器的电平；默认偏移 0 dB。运行时 NRPN
  变化在约 20ms 内按线性 gain 分多个 period 平滑到目标（启动参数直接生效），避免
  大幅跳变咔嗒声；`+6 dB` 上限是保守限制（默认 0.2 基准下 1812 实测峰值仍留 headroom，
  避免像 `+12 dB` 那样在 FluidSynth 的 int16 输出处提前削波；其他更响的 SoundFont/密集
  音色仍可能削波）。
- 与标准 MIDI 通道音量的关系：
  - MIDI CC7（通道音量）与 CC11（expression）已原样转发给 FluidSynth，可实时按通道
    调整，但它们是 FluidSynth 内部的每通道调制，不等价于全局 `synth.gain`。
  - `synth.gain` 是 FluidSynth 自己的 master gain（FluidSynth 文档称 master gain）；
    本 app 通过 `fluid_synth_set_gain()` 控制它，NRPN `0x200F` 与 `--master-vol-db`
    都作用于这个 synth 输出增益，而不是标准 MIDI CC7/CC11。
  - 它位于 app 的 EQ/压缩器之前，改变 master gain 也会改变压缩器输入电平；
    FluidSynth 会把 `synth.gain` 限制在 0..10 范围。
- 动态参数 EQ（最多 12 段）：每段有独立 `enabled`、类型 `peaking` / `low-shelf` /
  `high-shelf`、频点 `10..22000 Hz`、增益 `-24..+24 dB`、Q `0.1..10`；默认第 1–3 段
  保持原来的低架/中峰/高架，第 4–12 段初始关闭，可由 CLI `--eq-band` 或 NRPN 动态
  增加/覆盖（见 §10.1）。各段为 RBJ cookbook biquad，TDF2 状态按 L/R 独立，按
  slot 1→12 顺序串联；稳态每段每样本为若干 VFP FMA，CPU 开销随实际开启的频段数
  线性增加（默认 3 段且全 0dB 时直接 bypass）。系数在启动时或 NRPN/CLI 变更后的
  下一个音频 period 前重算。
- 压缩器：立体声联动（取 `max(|L|,|R|)`）峰值检测、attack/release 一阶包络、dB 域
  threshold/ratio/soft-knee/makeup 传输；每样本用本地 `fast_log2f`/`fast_exp2f`
  （位操作 + 33 项 2^x 表）避免 libm 调用，无 lookahead。启动默认参数
  threshold=-6dBFS/ratio=2/attack=10ms/release=150ms/knee=6dB/makeup=0；运行中可用
  NRPN 更新（见 §10.1）。
- 示例：

```bash
./fluidsynth_rt --no-seq --midi-file /data/midi/1812_Overture.mid \
  --eq-low-db 3 --eq-mid-db -2 --eq-high-db 2 \
  --eq-band 4:p:250:3:1.4 --eq-band 5:p:4000:-2:2.0 \
  --comp --comp-threshold-db -18 --comp-ratio 3 \
  --comp-attack-ms 10 --comp-release-ms 150 --comp-knee-db 6
```

- 验证：3s 1812 默认 `peak=8441/32767`、`master fx: eq=bypass comp=bypass`；
  `--eq-low-db 6 --eq-mid-db -3 --eq-high-db 3 --comp --comp-threshold-db -20 ...`
  `peak=10179/32767`、`xruns=0`。完整 1812 单核 128 复音、FX 开启
  （EQ low +3dB/mid -2dB/high +2dB，comp threshold=-18dBFS/ratio=3/attack=10ms/
  release=150ms/knee=6dB）实测 **`xruns=0`、`realtime=1.000x`、CPU=45.9%、
  `peak=10204/32767`、synth avg=1.167ms / p99=1.841ms**（默认 bypass 时 CPU=45.4%、
  avg=1.151ms，效果链开销约 0.6% CPU）。动态频点验证（2026-12-22）：测试和弦默认
  `peak=3377`；增加 band4 `peaking 250Hz +12dB Q=1.4` 后通过 CLI 得 `peak=6158`、
  通过 NRPN `0x210F..0x2113` 得 `peak=6157`；发送 band4 `enable=0` 后恢复 `peak=3377`；
  均为 `xruns=0`。启动参数设置初始值，运行中通过 NRPN 实时更新；更复杂的 IPC 控制面
  可复用同一参数更新路径。

### 10.1 NRPN 实时控制（2026-12-22 新增）

`app/fluidsynth_rt/src/main.cpp` 实现了 MIDI 1.0 NRPN 参数设置，**ALSA sequencer
实时输入**和 **`--midi-file` 播放**两条路径都生效。启动时仍可用 `--eq-*` /
`--comp-*` 给初始值；之后发送 NRPN 即可运行中修改母带 FX。

#### 协议约定

- 保留 NRPN 块：
  - master FX 块 **`0x2000`–`0x200F`**（十进制 8192–8207）：NRPN MSB 固定为
    `0x40`（CC99=64），CC98 选择参数（0x00–0x0F）；
  - 动态 EQ 块 **`0x2100`–`0x213B`**（十进制 8448–8507）：NRPN MSB 固定为
    `0x42`（CC99=66），CC98 选择参数（0x00–0x3B，见下文动态 EQ 表）。
  两块都不会与 FluidSynth 常用的 SF2 NRPN（MSB 120）或 AWE32 NRPN（MSB 127）冲突，
  其他 NRPN 仍原样交给 FluidSynth。
- 标准 CC 顺序（每个通道独立维护选择状态，任意通道都可发送；FX 为全局：
  最后一条生效，16 个通道共用同一组母带参数）：

  ```text
  CC99 (0x63) = NRPN MSB = 0x40 (master FX) / 0x42 (动态 EQ)
  CC98 (0x62) = NRPN LSB = 0x00..0x0F / 0x00..0x3B
  CC6  (0x06) = Data Entry MSB
  CC38 (0x26) = Data Entry LSB
  ```

- Data Entry 为 14-bit 值：`v = (CC6 << 7) | CC38`，范围 `0..16383`（中心约
  `8192 = 0x40 0x00`）。选择参数改变或收到 CC121（Reset All Controllers）时
  Data Entry LSB/MSB 清零；CC101/CC100（RPN 选择）或 RPN Null（101=127,100=127）
  会清除 NRPN 选择，此时 Data Entry 不再修改本机 FX（仍交给 FluidSynth 处理 RPN）。
- 建议 CC6/CC38 都发（14-bit 精度）；选择参数后只发 CC6 时 LSB 初始为 0（约 7-bit
  粗调，端点/中心仍可用）。下文映射中 `x = v / 16383`：
  - 线性映射：`value = lo + (hi - lo) * x`
  - 对数映射：`value = lo * (hi / lo)^x`
  - 开关量：`0 = off`，`1..16383 = on`

#### NRPN 参数表

| NRPN | CC98 | 参数 | 映射（`v = 0..16383`） | 默认 |
|---:|---:|---|---|---|
| `0x2000` (8192) | `0x00` | Master EQ 使能 | `0=off, 1..16383=on` | on |
| `0x2001` (8193) | `0x01` | EQ 低频增益 | `-24 .. +24 dB`，线性 | `0 dB`（120Hz 低架） |
| `0x2002` (8194) | `0x02` | EQ 中频增益 | `-24 .. +24 dB`，线性 | `0 dB`（1kHz 峰值） |
| `0x2003` (8195) | `0x03` | EQ 高频增益 | `-24 .. +24 dB`，线性 | `0 dB`（8kHz 高架） |
| `0x2004` (8196) | `0x04` | EQ 低频转折频率 | `10 .. 22000 Hz`，对数 | `120 Hz` |
| `0x2005` (8197) | `0x05` | EQ 中频中心频率 | `10 .. 22000 Hz`，对数 | `1000 Hz` |
| `0x2006` (8198) | `0x06` | EQ 高频转折频率 | `10 .. 22000 Hz`，对数 | `8000 Hz` |
| `0x2007` (8199) | `0x07` | EQ 第 2 段（兼容别名）Q | `0.1 .. 10.0`，对数 | `1.0` |
| `0x2008` (8200) | `0x08` | 压缩器使能 | `0=off, 1..16383=on` | off |
| `0x2009` (8201) | `0x09` | 压缩器阈值 | `-60 .. 0 dBFS`，线性 | `-6 dBFS` |
| `0x200A` (8202) | `0x0A` | 压缩器压缩比 | `1 .. 20`，线性 | `2` |
| `0x200B` (8203) | `0x0B` | 压缩器 attack | `0.01 .. 1000 ms`，对数 | `10 ms` |
| `0x200C` (8204) | `0x0C` | 压缩器 release | `1 .. 5000 ms`，对数 | `150 ms` |
| `0x200D` (8205) | `0x0D` | 压缩器 soft-knee | `0 .. 24 dB`，线性 | `6 dB` |
| `0x200E` (8206) | `0x0E` | 压缩器 makeup 增益 | `-24 .. +24 dB`，线性 | `0 dB` |
| `0x200F` (8207) | `0x0F` | FluidSynth master gain 偏移 | `0`=mute；`1..16383` 映射相对 `--gain` 的 `-60 .. +6 dB`，线性 | `0 dB` 偏移 |

> 说明：`0x2001`–`0x2007` 是第 1–3 段 EQ 的兼容别名（分别对应 band1 gain/band2 gain/
> band3 gain、band1 freq/band2 freq/band3 freq、band2 Q）；新增更多频点或修改频段类型/
> 频率/增益/Q 请使用下面的动态 EQ NRPN 块。

#### 动态 EQ NRPN（`0x2100`–`0x213B`）

- band 编号 `slot = 1..12`（对应内部 0-based 索引 0..11）；每段 5 个连续 NRPN：
  `base = 0x2100 + (slot-1)*5`。所有字段使用 14-bit Data Entry（CC6/CC38），
  `v = 0..16383`。
- 向 `type` / `freq` / `gain` / `Q` 任意字段写入会**自动启用该段**（动态增加频点）；
  显式向 `enable` 写 `0` 可关闭该段。初始第 1–3 段启用，第 4–12 段关闭；全局
  `0x2000` EQ disable 仍会 bypass 所有频段。

| 字段 | 相对 NRPN | 映射 |
|---|---|---|
| enable | `base+0` | `0=off`，`1..16383=on` |
| type | `base+1` | `0..5460=peaking`，`5461..10922=low-shelf`，`10923..16383=high-shelf`；控制器可发 CC6=0/64/127 选择 |
| freq | `base+2` | `10..22000 Hz`，对数（`x=v/16383`，`10*(2200)^x`） |
| gain | `base+3` | `-24..+24 dB`，线性 |
| Q | `base+4` | `0.1..10.0`，对数（`x=v/16383`，`0.1*(100)^x`） |

例如动态增加第 4 段（`slot=4`，`base=0x210F`）：`peaking 250Hz +12dB Q=1.4`：

```text
# type=peaking(raw 0), freq raw=6852(6852=53*128+68), gain raw=12287(95*128+127), Q raw=9389(73*128+45)
B0 63 42  B0 62 10  B0 06 00  B0 26 00
B0 63 42  B0 62 11  B0 06 35  B0 26 44
B0 63 42  B0 62 12  B0 06 5F  B0 26 7F
B0 63 42  B0 62 13  B0 06 49  B0 26 2D
# 关闭第 4 段（0x210F enable=0）
B0 63 42  B0 62 0F  B0 06 00  B0 26 00
```

说明：

- 线性目标值反算：`v = round((target - lo) / (hi - lo) * 16383)`；对数目标值反算：
  `v = round(log(target / lo) / log(hi / lo) * 16383)`，再拆成
  `CC6 = v >> 7`、`CC38 = v & 0x7F`。由于是 14-bit 量化，参数与目标值存在很小舍入误差
  （例如 `+3 dB` 对应 `v=9216`，MSB=72/LSB=0，实际约 `+3.002 dB`）。
- `0x200F` 映射：原始值 `0` 为静音（`synth.gain=0`，FluidSynth 内部 voice 下限约
  `1e-7`，实际近似无声）；`v=1..16383` 对应偏移 `-60 + (v/16383)*66 dB`，反算为
  `v=clamp(round((target+60)/66*16383), 1, 16383)`；目标 `-60 dB` 请用 `v=1`。运行时
  变化按约 20ms 线性 gain ramp 平滑应用。
- `0x2000` EQ 关闭时三个频段全部 bypass；重新开启时恢复上次增益/频率/Q。三个
  增益都为 0 dB 时仍自动 bypass（与启动参数行为一致）。`0x200F` 设置的是
  FluidSynth 自己的 `synth.gain`（相当于 `G * 10^(dB/20)`，`G` 为 `--gain`），
  位于 EQ/压缩器之前；默认 0 dB 偏移即保持 `--gain` 设置的基准值。正值超过
  FluidSynth 上限 10 会被 clamp，且会把更高电平送入 EQ/压缩器。该控制在音频
  period 边界通过 `fluid_synth_set_gain()` 生效（实时 sequencer 路径在本次 synth
  渲染前应用；`--midi-file` 播放器事件在渲染回调中收到，下一 period 生效）；
  20ms 平滑期间每个 period 都会重新调用 `fluid_synth_set_gain()`。
- 参数更新在渲染线程内通过 MIDI 事件路径解析，与音符事件使用同一线程，不需要
  额外互斥锁；同一音频 period 内多条 NRPN 合并后只重算一次系数并应用。EQ 频段
  开关/类型切换会清理该频段 biquad 状态；压缩器使能切换会清 envelope。`0x200F`
  master gain 有约 20ms 线性 gain 平滑；EQ/压缩器参数尚未做平滑，大跨度阶跃
  （尤其增益/makeup）仍可能产生瞬态咔嗒声或峰值突变。最多 12 段同时启用时
  CPU 开销会明显高于默认 3 段，需结合 polyphony/period 余量评估。
- 不实现 NRPN 查询/反馈（无 MIDI OUT），也不实现 CC96/97 Data Increment/Decrement；
  需要绝对设置时请发送 CC6/CC38。`--nrpn-log` 仅用于调试，会在实时线程打印每个
  Data Entry 收到的目标值（CC6+CC38 可能看到一次粗值再看到细值），正式延迟测试
  请勿开启。

#### 发送示例（通道 0，`Bn` = `0xB0`）

```text
# 选择参数后写 14-bit 值：EQ low gain = +3 dB -> v=9216 -> MSB=72(0x48), LSB=0
B0 63 40  B0 62 01  B0 06 48  B0 26 00

# 打开压缩器（任意非 0 值即 on）：NRPN 0x2008，MSB=1/LSB=0（粗调 v=128 已生效）
B0 63 40  B0 62 08  B0 06 01  B0 26 00

# 压缩器阈值 = -18 dBFS -> v=round(42/60*16383)=11468 -> MSB=89(0x59), LSB=76(0x4C)
B0 63 40  B0 62 09  B0 06 59  B0 26 4C

# FluidSynth master gain 偏移 = -12 dB（相对 --gain 0.2 即 0.2*10^(-12/20)）
# v=round(((-12)+60)/66*16383)=11915 -> MSB=93(0x5D), LSB=11(0x0B)
B0 63 40  B0 62 0F  B0 06 5D  B0 26 0B

# master gain 硬静音（raw=0）
B0 63 40  B0 62 0F  B0 06 00  B0 26 00
```

- 实时 sequencer 示例：先运行 `./scripts/run.sh --seconds 0 --nrpn-log`，日志打印
  `ALSA sequencer input port=128:0`；用一个包含上述 CC 的 MIDI 文件执行
  `aplaymidi -p 128:0 fx_nrpn.mid`，或把外部 MIDI 控制器 `aconnect` 到该端口。
- MIDI 文件示例：`./scripts/run.sh --no-seq --midi-file fx_nrpn.mid --nrpn-log`
  （SMF 中按时间顺序写入 CC99/CC98/CC6/CC38）；NRPN 与 `--eq-*`/`--comp-*` 可混用，
  启动参数先设定初值，文件/实时 NRPN 再覆盖。
- 2026-12-22 板端回归：`--midi-file` 路径写入全部 16 个 legacy/master NRPN 参数均按公式更新
  （`peak` 随 FX/增益改变：默认测试和弦 `peak=3377`，EQ 三段 +24dB 后
  `peak=12475`，压缩器 threshold=-50dBFS/ratio=20 后 `peak=124`；启动参数 master
  gain 偏移 -12dB 后 `peak=848`；NRPN `0x200F` 设为 mute 后 `peak=1/32767`，
  约等于完全静音；`+6dB` 偏移峰值 `6739`），RPN Null 后 Data Entry 不再改 FX；
  ALSA sequencer 路径用 `aplaymidi` 发送 18 个事件均生效；动态 EQ 第 4 段
  `peaking 250Hz +12dB Q=1.4` 经 CLI/NRPN 均生效（`peak=3377→6158/6157`），关闭后
  `peak=3377`；12 段全开（`bands=12/12`）跑 1812 10s `xruns=0`、CPU≈61.2%、
  p99≈4.9ms；1812 播放中 100 次 master gain NRPN 扫动（400 events，带 20ms 平滑）
  `xruns=0`、`seq_overflows=0`、synth p99≈4.9ms。

### 10.2 虚拟音频输入（ALSA loopback，供 `arecord`/外部程序录制）

在 `--virtual-in DEV` 模式下，app 不只写 I2S，还通过 **`snd-aloop`** 暴露一个标准
ALSA capture 设备供外部录音程序读取；实时线程不直接碰 loopback，而是复用无锁
ring tap + CPU2 普通线程 bridge。

#### 设备和模块

- 内核当前已配置 `CONFIG_SND_ALOOP=m`，rootfs overlay 的
  `etc/modules-load.d/snd-aloop.conf` 会在启动时 `modprobe snd-aloop`（也可手动
  `modprobe snd-aloop`）。
- 加载后典型设备（以 `aplay -l` / `arecord -l` 为准）：
  - playback：`hw:Loopback,0,0`（app/bridge 写入）
  - capture：`hw:Loopback,1,0`（`arecord` 等读取）
- 模块有多个 substream/cable；本实现固定使用 substream 0，并用
  `/proc/asound/Loopback/pcm1c/sub0/status` 检测 capture 是否打开。

#### 数据流

```text
CPU3 RT (fluid-rt)
  fluid_synth_write_s16 -> MasterFx -> write_period() -> I2S
                                  └─ tap 1 period (1KB) -> SPSC ring (4MiB≈21.8s)
CPU2 普通线程 (vloop-in)
  ring -> hw:Loopback,0,0 (nonblocking write)
                │
录音客户端 arecord/ffmpeg/DAW -> hw:Loopback,1,0
```

- CPU3 只做固定块 `memcpy` + 原子 head/tail 更新；ring 满时 `ring_drops++` 并丢弃，
  不等待、不做文件 I/O、不做 syscall。启动参数固定 48kHz/S16_LE/stereo；ring 分配
  4MiB（默认 256 frames/period 下 4096 blocks≈21.8s），页面在 `mlockall()` 前预触发。
- CPU2 bridge 是普通线程，每 20ms 检查 capture 状态：没有录音客户端时清空/丢弃
  ring，避免录音稍后启动时拿到几十秒前的旧音频；capture 打开后把最新 block 写入
  loopback playback，capture 关闭后暂停并丢弃。
- bridge 使用非阻塞 `snd_pcm_writei()`；loopback buffer 满/录音端暂停时 `EAGAIN`
  等待，播放端错误计数，不反压 CPU3。录音端卡顿最多造成 `ring_drops` 或录音断开，
  不影响 I2S 输出和主音频线程。

#### 使用示例

```bash
# 方式 A：先启动录音端（推荐，loopback capture 先进入 RUNNING）
arecord -D hw:Loopback,1,0 -f S16_LE -r 48000 -c 2 -d 30 \
  /data/recordings/synth.wav &

/data/app-demo/fluidsynth_rt \
  --midi-file /data/midi/1812_Overture.mid \
  --virtual-in hw:Loopback,0,0 --virtual-in-cpu 2

# 方式 B：先启动 synth，中途再启动录音；bridge 会检测 capture 并开始推送最新音频
/data/app-demo/fluidsynth_rt --seconds 0 --virtual-in hw:Loopback,0,0
# 另一终端：
arecord -D hw:Loopback,1,0 -f S16_LE -r 48000 -c 2 -d 10 /data/recordings/live.wav
```

- 录音格式固定建议用 `S16_LE/48000Hz/2ch`，与 synth 输出一致，避免重采样；需要
  其他格式时让 `arecord` 使用 `plughw:Loopback,1,0`。
- 启动日志：
  `[fluid_rt] virtual-in: hw:Loopback,0,0 rate=48000 period=256 blocks=4096 (21.8 s, bridge CPU2); capture=hw:Loopback,1,0`；
  退出日志：`[fluid_rt] virtual-in: device=... written_blocks=... ring_drops=... pcm_xruns=... pcm_errors=...`。
- 如果 `snd-aloop` 未加载/设备打开失败，app 打印警告并**继续正常播放**（只是禁用虚拟输入）。

#### 板端实测（2026-12-22）

- 无录音客户端：`--seconds 2` 正常退出，I2S `xruns=0`、`ring_drops=0`、`written_blocks=0`。
- 先开 `arecord` 再启动 1812（6s）：app `xruns=0`，`virtual-in written_blocks=1117`、`ring_drops=0`、`pcm_xruns=0`；
  录到 `528000` frames（11s，含启动前静音），`peak=8692` 与 app 输出 `peak=8692/32767` 一致。
- synth 先运行、中途 `arecord` 录 4s：app `xruns=0`、`ring_drops=0`，录到 `192000` frames、
  `peak=8434`（连接/断开瞬间有一次 `pcm_xruns=1`，不影响主音频）。
- 12 段动态 EQ、NRPN、master gain 等既有功能回归不受影响。

- 审核记录（2026-12-20）：
  - RBJ 系数核对：peaking 在中心频率、low-shelf 在 DC、high-shelf 在 Nyquist
    的数值响应与设定增益一致（±6dB 核对误差 <1e-10dB）；
  - 压缩器 soft-knee dB 曲线与分段参考公式一致，快速 `log2/exp2` 在
    1e-5..2 范围最大相对误差约 1.7e-6 / 5.9e-5，静音时对 biquad 状态和压缩器
    envelope 做 denormal flush（避免 Cortex-A7 VFP 次正规数慢路径）；
  - 当前无 lookahead、无 final limiter（输出端按 int16 硬限幅）；启动参数和运行中
    NRPN 都可修改参数（NRPN 见 §10.1）；master gain 已加 20ms 平滑，EQ/压缩器参数
    后续可在 NRPN 参数更新路径上增加平滑/declamp；大幅 EQ 提升建议留 headroom 或
    启用 `--comp`。

## 11. 排错

| 现象 | 处理 |
|---|---|
| `snd_pcm_open(...) failed: Device or resource busy` | 确认没有 aplay/其他合成器占用 `hw:CARD=sndrpihifiberry,DEV=0` |
| `SCHED_FIFO ... failed: Operation not permitted` | 确认 root/CAP_SYS_NICE；或先用 `--priority 0` 对照 |
| `mlockall failed` | root 下 `RLIMIT_MEMLOCK` 受限；检查 `ulimit -l` / 容器限制；或暂时忽略 warning 仍可运行（实时性变差） |
| `Failed to load SoundFont` | 确认 `/data/soundfonts/SGM-v2.01-NicePianosGuitarsBass-V1.2.sf2` 存在；或 `--sf2` 路径 |
| 启动约 3 秒且内存占用约 350MB | 正常：加载 310MB SF2 + 全部 sample 常驻（`dynamic-sample-loading=0`） |
| `aplaymidi -p <client>:0` 没反应 | 确认 app 已打印 `ALSA sequencer input port=...`；等待 mlockall/RT 初始化完成后发送；`aplaymidi -l` 应看到 `fluidsynth_rt MIDI IN` |
| `aplaymidi` 播放整曲只有钢琴、大量 `Failed to allocate a synthesis process` | ALSA seq 输入 FIFO 溢出：开头 Program Change/CC 被内核随 FIFO 清空丢弃，通道回退到默认 Grand Piano。当前版本 input pool=2000 且 stats 有 `seq_overflows=0`；若仍溢出检查是否用了旧 binary，或瞬间事件超过 2000（可减小 period 增加 drain 频率） |
| XRUN | 检查 CPU3 隔离/performance governor、其他核负载、是否关闭了无关进程；查看 `--periods 3` 是否更稳 |
