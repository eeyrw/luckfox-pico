# rk_webrtc

板端小型 WebRTC 摄像头后端：Go/Pion 静态 ARMv7 二进制，内置浏览器页面；PC 上
Chrome 直接打开 `http://172.32.0.93:8080/` 即可接收 RV1106 摄像头的实时 H.264
画面（DTLS-SRTP / RTP）。不需要 GStreamer/libnice/Buildroot 新增库。

编码来源是 UVC solution 的 `rk_mpi_uvc --tap`：不启用 UVC gadget，复用现有
ISP -> VI -> VPSS -> VENC 配置把 Annex-B H.264 写入 `/tmp/rk_cam_h264.sock`；
`rk_webrtc` 读取并缓存 SPS/PPS、补发到每个 IDR 前，再通过 Pion 推给所有浏览器。

## 构建与部署

需要 Go 1.24+（`CGO_ENABLED=0` 交叉编译）。`rk_webrtc` 是独立用户应用，不打包进
基础 firmware；二进制约 11 MB，部署到 rootfs `/usr/bin/rk_webrtc`（`/oem` 余量太小）：

```bash
export BOARD_PASSWORD=luckfox
export PATH=/path/to/go/bin:$PATH

cd /home/yuan/luckfox-pico
./project/scripts/debug/app.sh rk_webrtc build
./project/scripts/debug/app.sh rk_webrtc deploy
./project/scripts/debug/app.sh rk_webrtc run     # 停 S99uvc，启动 tap + WebRTC :8080
./project/scripts/debug/app.sh rk_webrtc status
```

停止后恢复 UVC：

```bash
./project/scripts/debug/app.sh rk_webrtc stop
ssh root@172.32.0.93 /etc/init.d/S99uvc start
```

也可以不走脚本在板端直接运行：

```bash
/usr/bin/rk_webrtc --stop-uvc >/tmp/rk_webrtc.log 2>&1 &
```

## 访问与参数

- 浏览器：`http://172.32.0.93:8080/`（USB CDC-NCM）或
  `http://192.168.10.93:8080/`（eth0）；健康检查
  `curl --noproxy '*' http://172.32.0.93:8080/healthz`。
- 默认 `1280x720@30` H.264 Baseline，GOP=fps，默认码率 4000 kbps；页面顶部可直接
  选择分辨率（`640x360`/`960x540`/`1280x720`/`1920x1080`，全部 16:9）和码率
  （1000/2000/4000/6000/8000/12000 kbps），点击“应用设置”重启编码管线并自动重连；
- 默认参数与命令行/环境变量覆盖：

  ```bash
  RK_WEBCAM_WIDTH=960 RK_WEBCAM_HEIGHT=540 RK_WEBCAM_FPS=30 RK_WEBCAM_BITRATE=2000 \
    ./project/scripts/debug/app.sh rk_webrtc run
  /usr/bin/rk_webrtc --width 1280 --height 720 --fps 30 --bitrate 4000 --stop-uvc
  ```

- 常用参数：`--http :8080`、`--socket /tmp/rk_cam_h264.sock`、
  `--tap-bin /oem/usr/bin/rk_mpi_uvc`、`--tap-log /tmp/rk_webrtc_tap.log`、
  `--width/--height/--fps/--bitrate`、`--stop-uvc`；对应环境变量 `RK_WEBCAM_HTTP`、
  `RK_WEBCAM_SOCKET`、`RK_WEBCAM_WIDTH/HEIGHT/FPS/BITRATE`、`RK_WEBCAM_TAP_BIN`、
  `RK_WEBCAM_TAP_LOG`、`RK_WEBCAM_STOP_UVC`。
- HTTP 接口：`GET /`（内置页面）、`GET /healthz`（`ok frames=N config=WxH@fps ...`）、
  `GET /config`、`POST /config`（`{width,height,fps,bitrate}`，动态重启 tap）、
  `POST /offer`（非 trickle SDP 交换，请求/响应均为
  `{"type":"offer|answer","sdp":"..."}`）。

## 注意

- 摄像头同一时刻只能给一个管线：`rk_webrtc` 运行前必须停 `S99uvc`；
  `--stop-uvc` 会自动执行 `/etc/init.d/S99uvc stop`。运行期间 `S99uvc status`
  可能因为看到 `rk_mpi_uvc --tap` 而误报 running，以进程列表为准。
- 服务看护 tap 子进程：子进程退出/断开后约 1 秒自动重启；停止服务用 SIGTERM
  （`app.sh rk_webrtc stop`），不要 `kill -9 rk_mpi_uvc`。
- 信令是明文 HTTP、无鉴权，仅用于可信局域网；无音频、无 TURN/公网穿透；
  多个 Chrome 页签可同时接收同一路 H.264。
- SC3336 原始画面是 16:9（2304×1296），WebRTC 只提供 16:9 预置，避免整幅画面被
  压成 4:3；需要 4:3/其他构图要在 VI/VPSS 裁切。
- 完整架构、实测数据、已知限制与排错见
  [WebRTC 浏览器实时摄像头](../../../docs/topics/webrtc-camera.md)。
