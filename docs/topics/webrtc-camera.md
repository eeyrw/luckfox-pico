# WebRTC 浏览器实时摄像头（UVC solution 内置）

> **这篇讲什么**：RV1106 UVC solution 现在同时提供 **USB UVC 摄像头** 和 **WebRTC
> 浏览器实时预览**，两者在同一个 `rk_mpi_uvc` 进程内共享摄像头/ISP，可同时使用。
> PC Chrome 直接打开 `http://192.168.10.93:8080/`（或 USB NCM `http://172.32.0.93:8080/`）
> 即可看实时 H.264 画面，同时 USB 侧仍可被主机当作 UVC 摄像头抓流。
> 硬件/编码链路见 [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)，UVC 应用说明见
> [UVC 应用试跑指南](uvc-app.md)。

## 1. 方案概览

`rk_webrtc` 已从独立应用移入 **UVC solution**，由 solution 的 `pre-oem` 钩子编译、
rootfs overlay 的 `/etc/init.d/S99webrtc` 开机自启；`rk_mpi_uvc` 与 `rk_webrtc`
默认同时运行。

```text
SC3336 -> ISP/RKAIQ -> VI pipe 0
                         ├─ VI ch1 (UVC 主码流) -> VPSS grp0 -> VENC ch0 -> UVC gadget
                         │                                       └─ RGN OSD（人脸框）
                         ├─ VI ch2 (NN 小图 640x360) -> RockIVA 人脸检测
                         └─ VI ch0 (WebRTC 共享码流) ────────────-> VENC ch1
                                                                      │
                                                     Unix socket /tmp/rk_cam_h264.sock
                                                     [4B BE len][Annex-B H.264 AU]
                                                                      v
                                                            rk_webrtc (Go/Pion)
                                                                      │
                                             HTTP :8080 (页面 / config / offer / healthz)
                                                                      v
                                                             PC Chrome <video>
```

关键点：

- **单进程共享相机**：`rk_mpi_uvc` 启动时创建一个后台 `webrtc share` 线程，监听
  `/tmp/rk_cam_h264.sock`（数据）和 `/tmp/rk_cam_h264_ctl.sock`（配置控制）。
  `rk_webrtc` 只是 HTTP/WebRTC 前端，默认**不启动/不杀死任何相机子进程**，只 attach
  到这两个 socket。
- **USB UVC 与 WebRTC 可同时用**：UVC 主机 STREAMON 时使用 VI ch1 / VPSS grp0 /
  VENC ch0；WebRTC 使用 VI ch0 直连 VENC ch1（不经过 VPSS）；两路编码互不抢占，实测
  1280×720 两路均可 30fps。
- **开机自启**：`S99uvc` 启动 `/oem/usr/bin/rk_mpi_uvc`；`S99webrtc` 启动
  `/usr/bin/rk_webrtc`。二者都随固件打包，不需要额外手动部署。
- **不引入 Buildroot 新依赖**：WebRTC 栈使用纯 Go/Pion 静态 ARMv7 二进制（约 11 MB），
  `CGO_ENABLED=0`；rootfs 有约 146 MB 空余，因此安装到 rootfs `/usr/bin/rk_webrtc`，
  不挤占 `/oem`（仅约 3 MB 剩余）。

### 1.1 代码与打包位置

| 路径 | 作用 |
| --- | --- |
| `project/solutions/uvc/app/uvc_app/uvc/uvc_share.cpp/.h` | 进程内 WebRTC 共享编码与 control/data socket 服务（VI ch0 直连 VENC ch1） |
| `project/solutions/uvc/app/uvc_app/uvc/uvc_tap.cpp/.h` | 保留的独立 `rk_mpi_uvc --tap` 调试模式（不用于默认开机路径） |
| `project/solutions/uvc/app/rk_webrtc/` | Go/Pion HTTP/WebRTC 前端源码（`main.go`、内置页面 `index.html`、`Makefile`、`README.md`） |
| `project/solutions/uvc/hooks/pre-oem.sh` | 编译 `rk_mpi_uvc` 到 `/oem/usr`，并交叉编译 `rk_webrtc` 到 rootfs `/usr/bin/rk_webrtc` |
| `project/solutions/uvc/rootfs/overlay/etc/init.d/S99webrtc` | WebRTC 前端开机启动/停止/状态脚本 |
| `project/solutions/uvc/rootfs/overlay/etc/init.d/S99uvc` | 原有 UVC 应用启动脚本（现在 `rk_mpi_uvc` 内部自动带 share 服务） |
| `project/scripts/debug/app.sh` | 迭代调试入口：`rk_webrtc build/deploy/run/stop/status` |

