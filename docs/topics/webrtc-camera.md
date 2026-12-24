# WebRTC 浏览器实时摄像头（`rk_webrtc`）

> **这篇讲什么**：在 RV1106 板端部署一个很小的 WebRTC 后端，PC 上的 Chrome 直接打开
> `http://172.32.0.93:8080/` 就能接收实时摄像头画面。包括架构、构建部署、板端启停、
> 浏览器/信令交互、参数、实测数据、已知限制和排错。
> 硬件/编码链路见 [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)，UVC 主程序
> 说明见 [UVC 应用试跑指南](uvc-app.md)。

## 1. 方案概览

目标是在**不改基础固件 rootfs 内置应用**、不引入 GStreamer/libnice/libsrtp 等
Buildroot 依赖的前提下，让普通 PC Chrome 直接看板端摄像头：

```text
SC3336 -> ISP/RKAIQ -> VI(ch1) -> VPSS -> VENC(H.264)      板端 rk_mpi_uvc --tap
                                              |
                                              | Unix socket /tmp/rk_cam_h264.sock
                                              | [4B BE len][Annex-B H.264 AU]
                                              v
                                        rk_webrtc (Go/Pion)
                                              |
                         HTTP :8080 (index.html / offer / healthz)
                                              |
                                        DTLS-SRTP / RTP H.264
                                              v
                                     PC Chrome <video> 实时播放
```

- **`rk_mpi_uvc --tap`**：复用 UVC solution 里已有的 ISP/VI/VPSS/VENC 配置与
  `uvc_mpi_vi/vpss/venc` 封装，只跑编码管线，不启用 UVC gadget 事件循环，也不要求
  USB host `STREAMON`。它把编码后的 H.264 access unit 按大端 4 字节长度前缀写入
  Unix domain socket。
- **`rk_webrtc`**：单个 Go 二进制（`CGO_ENABLED=0`，ARMv7 静态链接），内置 HTML 页面。
  用 Pion WebRTC v4 完成 SDP/ICE/DTLS-SRTP/RTP，HTTP 提供页面、`/offer` 信令和
  `/healthz`。它启动并看护一个 `rk_mpi_uvc --tap` 子进程；子进程异常退出时自动重启。
- 摄像头同一时刻只能由一个管线占用：服务启动时可用 `--stop-uvc` 先停
  `/etc/init.d/S99uvc`。默认 `app.sh rk_webrtc run` 会带 `--stop-uvc`。
- 本方案**不依赖** GStreamer、libnice、libsrtp 或 Buildroot 新增包；Go 二进制约
  11 MB，部署在 rootfs `/usr/bin/rk_webrtc`（`/oem` 仅约 3 MB 余量，放不下）。

## 2. 代码位置

| 路径 | 作用 |
| --- | --- |
| `project/app/rk_webrtc/main.go` | Go 服务：HTTP `/`、`/healthz`、`/offer`，Pion 推流，tap 子进程看护，H.264 SPS/PPS 缓存 |
| `project/app/rk_webrtc/index.html` | 内置 Chrome 页面：`recvonly` offer、等待 ICE、POST `/offer`、断线自动重连 |
| `project/app/rk_webrtc/Makefile` | 交叉编译静态 ARMv7 二进制到 `output/out/apps/rk_webrtc/bin/rk_webrtc` |
| `project/solutions/uvc/app/uvc_app/uvc/uvc_tap.cpp` | UVC 应用的 `--tap` 模式，输出长度前缀 H.264 |
| `project/scripts/debug/app.sh` | `rk_webrtc` 的 `build`/`deploy`/`run`/`stop`/`status` 入口 |
| `docs/topics/webrtc-camera.md` | 本文 |

`uvc_mpi_venc.cpp` 顺带修正了 `uvc_venc_config()` 的错误码传递和空 change
配置的返回值：之前成功路径依赖未初始化的返回码/未向上传递错误，`--tap` 首次启动
会误报 `venc config failed 0xffffffff`；修正后 UVC 正常路径与 tap 路径都能正确
判断 `RK_MPI_VENC_CreateChn` 等调用结果。

## 3. 构建、部署与运行

### 3.1 宿主机准备

需要 Go 1.24+（本文用 Go 1.27.5 验证，`go.mod` 声明 `go 1.24.0`）；首次构建可从网络拉取
`github.com/pion/webrtc/v4` 模块。若 Go 不在 PATH：

```bash
# 示例：把 Go 工具链放到 /tmp/opencode/go
export PATH=/tmp/opencode/go/bin:$PATH
export BOARD_PASSWORD=luckfox

cd /home/yuan/luckfox-pico
./project/scripts/debug/app.sh rk_webrtc build
./project/scripts/debug/app.sh rk_webrtc deploy
./project/scripts/debug/app.sh rk_webrtc run
```

