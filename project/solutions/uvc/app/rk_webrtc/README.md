# rk_webrtc（UVC solution 内置 WebRTC 前端）

UVC solution 自带的小型 WebRTC 前端：Go/Pion 静态 ARMv7 二进制，内置浏览器页面。
Chrome 打开 `http://192.168.10.93:8080/`（eth0）或 `http://172.32.0.93:8080/`
（USB CDC-NCM）即可接收实时 H.264，并与 USB UVC 摄像头**同时使用**。

摄像头编码共享在 `rk_mpi_uvc` 进程内：
- `uvc_share.cpp` 启动 `webrtc share` 线程，使用 VI ch0 直连 VENC ch1，
  数据 socket `/tmp/rk_cam_h264.sock`，控制 socket `/tmp/rk_cam_h264_ctl.sock`；
- UVC 主码流继续使用 VI ch1 / VPSS grp0 / VENC ch0，NN 人脸检测使用 VI ch2；
- 只改码率通过 `VENC SetChnAttr` 原地生效，不中断 VI/ISP；改分辨率会重启共享
  通道，若 UVC 空闲则复位 ISP/3A，避免画面发黄（UVC 活跃时跳过，避免打断抓流）；
- `rk_webrtc` 只做 HTTP + Pion WebRTC，attach 上面的数据/控制 socket，不再启动或
  停止 `rk_mpi_uvc` 子进程。

## 构建与开机自启

`firmware` 阶段由 `project/solutions/uvc/hooks/pre-oem.sh` 自动编译并安装到 rootfs
`/usr/bin/rk_webrtc`（需 Go 1.24+，可 `PATH=/path/to/go/bin:$PATH` 或
`RK_WEBRTC_GO=/path/to/go` 后运行 `./build.sh ...`）。
rootfs overlay 的 `/etc/init.d/S99webrtc` 开机自动启动，日志在 `/tmp/rk_webrtc.log`；
共享编码日志在 `/tmp/app.log`（`webrtc share:` 前缀）。

迭代开发：

```bash
export BOARD_PASSWORD=luckfox
export BOARD_HOST=192.168.10.93

cd /home/yuan/luckfox-pico
GO=/path/to/go ./project/scripts/debug/app.sh rk_webrtc build
./project/scripts/debug/app.sh rk_webrtc deploy
./project/scripts/debug/app.sh rk_webrtc run     # 确保 S99uvc 运行并重启 attach 前端
./project/scripts/debug/app.sh rk_webrtc status
./project/scripts/debug/app.sh rk_webrtc stop    # 只停 rk_webrtc，UVC 继续运行
```

## 页面与参数

- 默认 `1280x720@30` H.264 Baseline，4000 kbps；页面顶部可选 16:9 分辨率
  `640x360` / `960x540` / `1280x720` / `1920x1080` 和码率
  `1000/2000/4000/6000/8000/12000 kbps`，点击“应用设置”后页面自动重连：只改码率
  不打断 VI/ISP，改分辨率仅重启 WebRTC 共享通道，不影响正在抓流的 USB UVC 主机；
- 启动默认值也可命令行/环境变量指定：

  ```bash
  /usr/bin/rk_webrtc --width 1280 --height 720 --fps 30 --bitrate 4000 \
    --socket /tmp/rk_cam_h264.sock --ctl-socket /tmp/rk_cam_h264_ctl.sock
  ```

- HTTP 接口：`GET /`、`GET /healthz`（`ok frames=N config=WxH@fps bitrate=...`）、
  `GET /config`、`POST /config`、`POST /offer`（非 trickle SDP 交换）。

## 注意

- `S99uvc` 与 `S99webrtc` 均开机自启；`S99uvc restart` 时 Go 会自动重连共享
  socket，无需重启 `S99webrtc`。
- 由于 RV1106 VI 实际只有 0/1/2 三个通道，WebRTC 共享服务占用 ch0 时 UVC 的 RVE
  统计/实时效果会被跳过（人脸检测/OSD 仍正常）；要使用 RVE 效果请
  `touch /tmp/uvc_webrtc_share_disable` 并重启 S99uvc（同时可停 S99webrtc），
  恢复时删除该文件并重启服务。
- USB UVC gadget 的 `dwFrameInterval` 已改为单值 `333333`（30fps）；旧的多行写法
  会被 `f_uvc` 取最后一行（MJPEG/H264 5fps、HEVC 15fps）并连带拖慢共享 ISP 帧率。
- 信令是明文 HTTP、无鉴权，仅用于可信局域网；无音频、无 TURN/公网穿透。
- 完整架构、控制协议、实测数据与排错见
  [WebRTC 浏览器实时摄像头](../../../../../docs/topics/webrtc-camera.md)。