> **固件构建依赖**：`firmware` 阶段需要 Go 1.24+ 编译 `rk_webrtc`。若 Go 不在默认
> PATH，构建前设置 `PATH=/path/to/go/bin:$PATH`（或 `RK_WEBRTC_GO=/path/to/go`；
> `hooks.sh` 会继承 `RK_*` 变量）。当前 SDK 工具链仍保持外部 GCC 8.3/uClibc，不变。

## 2. 开机启动与手动操作

### 2.1 固件自带自启

执行正常固件构建后：

```bash
export PATH=/path/to/go/bin:$PATH   # 或 RK_WEBRTC_GO=/path/to/go
cd /home/yuan/luckfox-pico
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all     # 或 firmware
```

`firmware` 完成后：
- `oem.img` 包含 `/oem/usr/bin/rk_mpi_uvc`（带 `webrtc share`）、配置和 IQ/模型；
- `rootfs.img` 包含 `/usr/bin/rk_webrtc` 与 `/etc/init.d/S99webrtc`；
- 上电顺序：`S22 luckfox-kmod` -> `S50 luckfox-usb-gadget` -> `S99uvc` ->
  `S99webrtc`。Go 会等待 UVC 的 control/data socket 出现后自动连接，启动日志写
  `/tmp/rk_webrtc.log`，共享编码日志写 `/tmp/app.log`（前缀 `webrtc share:`）。

板端检查/控制：

```bash
/etc/init.d/S99uvc status
/etc/init.d/S99webrtc status
curl --noproxy '*' http://172.32.0.93:8080/healthz
curl --noproxy '*' http://172.32.0.93:8080/config
```

`S99uvc stop` 只停 UVC 应用（WebRTC 前端会重试等待）；`S99uvc restart` 后
`rk_webrtc` 会自动重新连接并恢复出帧，无需重启 `S99webrtc`。

### 2.2 宿主机 `app.sh` 迭代

```bash
export BOARD_PASSWORD=luckfox
export BOARD_HOST=192.168.10.93     # 网线；USB NCM 时用 172.32.0.93

cd /home/yuan/luckfox-pico
GO=/path/to/go ./project/scripts/debug/app.sh rk_webrtc build
./project/scripts/debug/app.sh rk_webrtc deploy     # /usr/bin/rk_webrtc + /etc/init.d/S99webrtc
./project/scripts/debug/app.sh rk_webrtc run        # 确保 S99uvc 运行，重启 rk_webrtc attach 前端
./project/scripts/debug/app.sh rk_webrtc status
./project/scripts/debug/app.sh rk_webrtc stop       # 只停 rk_webrtc，不动 S99uvc
```

也可以一步 `all`：

```bash
GO=/path/to/go ./project/scripts/debug/app.sh rk_webrtc all
```

- `run` 不再停止 `S99uvc`；如果 `rk_mpi_uvc` 未运行，会先启动 `S99uvc`，再重启
  `/usr/bin/rk_webrtc`（attach 模式，不传 `--stop-uvc`）。
- `stop` 只停止 WebRTC 前端，UVC 摄像头继续工作；需要恢复 WebRTC 时用
  `/etc/init.d/S99webrtc start` 或 `app.sh rk_webrtc run`。
- 如需单独测试 UVC solution 而不启 WebRTC 页面：`/etc/init.d/S99webrtc stop`；
  如需彻底停用进程内 WebRTC 共享服务（释放 VI ch0 给 RVE 统计/效果），见 §4。

### 2.3 同时使用 USB 摄像头与 WebRTC

