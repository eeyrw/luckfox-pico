# 应用开发与部署

> **读前提示**：基础固件只负责板级 BSP 和系统，不包含应用、也不自动启动应用。本文讲如何
> 独立编译、部署和运行 `uvc_tiny` / `fluidsynth_rt` 等应用。
> 修改方案级配置（内核 patch/DTS/默认服务）看 [应用方案（solution）](solutions.md)；
> 只改应用代码时按本文操作即可。

当前板级构建只关注板子本身：默认固件不包含应用，也不注册默认启动 daemon。
改变 kernel patch/DTS/模块加载/USB 枚举/打包资源的完整方案由
`project/solutions/<name>/` 描述，并通过 BoardConfig 的 `load_solution <name>`
组合，详见 [应用方案（solution）](solutions.md)。

```text
project/
├── solutions/
│   ├── uvc/app/          # 原 project/app/uvc_app_tiny（UVC 应用）
│   ├── audio_rt/app/     # 原 project/app/fluidsynth_rt（RT 合成器）
│   └── fastboot/         # Fastboot/Thunder Boot 方案资源
└── app/
    ├── Makefile.param    # 应用包公共工具链/媒体库路径配置
    ├── rk_smart_door/    # 从 archive 移出的 Smart Door demo（调研/移植中）
    └── archive/          # 不再用于当前 SBC 板级流程的旧应用，仅作参考
        ├── component/
        ├── fastboot_client/
        ├── ipcweb/
        ├── rkipc/
        └── wifi_app/
```

> `app.sh` 直接支持 `uvc_tiny` 和 `fluidsynth_rt`，也可以通过显式
> `RK_APP_TYPE` 调用普通应用目录；归档源码保留仅供查阅，不保证与当前板级配置一致。

## 1. 构建与部署

板级 `./build.sh` 没有 `app` 目标；`all` 构建 `uboot + kernel + modules + rootfs + media + firmware`。
应用编译依赖板级 media 输出，首次使用前先完成一次媒体构建：

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk media
```

单个应用通过 `project/scripts/debug/app.sh` 编译、部署到板端 `/oem/usr` 并手动运行：

```bash
export BOARD_PASSWORD=luckfox
# eth0: 192.168.10.93；USB CDC-NCM: 172.32.0.93（默认 --host 使用 USB 地址）
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 status
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 stop

# 或一步构建、部署、启动
./project/scripts/debug/app.sh uvc_tiny all
```

也可以直接调用应用包：

```bash
make -C project/solutions/uvc/app RK_APP_TYPE=UVC_TINY \
  RK_APP_OUTPUT=$PWD/output/out/apps/uvc_app_tiny
```

构建产物在 `output/out/apps/<app>/`（`output/out` 是当前板 `build/out` 的兼容符号链接，真实路径为
`output/boards/<board-id>/build/out/apps/<app>/`；`app.sh` 通过 rsync 同步到板端
`/oem/usr/{bin,lib,share,etc}`）；`uvc_tiny` 由 `app.sh` 直接启动 `rk_mpi_uvc`（不再使用
`RkLunch.sh`），日志在板端 `/tmp/app.log`。运行/停止方式、USB gadget 三层脚本、UVC
格式与人脸 OSD 验证见 [UVC 应用试跑指南](../topics/uvc-app.md)。

## 2. 当前应用包

### `uvc/app/`（原 `uvc_app_tiny/`）

- `RK_APP_TYPE=UVC_TINY`，RV1106 下构建 `rk_mpi_uvc`；
- 输入 `uvc_mpi_cfg.conf`、`rkuvc.ini`，应用运行时通过 UVC + CDC-NCM + ADB 复合设备输出；
- 暴露 MJPEG/H264/H265 480p/720p/1080p@30fps，不暴露 YUYV；
- 集成 RockIVA RV1106 PFP 人脸检测与分块 RGN OSD 人脸框叠加，模型安装到
  `/oem/usr/share/rockiva/object_detection_pfp.data`；
- 启动链中的内核模块加载和 USB gadget 由板级 overlay 脚本负责，应用不再携带
  `RkLunch.sh`/`usb_config.sh`。

### `audio_rt/app/`（原 `fluidsynth_rt/`）

- `RK_APP_TYPE=FLUIDSYNTH_RT`，从 RPi2 工程移植的 Cortex-A7/NEON 优化版
  FluidSynth 2.4.8 实时合成器（静态 `libfluidsynth`，动态链接 Buildroot 的
  GLib2/ALSA）；
- 默认使用 `/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2` 与
  `hw:CARD=rvacodec,DEV=0`，单核默认 `polyphony=64`、`SCHED_FIFO 80`、
  `mlockall`；
- 构建/部署：`./project/scripts/debug/app.sh fluidsynth_rt build` /
  `./project/scripts/debug/app.sh fluidsynth_rt deploy`；数据不随固件打包，
  需拷贝到板端 `/usr/local/fluidsynth/`；
- 详情与 1812 重负载、RT 对照数据见
  [FluidSynth 实时合成器](../topics/fluidsynth-rt.md)。

### `rk_smart_door/`（调研/移植中）

- 从 `project/app/archive/rk_smart_door/` 移出的 Rockchip Smart Door demo；
- 当前平台适用变体为 `RK_APP_TYPE=SMART_DOOR_RV1106_NORMAL`，可交叉编译；
- 无显示屏/触摸代码，UVC 预览（或 RTSP）是当前平台的显示方向；
- 硬编码 sensor `sc3338`、遗留 debug 拉流、旧 UVC 栈及板端模块版本不匹配等
  待修改/验证项见 [rk_smart_door 调研](../topics/rk-smart-door.md)。

## 3. 已归档应用

`rkipc/`、`ipcweb/`、`wifi_app/`、`fastboot_client/` 及 `component/` 位于
`project/app/archive/`，不再随板级配置构建，也不再被 `BoardConfig` 的
`RK_APP_TYPE`/模型变量特化。

`rk_smart_door/` 已从 archive 移出，当前处于调研阶段（详见
[rk_smart_door 调研](../topics/rk-smart-door.md)），并不随默认固件构建，也尚未接入
`app.sh` 快捷入口。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