也可以一步构建+部署+运行：

```bash
GO=/path/to/go ./project/scripts/debug/app.sh rk_webrtc all
```

- `build`：执行 `GOOS=linux GOARCH=arm GOARM=7 CGO_ENABLED=0` 编译，产物在
  `output/out/apps/rk_webrtc/bin/rk_webrtc`。
- `deploy`：rsync 到板端 **rootfs** `/usr/bin/rk_webrtc`（不是 `/oem/usr`），
  写入 rootfs 后掉电/重启仍存在。
- `run`：在板端启动 `/usr/bin/rk_webrtc --stop-uvc`，日志写入 `/tmp/rk_webrtc.log`，
  tap 子进程日志写入 `/tmp/rk_webrtc_tap.log`，PID 记录在 `/tmp/rk_webrtc.pid`。
  它会先停掉 `S99uvc` 释放摄像头；如果旧 `rk_webrtc`/tap 还在，会先优雅终止。
- `stop`：优雅停止 `rk_webrtc` 和它的 tap 子进程；**不会自动重新启动 `S99uvc`**，
  需要恢复 UVC 时再执行 `/etc/init.d/S99uvc start`。
- `status`：打印进程、tap socket、`/tmp/rk_webrtc.log` 和 `/tmp/rk_webrtc_tap.log`。

板端的手动等价命令：

```bash
# 板端 root shell
/etc/init.d/S99uvc stop
/usr/bin/rk_webrtc --stop-uvc >/tmp/rk_webrtc.log 2>&1 &
# 停止：kill $(cat /tmp/rk_webrtc.pid)  或 killall rk_webrtc（先优雅 SIGTERM）
# 恢复 UVC：/etc/init.d/S99uvc start
```

> 开机默认仍由 `/etc/init.d/S99uvc` 启动 UVC solution（基础 BSP 不自动启动用户
> 应用）。重启后要使用 WebRTC 时重新执行 `./project/scripts/debug/app.sh rk_webrtc run`
> 或板端手动启动；两者互斥，不要同时开。

### 3.2 分辨率/帧率参数

默认 `640×480@30` H.264 Baseline（`profile=66`），`gop=fps`（约 1 秒一个 IDR），
码率按分辨率自动设置：640p 级 `2000 kbps`、720p `4000 kbps`、1080p `6000 kbps`。

```bash
# 通过 app.sh 本地环境变量传给板端命令行
RK_WEBCAM_WIDTH=1280 RK_WEBCAM_HEIGHT=720 RK_WEBCAM_FPS=30 \
  ./project/scripts/debug/app.sh rk_webrtc run
```

也可以直接给板端程序传参或环境变量：

```bash
/usr/bin/rk_webrtc --width 1280 --height 720 --fps 30 --stop-uvc
RK_WEBCAM_WIDTH=1280 RK_WEBCAM_HEIGHT=720 RK_WEBCAM_FPS=30 /usr/bin/rk_webrtc --stop-uvc
/usr/bin/rk_webrtc --http :8081 --stop-uvc          # 改 HTTP 端口
/usr/bin/rk_webrtc --socket /tmp/cam.sock --width 640 --height 480 --fps 30
```

注意分辨率需要满足 VENC/VI 对齐（宽度 16 对齐、高度 2 对齐），建议使用常见
`640×480`、`1280×720`、`1920×1080`。实测 `640×480@30` 与 `1280×720@30` 在 Chrome
均可 30fps 接收；真实场景默认推荐 640×480，CPU/带宽余量更大。

### 3.3 浏览器访问

PC 与板子在同一网络（USB CDC-NCM 时 PC 侧 `172.32.0.50/24`、板侧
`172.32.0.93/24`；有线 `eth0` 板侧 `192.168.10.93/24`）：

1. 确认服务启动：`curl --noproxy '*' http://172.32.0.93:8080/healthz`；
2. 用 Chrome 打开 **`http://172.32.0.93:8080/`**（或 `http://192.168.10.93:8080/`）；
3. 页面状态变为 `已连接，正在接收视频`，`<video>` 直接播放。

说明：

- 页面只做 `recvonly` 视频接收，不需要麦克风/摄像头权限；Chrome 在局域网 IP 的
  HTTP 页面下实测可以建立 `RTCPeerConnection`（不需要 HTTPS）。
- 若系统设置了 HTTP 代理，确保 `172.32.0.93`/`192.168.10.93` 走直连（或浏览器
  启动参数 `--no-proxy-server`）。