1. 上电后 UVC gadget 自动切到 `uvc-ncm-adb`，主机出现 `/dev/video0`（rk3xxx UVC
   Camera），同时板端 `/usr/bin/rk_webrtc` 已 attach 共享编码；
2. PC 浏览器打开 `http://192.168.10.93:8080/`（或 `http://172.32.0.93:8080/`）；
3. PC 上用 UVC 抓流（MJPEG/H264/HEVC 均可）：

   ```bash
   ffmpeg -f v4l2 -input_format mjpeg -video_size 1280x720 -framerate 30 \
     -i /dev/video0 -t 5 /tmp/uvc_capture.mjpg
   ffmpeg -f v4l2 -input_format h264 -video_size 1280x720 -framerate 30 \
     -i /dev/video0 -t 5 -c copy /tmp/uvc_capture.h264
   ```

两路可以同时运行；UVC stream on/off 不会打断 WebRTC 浏览器连接。

> **USB UVC 30fps 修复**：`luckfox-usb-gadget.sh` 原先向 configfs
> `dwFrameInterval` 一次写入多行，`f_uvc` 只保留最后一个值，导致 MJPEG/H264 被
> 主机协商成 5fps、HEVC 15fps，并且 UVC 帧率设置会通过共享 ISP 拖慢 WebRTC。
> 现每个分辨率/格式只写 `333333`（30fps），`v4l2-ctl --list-formats-ext` 显示
> MJPEG/H264/HEVC 均为 `0.033s (30.000 fps)`。

## 3. 浏览器页面、分辨率与码率

### 3.1 浏览器访问

```text
http://192.168.10.93:8080/     （有线 eth0）
http://172.32.0.93:8080/       （USB CDC-NCM）
```

- 页面只做 `recvonly` 视频接收，无音频、无麦克风权限；Chrome 在局域网 HTTP
  页面下可直接建立 `RTCPeerConnection`。
- 若 PC 配了 HTTP 代理，确保这两个 IP 直连（或使用 `--no-proxy-server`）。
- 页面顶部可选择分辨率/码率并点击“应用设置”，当前页面会自动重新连接；支持多
  页面/多 PC 同时连接，共享同一路 H.264 track。
- 显示区域保持视频原始宽高比（16:9），不再出现被 `max-height` 单独拉伸的问题。

### 3.2 分辨率/码率参数

默认 `1280×720@30` H.264 Baseline（`profile=66`），默认 CBR `4000 kbps`；
`gop=fps`（约 1 秒一个 IDR）。页面预置均为 16:9（与 SC3336 原生 `2304×1296`
一致，避免整幅 16:9 被压成 4:3）：

| 网页分辨率 | 默认码率 | 说明 |
| --- | --- | --- |
| `640×360` | 1000 kbps | 低带宽/低 CPU |
| `960×540` | 2000 kbps | 中等 |
| `1280×720` | 4000 kbps | 默认，推荐 |
| `1920×1080` | 6000 kbps | 最高，实测可 30fps |

码率下拉框提供 `1000/2000/4000/6000/8000/12000 kbps`，切换分辨率时会自动带出推荐
码率，也可手动修改。命令行/环境变量可设置启动默认值：

```bash
RK_WEBCAM_WIDTH=960 RK_WEBCAM_HEIGHT=540 RK_WEBCAM_FPS=30 RK_WEBCAM_BITRATE=2000 \
  ./project/scripts/debug/app.sh rk_webrtc run

/usr/bin/rk_webrtc --width 1280 --height 720 --fps 30 --bitrate 4000 \
  --socket /tmp/rk_cam_h264.sock --ctl-socket /tmp/rk_cam_h264_ctl.sock --http :8080
```

`--bitrate 0`/未设置时按分辨率取默认值。只改码率时直接 `RK_MPI_VENC_SetChnAttr`
更新 VENC ch1，不中断 VI/ISP，画面无卡顿；改分辨率或帧率时只重建 WebRTC 共享
编码通道（VI ch0 -> VENC ch1），若此时 UVC 未在推流还会同步重置 ISP/3A，避免
VI stream off/on 后 AWB/CCM/LSC 被关掉导致画面发黄；UVC 正在推流时 ISP 由 UVC
保持，无需重置。UVC 主码流 VENC ch0 不受影响。

