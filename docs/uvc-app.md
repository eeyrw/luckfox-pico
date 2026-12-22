# `uvc_app_tiny` 运行与验证指南

当前硬件为 RV1106 + SC3336 摄像头（ISP 走 RKAIQ/VI/VPSS/VENC），板子按普通 Linux SBC
使用：基础系统不自启应用，`uvc_app_tiny` 只暴露 MJPEG/H264/H265（480p/720p/1080p@30）。

- 编译、部署、启停命令见 [applications.md](applications.md#1-构建与部署)；
- 摄像头数据流、ISP/HDR、SC3336、增益/曝光和 MPP 能力见
  [camera-isp-mpp-notes.md](camera-isp-mpp-notes.md)；
- 历史踩坑与根因见 [pitfalls.md](pitfalls.md)。

## 1. 连接与 USB gadget 行为

- `eth0`：板端 `192.168.10.93/24`，PC 直连侧可用 `192.168.10.10/24`；
- USB CDC-NCM：板端 `172.32.0.93`，运行 UVC 时与 USB 摄像头共存；
- root 密码 `luckfox`。

`RkLunch.sh` 写入 `/tmp/.usb_config`（`usb_uvc_en` + `usb_ncm_en`）后重启
`S50usbdevice`，不移动 `S50usbdevice` 本体：

- 复合设备同时包含 UVC + CDC-NCM，`usb0` 保持 `172.32.0.93`；
- 运行期间临时停用 `S99usb0config` 避免重复重启 gadget；
- 停止脚本清除 `/tmp/.usb_config`，恢复默认 CDC-NCM + ADB；
- UVC 只创建单个 function `uvc.gs6`（RV1106 UDC 端点有限）；
- 不暴露 YUYV，只暴露 MJPEG/H264/H265，`streaming_maxpacket=3072`；
- H264/H265 走硬件 VENC（frame-based f1/f2），`uvc_mpi_cfg.conf` 设置 `fps: 30:30`。

## 2. 主机侧验证

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats-ext   # 应为 MJPEG/H264/H265，无 YUYV

# 抓 5s MJPEG 验证完整链路
ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 30 \
  -i /dev/video0 -t 5 -f null -benchmark -

# 预览
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/video0
```

正常时 `/dev/video0` 显示 `rk3xxx: UVC Camera`，USB 网卡仍在且可 `ping 172.32.0.93`。

## 3. 帧率低 / 卡顿

已确认 ISP 链路正常：SC3336 输出 `2304x1296@30`，MIPI 2-lane 约 510Mbps，RKAIQ 加载
`sc3336_CMK-OT2119-PC1_30IRC-F16.json`，实测 640x480 MJPEG 30fps（5s/150 帧）。

历史卡顿来自 UVC 带宽与格式：

- 旧 `streaming_maxpacket=1024` 限制 USB2 等时带宽；
- 暴露 YUYV 后主机选中 raw 格式会受带宽限制掉帧；
- 暴露超过 1080p 的格式产生大帧。

当前已改为 `streaming_maxpacket=3072`、移除 YUYV、限制到 1080p30、H265 支持 frame-based
f2、VENC 显式 `fps: 30:30`。主机侧优先选择 MJPEG（兼容性最好）或 H264/H265。

常见问题：

- **主机找不到 UVC**：`dmesg | grep -E 'uvc|configfs'` 查是否有
  `Unable to allocate streaming EP`；确认只创建一个 `uvc.gs6`，`usb0` 上 UVC + CDC-NCM
  已绑定且 UDC 有值。
- **找不到 `librkaiq.so`**：`RkLunch.sh` 已导出 `HOME=/oem`、
  `LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib` 和 `/oem/usr/bin` PATH。
- **USB 网络丢失**：板端执行
  `rm -f /tmp/.usb_config; /etc/init.d/S50usbdevice restart` 恢复默认 CDC-NCM+ADB。
- **无图像/出图异常**：确认 `/oem/usr/share/iqfiles/` 存在 SC3336 IQ 文件，
  `RkLunch.sh` 会执行 `/oem/usr/ko/insmod_ko.sh` 加载驱动和 IQ。

## 4. 延迟与启动时延

板端实测（打开 `/tmp/uvc_use_time` 调试开关）：

- 编码帧 PTS → UVC 队列：MJPEG/H264 1080p 约 38–50ms；
- USB STREAMON → 首帧：约 35–41ms；
- 主机 V4L2 抓流稳定 30fps，1080p MJPEG/H264/HEVC 均可解码。

已修复的延迟/稳定性问题：

- 事件线程改为 `select()` 等 V4L2 事件 + wake pipe，不再用 `usleep` 空转或阻塞编码线程；
- 收到 STREAMON 立即 `REQBUFS` + `STREAMON`，不等首帧编码完成；
- 编码 buffer 在主机 DQBUF 后才释放/归还 VENC，去掉每帧 2MB dummy buffer `memset`；
- VENC `buf_cnt` 从 2 降到 1，减少一帧流水线缓存；
- 修复 `VIDIOC_DQEVENT` 返回 `ENOENT` 的误报、descriptor 查找错误、关闭时
  `vbuf_info` 泄漏；
- 内核 UVC gadget 跟踪 request 是否入队，STREAMOFF 只对真正在 UDC 中的 request
  `usb_ep_dequeue`，避免 64 个未入队 request 刷 `dwc3 ... was not queued`。

**不要去掉 `camera_control_stop()` 中的 ISP deinit/init**：ISP 保持运行不重置时，下一次
`RK_MPI_VI_EnableChn` 会卡约 1 秒；保留重置时 STREAMON→首帧约 40ms。

MPP 参考见 Rockchip MPP 开发文档；当前 VI→VPSS→VENC 走 MPI 绑定，输入无需 CPU 拷贝，
只有 VENC MB → UVC dummy buffer 和 dummy buffer → USB request 两处拷贝。1080p 码流仅
几十 KB/帧，板端延迟约 40–50ms，不需要为 `low_delay` 重写 VENC 调用层。

### 主机侧延迟

板子到主机的延迟远小于 1 秒；观感约 1 秒主要来自播放器缓存/解码队列。低延迟预览：

```bash
ffplay -fflags nobuffer -flags low_delay -probesize 32 -analyzeduration 0 \
  -f v4l2 -input_format mjpeg -video_size 1920x1080 -framerate 30 -i /dev/video0
```

VLC 3.0.23 默认可打开 H264，但不建议强行 `--live-caching=0 --clock-jitter=0
--clock-synchro=0`（容易出现 late video / buffer deadlock），优先用 ffplay/mpv 或保留默认
缓存。

## 5. 图像发暗 / 噪点大 / 颜色异常

现象：反复开关 UVC 后画面变暗、灰绿、噪点多；`/proc/rkisp-vir0` 中 `GAMMA_OUT`、
`CCM`、`LSC`、`AWBGAIN`、`BAY3D` 多为 `OFF`，`dmesg` 出现：

```text
rkisp-vir0: waiting on params stream on event timeout
rkisp rkisp-vir0: can not get first iq setting in stream on
```

根因：STREAMOFF 时在 VI/VENC 未停干净前触发 `camera_control_stop()`，下一个 STREAMON
与 3A 初始化并发，ISP 收不到首帧 IQ。当前修法：STREAMOFF 先同步
`uvc_control_streamoff()` 停 VI/VENC，再同步 `camera_control_stop()` 重置 3A/ISP，
完成后才允许下一次 STREAMON。

诊断（推流时）：

```bash
cat /proc/rkisp-vir0 | grep -E 'AWBGAIN|CCM|LSC|GAMMA_OUT|BAY3D|CPROC|HDRDRC|RAWAWB'
dmesg | grep -iE 'params stream|first iq|bay3d|MIPI drop'
grep -a -E 'sof disorder|stats disorder|AWB stats invalid' /tmp/app.log
```

正常时关键模块为 `ON(...)`；连续 6 次快速开关后仍应全部 `ON`，亮度一致。
SC3336 使用 `/oem/usr/share/iqfiles/sc3336_CMK-OT2119-PC1_30IRC-F16.json`，低照度/失焦会
放大噪点和模糊，不要仅凭暗室近摄判断 ISP 异常。

SPI NAND 在频繁启停/强杀应用后可能出现 SFC 超时与 UBIFS 只读；避免 `kill -9` 和循环
重建 pipeline，并参考 [pitfalls.md](pitfalls.md) 的 SFC 条目。