- 页面每 3 秒自动重连失败/断开的连接；点击“重新连接”按钮或视频区域也可立即重试。
- 多个浏览器页签/PC 可以同时打开：服务端只有一个编码器和一条 `TrackLocalStaticSample`，
  会把同一路由广播给所有 PeerConnection；实测两个 Chrome 页签同时 640×480@30fps。

### 3.4 HTTP/信令接口

| 方法与路径 | 说明 |
| --- | --- |
| `GET /` | 返回内置 `index.html`（`Cache-Control: no-store`） |
| `GET /healthz` | 返回 `ok frames=<tap 已读取帧数>`，用于判断编码/子进程是否在出帧 |
| `POST /offer` | 请求体为浏览器 `setLocalDescription` 后的 JSON `{type:"offer", sdp:"..."}`；服务端等待 ICE gather（最多 3 秒）后返回 `{type:"answer", sdp:"..."}` |

实现要点：

- 非 trickle：`index.html` 等 ICE gathering 完成（最多 2 秒）再 POST `/offer`；服务端
  `SetLocalDescription` 后等待 `GatheringCompletePromise`（最多 3 秒）一次性返回
  answer。局域网内不需要 STUN/TURN，Chrome 的 `.local` mDNS candidate 由 Pion 解析。
- 媒体是标准 DTLS-SRTP 加密的 H.264 RTP；**信令 HTTP 明文、无鉴权**，只应在可信局域网
  使用，不要直接暴露到公网。
- H.264 RTP 打包由 Pion `TrackLocalStaticSample` 完成；服务端缓存最近一次 SPS/PPS，
  在每个 IDR 帧前若缺少参数集会自动补发，保证新加入或重连的浏览器能独立解码。

## 4. 编码 tap 细节

`rk_mpi_uvc --tap [--tap-socket PATH]` 的行为：

- 不初始化 configfs/UVC gadget、不进入 UVC 事件循环；在 `main` 中提前走独立分支：
  加载 `/tmp/rkuvc.ini`（不存在则从 `/oem/usr/share/rkuvc.ini` 复制）、初始化
  `rk_param`、`camera_control_init()`、`RK_MPI_SYS_Init()`，再进入 `uvc_tap_run()`。
- 读取 `/oem/usr/share/uvc_mpi_cfg.conf` 的 VI/VPSS/VENC 默认项，但强制：
  `fcc=H264`、`nn_enable=0`、`rve_stats_enable=0`、`rve_effect=off`、`osd_cfg.enable=0`；
  VI 使用 `dev_id=0/channel_id=1`，VPSS `group_id=0/channel_id=0`，VENC channel 0；
  绑定顺序 `VI -> VPSS -> VENC`，全部零拷贝绑定。
- tap 监听 Unix socket，等待一个客户端连接后才启动编码管线；客户端断开后停止并
  销毁 VI/VPSS/VENC、去初始化 ISP/RKAIQ、删除 socket。Go 服务看护进程会在异常断开后
  1 秒重试启动（先清理残留 socket），浏览器侧连接无需断开。
- tap socket 协议：每个帧包为 `uint32_be length` + `Annex-B H.264` 字节流；编码器
  默认按帧率 30 产生 IDR 间隔 30 帧；`uvc_mpi_venc.cpp` 的 `MmzFlushCache` 缓存同步
  在读取 VENC packet 前执行。
- 默认 `S99uvc` 启动的是普通 UVC 模式，不传 `--tap`，完全不影响原有 UVC 功能。
- RVE/OSD/人脸检测不接入此 WebRTC tap：当前目标是浏览器实时 H.264 预览，tap 主动关闭
  NN/OSD/RVE 以降低单核 A7 负载并减少首帧延迟；如果需要叠加效果，可以在后续单独
  为 tap 加 RVE 配置，但要重新做性能预算。

## 5. 实测数据（2026-12-24，Chrome 156.0.8078.159）

环境：RV1106 Pro Max / SC3336 / USB CDC-NCM `172.32.0.93`，PC 侧 `172.32.0.50`；
主机用无头 Chromium 通过 CDP 打开 `http://172.32.0.93:8080/`，`--no-proxy-server`。

| 项目 | 结果 |
| --- | --- |
| 默认 640×480@30 | `pc.connectionState=connected`，`video 640×480`，`framesPerSecond=30`，`framesDecoded` 约 145–160/5s，`packetsLost=0`，`jitter` 约 2–3 ms，`video.currentTime` 约 4.8 s/6 s |
| 1280×720@30 | `video 1280×720`，`framesPerSecond=30`，`framesDecoded` 约 157/5s，`packetsLost=0`，`keyFramesDecoded=6` |
| 双客户端 | 两个 Chrome 页签同时连接均 640×480@30、丢包 0，服务端同一 H.264 track 广播 |
| 板端资源（双客户端） | `rk_webrtc` 约 9% CPU、RSS 约 16.6 MB；`rk_mpi_uvc --tap` 约 9% CPU；单核空闲约 72% |
| tap 异常重启 | 强停 tap 子进程后约 3 秒内 Go 服务重新拉起源码管线，新页签继续 30fps 解码 |
| 编码 SPS | `67 42 c0 28`（Baseline，level 4.0）；Chrome 可正常解码；SDP 中 Pion 回显浏览器协商的 `42e01f`，浏览器以码流 SPS 为准 |
| 编码码率 | 640×480 配置 CBR 2000 kbps，dmesg `MPP_ENC_SET_RC_CFG bps 2000000` |