### 3.3 HTTP 接口与 socket 协议

| 方法与路径 | 说明 |
| --- | --- |
| `GET /` | 返回内置页面（`Cache-Control: no-store`） |
| `GET /healthz` | 返回 `ok frames=<已读取帧数> config=<W>x<H>@<fps> bitrate=<kbps>` |
| `GET /config` | 返回当前 `{width,height,fps,bitrate}` |
| `POST /config` | 请求 `{width,height,fps,bitrate}`；校验 16:9 预置与 200..20000 kbps，通过控制 socket 通知 `rk_mpi_uvc` 原地改码率或重建共享编码，并返回新配置 |
| `POST /offer` | 非 trickle SDP 交换：`{"type":"offer","sdp":"..."}` -> `{"type":"answer","sdp":"..."}` |

共享 socket 协议（`rk_mpi_uvc` 进程内实现）：

- data `/tmp/rk_cam_h264.sock`：`uint32_be length` + Annex-B H.264 access unit；
- control `/tmp/rk_cam_h264_ctl.sock`：文本行 `SET <w> <h> <fps> <kbps>\n` ->
  `OK <w> <h> <fps> <kbps>\n`（也支持 `GET\n`）；`cfg = 1280x720@30/4000` 为默认值。
- `rk_webrtc` 启动时在 data 连接前先发一次 `SET` 同步默认配置；`/config` 变更时
  先控制 `SET` 成功再更新本地状态，若 `rk_mpi_uvc` 未运行则返回 HTTP 502 并提示。
  共享线程收到 `SET` 后：同分辨率/帧率只改码率时原地 `VENC SetChnAttr`；改变分辨率/
  帧率时清理并重建 VI ch0 -> VENC ch1，UVC 空闲时额外做一次 ISP/3A 复位。
- 控制/数据连接在 `S99uvc restart` 后由 Go 客户端自动重试；不依赖重启 `rk_webrtc`。

## 4. 共享管线与资源分配

- **VI**：RV1106 的 `pipe 0` 实际可用通道为 0/1/2（`VI_MAX_PHY_CHN_NUM` 头文件写 6，
  但驱动 `EnableChn` 仅接受 0..2）。分配：ch1 = UVC 主码流，ch2 = NN 人脸检测，
  ch0 = WebRTC 共享码流。
- **VENC/VPSS**：UVC 使用 VPSS grp0 + VENC ch0；WebRTC 使用 VI ch0 直接绑定到
  VENC ch1（不占用 VPSS group，减少拷贝/资源）。UVC 的 OSD/RGN 仍挂在 VENC ch0，
  人脸框可用。
- **动态分辨率与 ISP 3A 保护**：
  - 仅改码率：`RK_MPI_VENC_SetChnAttr(VENC ch1, ...)` 原地更新 RC，不停止 VI ch0，
    ISP/3A 保持连续；
  - 改分辨率/帧率：停止/重建 WebRTC 自己的 VI ch0 -> VENC ch1 通道。若 UVC 当前
    没有推流，停止 VI ch0 会让 ISP 流停止；此时立即调用 `camera_control_stop(0)`
    （RKAIQ ISP deinit/init）和 `camera_control_start()` 复位 3A/IQ，避免出现
    `AWBGAIN/CCM/LSC/GAMMA_OUT = OFF`、画面发黄/发绿；若 UVC 正在推流，VI ch1 保持
    ISP 活跃，则跳过 ISP 复位，避免打断 UVC 主机。实测反复改分辨率/码率后 ISP
    模块仍全部 `ON`，`/tmp/app.log` 不再出现 `ANALYZER: stats/sof disorder`；
  - 这是之前“网页重新应用码率后发黄”的根因：旧实现任何配置变更都直接 stop/start
    VI ch0 且没有复位 ISP，导致 3A/IQ 参数丢失。
