# 应用开发与部署

> **读前提示**：基础 BSP/rootfs 不内置用户应用；但 **UVC solution 固件**
> （`pro-max-nand-uvc`）会自动把 `rk_mpi_uvc` 打包到 `/oem/usr` 并通过 init 脚本
> 开机自启。其他应用以及日常迭代调试可按本文用 `app.sh` 独立构建/部署/运行。
> 修改方案级配置（内核 patch/DTS/默认服务）看 [应用方案（solution）](solutions.md)；
> 只改应用代码时按本文操作即可。

当前板级构建本身只负责板子 BSP 和 rootfs；完整产品方案由
`project/solutions/<name>/` 描述，并通过 BoardConfig 的 `load_solution <name>`
组合，详见 [应用方案（solution）](solutions.md)。每个 solution 可以自行决定是否把
应用打包进固件：当前 `uvc` 方案会打包并开机自启，`audio_rt` 仍按需部署。

```text
project/
├── solutions/
│   ├── uvc/app/          # UVC 应用 + rk_webrtc/（WebRTC 前端，随 solution 打包）
│   ├── audio_rt/app/     # 原 project/app/fluidsynth_rt（RT 合成器）
│   └── fastboot/         # Fastboot/Thunder Boot 方案资源
└── app/
    ├── Makefile.param    # 应用包公共工具链/媒体库路径配置
    ├── rve_demo/         # RVE 其他算子独立 demo/smoke test（不随固件打包）
    ├── rk_smart_door/    # 从 archive 移出的 Smart Door demo（调研/移植中）
    └── archive/          # 不再用于当前 SBC 板级流程的旧应用，仅作参考
        ├── component/
        ├── fastboot_client/
        ├── ipcweb/
        ├── rkipc/
        └── wifi_app/
```

> `app.sh` 直接支持 `uvc_tiny`、`fluidsynth_rt`，也可以通过显式 `RK_APP_TYPE`
> 调用普通应用目录，`rk_webrtc` 源码位于 UVC solution 内（见下）；归档源码保留仅供查阅，不保证与当前板级配置一致。

## 1. 构建与部署

板级 `./build.sh` 没有 `app` 目标；`all` 构建 `uboot + kernel + modules + rootfs + media + firmware`。
应用编译依赖板级 media 输出，首次使用前先完成一次媒体构建：

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk media
```

### 1.1 UVC solution：随固件打包并开机自启

对于 `BoardConfig-pro-max-nand-uvc.mk`，**不需要再单独部署 UVC 应用**：

- `firmware` 阶段会调用 UVC 的 `project/solutions/uvc/hooks/pre-oem.sh` 编译
  `project/solutions/uvc/app`，把 `rk_mpi_uvc`、`rkuvc.ini`、`uvc_mpi_cfg.conf` 和
  RockIVA 模型安装到 `stage/oem/usr`，随后打进 `oem.img`；同一钩子还会编译
  `project/solutions/uvc/app/rk_webrtc`（Go 1.24+，构建前把 Go 加入 PATH 或设置
  `RK_WEBRTC_GO`），把静态二进制安装到 rootfs `stage/rootfs/usr/bin/rk_webrtc`；
- rootfs overlay 写入 `/etc/luckfox-usb-gadget.mode`（`uvc-ncm-adb`）、
  `/etc/init.d/S99uvc` 和 `/etc/init.d/S99webrtc`；上电时依次加载内核模块（S22）、
  建立 USB gadget（S50）、启动 `rk_mpi_uvc`（S99uvc，日志 `/tmp/app.log`）、启动
  `rk_webrtc`（S99webrtc，日志 `/tmp/rk_webrtc.log`）。`rk_mpi_uvc` 进程内同时
  运行 UVC 主码流和 `webrtc share` 共享码流（VI ch0 直连 VENC ch1），因此 USB
  UVC 与 WebRTC 浏览器可同时使用。

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all
./rkflash.sh update
# 重启后板端检查
ssh root@172.32.0.93 'pidof rk_mpi_uvc; cat /tmp/app.log | tail -30'
ssh root@172.32.0.93 '/etc/init.d/S99uvc status'
```

手动控制：`/etc/init.d/S99uvc start|stop|restart|status`。

### 1.2 手动部署/迭代调试：`app.sh`

单个应用也可以通过 `project/scripts/debug/app.sh` 编译、部署到板端 `/oem/usr` 并手动
运行。UVC 固件开机已经运行应用，手动重新部署前请先停止它：

```bash
export BOARD_PASSWORD=luckfox
# eth0: 192.168.10.93；USB CDC-NCM: 172.32.0.93（默认 --host 使用 USB 地址）
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 stop
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 status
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
- 进程内 `webrtc share` 服务使用 VI ch0 直连 VENC ch1 向 `/tmp/rk_cam_h264*.sock`
  提供 H.264，供 `rk_webrtc` 浏览器预览；WebRTC 占用 ch0 时 UVC 的 RVE 统计/效果
  跳过，人脸检测/OSD 仍可用；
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

### `rk_webrtc/`（UVC solution 内置）

- 源码在 `project/solutions/uvc/app/rk_webrtc/`，Go/Pion 静态 ARMv7 前端，内置
  Chrome 页面；跟随 UVC solution 构建到 rootfs `/usr/bin/rk_webrtc`，
  `/etc/init.d/S99webrtc` 开机自启，与 `rk_mpi_uvc`（USB UVC）同时运行；
- 浏览器打开 `http://192.168.10.93:8080/`（eth0）或 `http://172.32.0.93:8080/`
  （USB NCM）；默认 1280×720@30、4000 kbps，网页可选 16:9 分辨率和码率；
- `rk_webrtc` 只 attach `rk_mpi_uvc` 的共享 socket，不再启动/停止相机子进程；
  `app.sh rk_webrtc run` 会确保 `S99uvc` 运行并重起前端，`stop` 只停前端；
- 构建固件需 Go 1.24+；迭代可 `GO=/path/to/go ./project/scripts/debug/app.sh
  rk_webrtc build/deploy/run/status`；
- 架构、共享通道、`/config` API、实测性能与排错详见
  [WebRTC 浏览器实时摄像头](../topics/webrtc-camera.md)。

### `rve_demo/`

- 独立 RV1106 RKIVE/RVE 算子 demo 与 smoke test，默认 320×180 确定性测试图，覆盖
  DMA/Filter/Thresh/Dilate/Erode/Map/OrdStat/LBP/Integral/EqualizeHist/CSC/Canny/
  MagAndAng/SAD/Logic/Add/Sub/8BitTo8Bit/NCC/CCL 等 25 项，并核对 CPU 参考结果；
- 不随默认固件或 UVC solution 打包，通过 `app.sh` 的通用目录入口显式部署：

  ```bash
  export BOARD_PASSWORD=luckfox
  RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo build
  RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo deploy
  ssh root@172.32.0.93 /oem/usr/bin/rve_demo
  ```

- 实测结果、cache 同步、`OrdStatFilter` 枚举差异、CSC 平面字段及坐标细节见
  [RKIVE / RVE 调研与实测](../topics/ive-rve.md) §3.6；使用说明见
  `project/app/rve_demo/README.md`。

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