补充：`/tmp/rk_webrtc.log` 每 150 帧打印 `h264 frame <n> len=<bytes>`；首次连接
`ice state: connected`、`peer state: connected`、`offer answered (640x480@30)` 正常。
停止服务后 `tap socket closed` 与子进程清理日志正常，无 RVE timeout；`/oem` 不被占用。

## 6. 已知限制与排错

- **摄像头互斥**：`rk_webrtc --stop-uvc` 会停 `S99uvc` 并切到 `ncm-adb` 网络/ADB；
  WebRTC 运行期间不要同时启动 UVC 推流。`S99uvc` 的 `status` 用 `pidof rk_mpi_uvc`
  判断，看到处于 `--tap` 状态的子进程时可能显示 running，这是误报；以
  `ps | grep 'rk_mpi_uvc --tap'` 为准。停止 WebRTC 后再用 `/etc/init.d/S99uvc start`
  恢复 UVC。
- **为什么 WebRTC 默认用 H.264 而不是 H.265**：板端 VI/VENC 本身支持 H.265，UVC 也
  可以输出 H265，但当前目标接收端是桌面 Chrome；Chrome 的 `RTCRtpReceiver`
  WebRTC 视频能力只有 VP8/VP9/H264/AV1，不包含 H265/HEVC，Pion 无法与 Chrome 协商
  H265。若强行使用 H265，浏览器端会因没有共同 codec 而无法建立视频轨。H264 Baseline
  兼容性最好，640×480@30 在 2 Mbps 下已足够；以后若要 H265，需要接收端支持 HEVC
  的 WebRTC（例如部分 Safari/原生播放器）并在 Pion MediaEngine/payloader 中启用 H265。
- **画面比例与底部绿色块**：页面用 `max-width`/`max-height` 配合 auto 尺寸缩放，
  保持摄像头原始宽高比（640×480 显示为 4:3，不再被 `max-height` 单独拉伸）；H264
  路径修复了 `splitAnnexB` 漏掉每个 access unit 最后 2 字节的问题，运动画面不再出现
  `16×16` 绿色解码错误块。
- **只支持 HTTP 局域网直连**：没有 TURN/公网穿透、没有信令鉴权，也不含音频；跨网段/
  NAT 场景需要自行增加 STUN/TURN 和安全信令。
- **浏览器兼容性**：只在 Chrome 156 桌面版验证；Firefox/Safari/移动端未验证。
- **页面无画面/一直连接中**：
  1. `board：./project/scripts/debug/app.sh rk_webrtc status` 或板端
     `tail -n 50 /tmp/rk_webrtc.log`、`tail -n 50 /tmp/rk_webrtc_tap.log`；
  2. `curl --noproxy '*' http://172.32.0.93:8080/healthz` 的 `frames` 是否增长；
  3. 检查 PC 是否走了代理、PC 能否 `ping 172.32.0.93`、USB NCM 是否拿到
     `172.32.0.50/24`；
  4. 检查 `rk_mpi_uvc` 是否被其他程序占用：`S99uvc` 未停掉、或残留 `--tap` 子进程；
     `./project/scripts/debug/app.sh rk_webrtc stop` 后再 `run`；
  5. 如果日志有 `can't load library 'librkaiq.so'`，确认 `/oem/usr/lib` 存在且启动
     环境包含 `HOME=/oem`、`LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib`；
     `rk_webrtc` 会为子进程自动注入这些环境变量。
- **8080 被占用**：用 `--http :8081` 启动，或用 `--http` 改端口并访问对应 URL。
- **想回到 UVC**：`./project/scripts/debug/app.sh rk_webrtc stop && ssh root@172.32.0.93
  /etc/init.d/S99uvc start`。
- **不要用 `kill -9 rk_mpi_uvc`** 清理异常进程：优先 `app.sh rk_webrtc stop`/SIGTERM；
  若确实残留，先 `killall rk_webrtc` 让看护停止，再对 `rk_mpi_uvc --tap` 发 TERM，
  确认退出后必要时重启 `S99uvc`。

返回 [专题研究](README.md) · [文档首页](../README.md)。