- **RVE 统计/实时效果让位**：由于 ch0 被 WebRTC 共享码流占用，WebRTC 前端启用时
  `rve_stats_start` 和 `rve_effect_start` 会被跳过（日志
  `rve effect: skipped while WebRTC share owns VI ch0`），UVC 码流不再叠加 RVE
  直方图统计面板；人脸检测/OSD 不受影响。要单独用 RVE 效果/统计，先在板端
  `touch /tmp/uvc_webrtc_share_disable` 并 `/etc/init.d/S99uvc restart`（启动时跳过
  share 服务，ch0 释放给 RVE；同时可 `/etc/init.d/S99webrtc stop`）；恢复时删除该
  文件再重启 S99uvc/S99webrtc。仅停 `S99webrtc` 不会释放 share 服务占用的 ch0。
- **UVC stop/start 协调**：共享编码活跃时 `UVCProcess::stopVi()` 不关闭 VI device，
  `uvc_control_streamoff()` 也跳过 ISP 3A 重置，因此主机 STREAMON/OFF 只影响
  ch1/VPSS0/VENC0，不会打断 WebRTC ch0/VENC1；共享编码停止/重启时由 Go 自动重连。
- **生命周期**：`rk_mpi_uvc` 退出时先停 UVC 流，再 `uvc_share_stop()` 停止共享编码
  线程/关闭 VI/VENC，随后清理 ISP/AIQ 和 `RK_MPI_SYS_Exit()`。不要在 UVC 运行时
  手动 `kill -9 rk_mpi_uvc`。

## 5. 实测数据（2026-12-24，Chrome 156.0.8078.159）

环境：RV1106 Pro Max / SC3336 / Buildroot，eth0 主机 `192.168.10.10`、板端
`192.168.10.93`；USB CDC-NCM `172.32.0.93`。

| 项目 | 结果 |
| --- | --- |
| 开机自启 | `S99uvc` + `S99webrtc` 均自动启动；`/tmp/rk_webrtc.log` 显示 `share data connected`，`/tmp/app.log` 显示 `webrtc share: pipeline started 1280x720@30 ... VI chn=0 VPSS grp=1 VENC chn=1` |
| WebRTC 默认 1280×720@30 | Chrome `connected`，`video 1280×720`，页面显示 `683.6×384.5`（16:9），30fps，`packetsLost=0` |
| WebRTC 640×360@30 / 1000 kbps | 网页点击“应用设置”后自动重连，`video 640×360`，30fps，`packetsLost=0`；再切回 1280×720/4000 正常 |
| USB UVC 抓流 | `v4l2-ctl` 显示 MJPEG/H264/HEVC 1280×720 均 `30.000 fps`；主机 ffmpeg 抓 1280×720 MJPEG 5.06s 得 152 帧（30fps） |
| UVC + WebRTC 同时 | 主机 1280×720 MJPEG 抓流 30fps 期间，WebRTC `/healthz` 帧计数仍约 30fps 增长；连续做 MJPEG/H264 5 轮 STREAMON/OFF，WebRTC 日志始终 30.0fps，无 kernel oops |
| 动态配置并发 | UVC 主机抓流期间 `POST /config` 切 640×360/1000 再回 1280×720/4000，两路均正常出流 |
| `S99uvc restart` | `S99webrtc` 不重启，Go 自动重试 control/data socket 并重新建立 1280×720@30 共享管线（约 4 秒内恢复），无 oops |
| 配置变更与 ISP | 同分辨率改码率 4000->8000 原地生效，帧计数连续增长无停顿；分辨率 1280x720 -> 640x360 -> 1920x1080 -> 1280x720 每次都自动复位 ISP，帧率恢复 30fps，`/proc/rkisp-vir0` 的 `AWBGAIN/CCM/LSC/GAMMA_OUT` 全部 `ON`，无 `ANALYZER` disorder |
| 并发时改配置 | UVC 主机抓 1280x720 MJPEG 6s 得 183 帧（约 30fps）期间，网页先切 640x360/1000 再切 1280x720/8000，UVC 抓流不中断，WebRTC 仍 30fps，日志显示 UVC 活跃时跳过 ISP 复位 |
| 编码 SPS | `67 42 c0 28`（Baseline，level 4.0）；SDP 回显协商的 `42e01f`，Chrome 以码流 SPS 为准 |
| 调试日志 | `/tmp/app.log` 中 `webrtc share: ... frames, 30.0 fps`、`config ...`、`pipeline started`；`/tmp/rk_webrtc.log` 中 `share data connected`、`h264 frame ...` |

## 6. 已知限制与排错

- **VI 只有 0/1/2 三个有效通道**：UVC ch1 + NN ch2 已占用 1/2，WebRTC 共享码流
  使用 ch0；因此 share 服务启用时 UVC 的 RVE 统计/实时效果被跳过，人脸检测与 OSD
  人脸框仍正常。若要使用 RVE 实时效果演示：`touch /tmp/uvc_webrtc_share_disable`，
  执行 `/etc/init.d/S99webrtc stop` 和 `/etc/init.d/S99uvc restart`；恢复时删除
  该文件并重启两个服务。
- **为什么 WebRTC 用 H.264 而不是 H.265**：板端 VI/VENC 支持 H.265，UVC 也输出
  H265；但桌面 Chrome 的 `RTCRtpReceiver` WebRTC 能力为 VP8/VP9/H264/AV1，不含
  H265/HEVC，Pion 无法与 Chrome 协商 H265。H.264 Baseline 兼容性最好。
- **16:9 与 4:3**：SC3336 原始输出 `2304×1296`，当前驱动只有 2304×1296@30/25
  两个模式，没有 4:3 profile；直接输出 640×480 会把 16:9 压扁。WebRTC 页面只提供
  16:9 预置；需要 4:3 应在 VI/VPSS 裁切（当前未实现）。
- **没有画面/一直连接中**：
  1. 板端 `/etc/init.d/S99uvc status`、`/etc/init.d/S99webrtc status`、`ps`；
  2. `wget -qO- http://127.0.0.1:8080/healthz` 的 `frames` 是否增长，`/config` 是否
     返回预期配置；
  3. `grep -a 'webrtc share' /tmp/app.log | tail` 看共享管线是否 `pipeline started`，
     `tail /tmp/rk_webrtc.log` 看 `share control/data` 是否连接；
  4. 检查 `/tmp/rk_cam_h264.sock`、`/tmp/rk_cam_h264_ctl.sock` 是否存在；
  5. 检查 PC 代理、浏览器是否直连 `192.168.10.93`/`172.32.0.93`。
- **网页重新应用码率/分辨率后画面发黄**：旧实现配置变化会直接停/启 VI ch0 而不
  重置 ISP，导致 `AWBGAIN/CCM/LSC/GAMMA_OUT` 等被关掉，日志有
  `ANALYZER: stats/sof disorder`。现只改码率走 `VENC SetChnAttr` 原地更新；改分辨率
  时若 UVC 空闲会 `camera_control_stop/start` 复位 ISP/3A（UVC 活跃则跳过）。若仍
  看到发黄，先 `cat /proc/rkisp-vir0 | grep -E 'AWBGAIN|CCM|LSC|GAMMA_OUT'` 确认是否
  全部 `ON`，再 `/etc/init.d/S99uvc restart`。
- **USB UVC 只有 5/15fps**：检查 `/etc/init.d/S99uvc status` 所用
  `/usr/sbin/luckfox-usb-gadget.sh` 是否把 `dwFrameInterval` 写成单值 `333333`；
  多行写入只会保留最后一行（2000000=5fps，666666=15fps）。
- **想回到纯 RVE/UVC 演示**：`touch /tmp/uvc_webrtc_share_disable` 后重启
  `S99uvc`（并停止 `S99webrtc`）可释放 VI ch0 给 RVE 统计/效果使用；`/tmp` 是
  tmpfs，重启板子自动恢复 WebRTC 共享服务。
- **完整复位/异常清理**：优先 `/etc/init.d/S99uvc restart` /
  `/etc/init.d/S99webrtc restart`；不要用 `kill -9 rk_mpi_uvc`，避免留下
  VI/MPP/ISP 半初始化状态。

返回 [专题研究](README.md) · [文档首页](../README.md)。
