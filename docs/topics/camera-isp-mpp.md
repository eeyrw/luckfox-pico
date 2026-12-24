# 摄像头链路、ISP、MPP 与 SC3336 调研记录

> **这篇讲什么**：摄像头从 sensor 到 ISP/VI/VPSS/VENC/UVC 的数据流，以及 ISP/MPP/RGA/OSD
> 能力、SC3336 分辨率和曝光/增益控制的调研记录。想先跑通 UVC 应用看
> [UVC 应用试跑指南](uvc-app.md)。

本文记录 2026-12 对 Luckfox Pico Pro Max（RV1106G3 + SC3336）摄像头链路、
ISP 能力、MPP 图像处理能力、sensor 分辨率和增益/曝光控制方式的调研结论。
与 UVC 调试、延迟和踩坑相关的操作说明见：

- [uvc_app_tiny 试跑指南](uvc-app.md)
- [踩坑记录](../reference/troubleshooting.md)
- [SoC 加速器选型与最佳实践](../reference/soc-acceleration-best-practices.md)

## 1. 当前板级配置概览

- 板子：RV1106G3，SPI NAND，Buildroot，SC3336 摄像头模组
- Sensor：SmartSens SC3336，`SC3336_CMK-OT2119-PC1_30IRC-F16`（3MP，1/2.8"）
- 内核驱动：`sysdrv/source/kernel/drivers/media/i2c/sc3336.c`
- IQ 文件：`/oem/usr/share/iqfiles/sc3336_CMK-OT2119-PC1_30IRC-F16.json`
- 应用：`project/solutions/uvc/app`，编译产物在 `output/boards/<board-id>/build/out/apps/uvc_app_tiny`（兼容路径 `output/out/apps/uvc_app_tiny`）
- USB gadget：`S50usbdevice` 管理，UVC 单个 `uvc.gs6` + CDC-NCM `ncm.gs0`
- UVC 暴露格式：
  - MJPEG：640x480 / 1280x720 / 1920x1080，30fps
  - H264：640x480 / 1280x720 / 1920x1080，30fps
  - H265：640x480 / 1280x720 / 1920x1080，30fps
  - 不再暴露 YUYV raw 格式

## 2. 摄像头到主机 UVC 的完整数据流

```text
SC3336（I2C4@0x30 控制，24MHz XVCLK）
  │ 2-lane MIPI CSI D-PHY，约 510Mbps/lane
  │ 原生读出：2304x1296@30fps，10-bit Bayer（SBGGR10_1X10）
  ▼
csi2_dphy0
  ▼
mipi0_csi2
  ▼
rkcif-mipi-lvds
  ▼
rkisp-vir0（RV1106 ISP3.2）
  │ RKAIQ 进程内 3A：AE / AWB / 其他算法
  │ ISP 硬件模块：DPCC / BLS(BLC) / LSC / CCM / GAMMA_OUT /
  │               CPROC / HDRDRC / BAY3D / AWBGAIN / RAWAWB / GAIN
  │ 2304x1296 通过 ISP selfpath crop/scale 成目标分辨率 NV12
  ▼
MPP VI（pipe0 / chn1）
  │ RK_MPI_SYS_Bind，内核态 buffer 直连，无 CPU 拷贝
  ▼
MPP VPSS（group0 / chn0，NV12）
  │ RK_MPI_SYS_Bind，无 CPU 拷贝
  ▼
MPP VENC（chn1）
  │ 根据 UVC 协商格式编码为 MJPEG / H264 / H265
  │ 当前配置 venc buf_cnt=1
  ▼
用户态 rk_mpi_uvc
  ├─ uvcProcessThread（编码线程）
  │   RK_MPI_VENC_GetStream() 取 VENC_STREAM_S
  │   把 pMbBlk/fd/size/PTS 保存到 uvc_buffer 描述符
  │   推入 read 队列并写 wake pipe 通知 gadget 线程
  │
  └─ uvc_gadget 线程（/dev/video21）
      1. V4L2 DQBUF 已完成发送的输出 buffer
         → RK_MPI_VENC_ReleaseStream() 释放 VENC MB
         → 把描述符归还 write 空闲队列
      2. 从 read 队列取一帧
      3. memcpy 码流到用户态 dummy_buf（UVC USERPTR）
      4. VIDIOC_QBUF 交给内核 UVC gadget
  ▼
内核 f_uvc / uvc_video.c
  │ 把 dummy_buf 拷入 USB request（streaming_maxpacket=3072）
  │ 加 UVC payload header（FID / EOF）
  │ 通过 isochronous EP 排队到 DWC3 UDC
  ▼
DWC3 USB2 High-Speed
  ▼
主机 xHCI → uvcvideo → /dev/video0
  ▼
主机应用（VLC / ffmpeg / ffplay / mpv 等）
```

### 2.1 控制面和数据面

- **控制面**：主机 UVC Probe/Commit/StreamOn/StreamOff 请求经 USB 控制端点
  进入 `f_uvc`，转成 V4L2 事件发送到板端 `/dev/video21`，由
  `uvc_gadget_main` 的事件循环处理。
- **Commit**：确定格式/分辨率，`uvc_control_config()` 创建/配置
  VI/VPSS/VENC，并分配用户态 `uvc_buffer`。
- **StreamOn**：立即启动 V4L2 输出流（`REQBUFS` + `STREAMON`），随后启动
  VI/VPSS/VENC 和 `uvcProcessThread`。
- **StreamOff**：同步停止 VI/VENC 和编码线程，再同步重置 3A/ISP
  （`rk_isp_deinit` + `rk_isp_init`），最后停止 V4L2 输出流；原因和排查见
  [UVC 应用试跑指南](uvc-app.md#5-图像发暗--噪点大--颜色异常)。

### 2.2 缓冲深度和延迟

当前 `uvc_mpi_cfg.conf` 关键配置：

- `uvc_enable_vpss = on`
- VI `buf_cnt = 1`
- VPSS `buf_cnt = 1`
- VENC MJPEG/H264/H265 `buf_cnt = 1`
- VENC `fps = "30:30"`

因此 `uvc_process_config()` 返回给 UVC 的 buffer 数 `dev->nbufs = 2`
（当前实现为 venc buf_cnt + vpss buf_cnt），实际同时最多允许约 2 帧在途。

板端/主机延迟实测与低延迟优化记录见 [UVC 应用试跑指南](uvc-app.md#4-延迟与启动时延)。
CPU 拷贝点只有两处：

1. 用户态 `rk_mpi_uvc`：VENC MB 码流 → UVC `dummy_buf`
2. 内核 UVC gadget：`dummy_buf` → USB request buffer
   （理论可用 DMABUF + `uvc_zero_copy` 优化，目前未启用）

编码器、VPSS、ISP、VI 之间都走内核 buffer 绑定，没有 CPU YUV 拷贝。

### 2.3 当前编码配置细节

- MJPEG：`fixqp`，默认 qfactor 85；1280x720p30 用 80，1080p30 用 75
- H264：High profile，CBR，`fps 30:30`，配置里带 `force_idr`
- H265：CBR，`fps 30:30`，配置里带 `force_idr`
- 当前 `uvc_mpi_config.c` 对 `force_idr` 的解析会把启动时的 gop/bps 改成
  `force_idr` 的第一/第三字段（例如 `5:5:30000` 会在启动配置阶段产生
  `gop=5, bps=30000` 的日志）。`force_idr_cnt` 字段目前未被实际使用，
  这是一个遗留的代码问题：如果后续要恢复长 GOP/正常码率，需要一起整理。

### 2.4 3A/ISP 复位与画质问题（已修复）

此前 UVC STREAMOFF 顺序错误导致 `rkisp-vir0` 收不到首帧 IQ 参数、ISP 模块全部 `OFF`，
画面发暗/噪点大。修复后的同步顺序、实测结果、诊断命令及社区 BAY3D/GAMMA_OUT 参考
统一记录在 [UVC 应用试跑指南](uvc-app.md#5-图像发暗--噪点大--颜色异常) 与
[常见问题与排错](../reference/troubleshooting.md#14-uvc-重复启停后-isp-掉参数画面发暗)。

## 3. ISP 能力与 HDR 调研

### 3.1 RV1106G3 ISP 硬件规格

Rockchip 资料：

- RV1106/RV1103 使用 **ISP3.2**
- 支持 2-frame HDR / WDR：
  - MIPI CSI HDR 支持 virtual channel 模式、identification code 模式、
    line counter 模式
  - 硬件模块包含 **HDR-MGE**（2 帧合并）和 **HDR-DRC**（动态范围压缩/色调映射）
  - Rockchip 摄像头模组支持列表写 RV1106/1103 支持 **DOL/Staggered HDR
    2 Frames**；3-frame HDR 仅 RK3588/RV1126 等平台支持
- 画质模块：3A、LSC、3DNR(BAY3D)、2DNR、Sharpening、Dehaze、Gamma、
  CCM、LDCH 等
- RV1106G3 标称最高输入约 5MP@30 或 8MP@15（不同资料表述略有差异，
  以 5MP@30 作为保守上限；实际使用 2304x1296@30 远低于上限）

### 3.2 当前 SC3336 套件是否能开 HDR

**硬件 ISP 支持 2F HDR，但当前 SC3336 模组/驱动/IQ 不能直接启用。**

1. **Sensor**：SC3336 datasheet/flyer 标称 78dB 线性动态范围，没有片上
   DOL/Staggered HDR 模式；第三方 Sensor 选型表也把 SC3336 的 HDR 标为 No。
2. **内核驱动**：`sc3336.c` 的 `supported_modes[]` 只有两个
   `hdr_mode = NO_HDR` 模式，都是 2304x1296@25/30fps。
   `RKMODULE_SET_HDR_CFG` 找不到 HDR 模式会返回 `-EINVAL`。
3. **IQ 文件**：`sc3336_CMK-OT2119-PC1_30IRC-F16.json` 只有
   `main_scene normal / day` 一套 linear 场景；JSON 里虽然有
   `sensor_calib/CISTimeSet/Hdr` 等模板字段，但没有经过标定的 HDR 场景参数。
4. **应用配置**：`rkuvc.ini` 是 `hdr = close`、`wdr = close`；
   `rk_isp_init()` 使用 `RK_AIQ_WORKING_MODE_NORMAL`，不是
   `RK_AIQ_WORKING_MODE_ISP_HDR2`。

如果以后要做真 2F HDR，需要同时具备：

- 支持 DOL/Staggered 2 曝光输出的 sensor（双 virtual channel 或 line counter）
- 对应 Linux sensor 驱动的 HDR 模式/寄存器序列
- RV1106 ISP3.2 HDR 标定 IQ（HDR AE/AWB、MGE/DRC 参数）
- 应用把 `rkuvc.ini` 的 `hdr` 改为 `HDR2`，走
  `RK_AIQ_WORKING_MODE_ISP_HDR2`，并评估 HDR 下的分辨率、帧率（通常低于线性）
  和曝光同步限制

当前线性链路里 `HDRDRC` 仍可能参与普通 single-frame tone mapping，
但 `HDR-MGE` 的 2 帧合成不会工作。

## 4. SC3336 低分辨率输出调研

### 4.1 当前为什么 sensor 总是输出 2304x1296

UVC 暴露 640x480 / 1280x720 / 1920x1080，但这些是 **ISP/VPSS 输出分辨率**。
SC3336 始终按 2304x1296@30 全阵列读出，再由 ISP selfpath 做 crop/scale。
原因是当前 Rockchip 5.10 `sc3336.c` 只有：

- `sc3336_linear_10_2304x1296_30fps_regs`，`hdr_mode = NO_HDR`，24MHz xvclk
- `sc3336_linear_10_2304x1296_25fps_regs`，`hdr_mode = NO_HDR`，27MHz xvclk

`sc3336_set_fmt()` 只会在这两个同分辨率模式中做最近匹配，无法选到低分辨率。

### 4.2 公开资料里 SC3336 的低分辨率模式

- Ingenic T31 SDK 的 SC3336 sensor 驱动包含：
  - 2304x1296@30fps MIPI
  - 1920x1080@30fps MIPI（窗口裁剪）
  - 1152x648 binning MIPI
- Rockchip 的 `sc3336p.c`（注意是 SC3336P，不是当前 SC3336）包含：
  - 2304x1296@30fps
  - 1152x648@60fps
- SC3336 sensor 本身有有效阵列 2312x1304，输出窗口寄存器可裁剪
  （`0x3200~0x320b` 等）；1152x648 模式通常通过 binning 降采样。

### 4.3 在 Linux 驱动中增加低分辨率模式的考虑

可在 `sc3336.c` 增加新的 `struct sc3336_mode` 和寄存器表，但要注意：

1. **1920x1080 模式是 sensor 侧 crop**
   - 会裁掉约 16.7% 的水平和垂直视野；
   - 如果保持当前广角 FOV，建议 1080p/720p 继续用 2304x1296 全读出
     + ISP downscale。
2. **1152x648 binning 模式**
   - 适合 640x480 输出，可降低 MIPI 输入、ISP 和 DDR 负载；
   - 720p/1080p 从 1152x648 放大画质会明显下降，不适合。
3. **IQ 标定一致性**
   - 当前 IQ 文件 `sensor_calib.resolution` 是 2304x1296；
   - LSC 网格、CCM/AWB、降噪等标定按该分辨率生成；
   - 改 sensor 输出分辨率后需要验证或重新标定 IQ，否则可能颜色/暗角/噪点变差。
4. **帧率/时序配置**
   - 新模式要配套 `hts_def`、`vts_def`、`xvclk_freq`、`link_freq_idx`、
     `bus_fmt`、`reg_list`、曝光上限（`VTS-8`）；
   - 若需要超过 30fps，还要确认 RV1106 VI/ISP/VENC 与 USB 带宽是否支持。
5. **HDR 不会因此获得**
   - SC3336 没有 HDR 输出模式；降低分辨率不改变 HDR 能力。
6. **MIPI 带宽当前不是瓶颈**
   - 2304x1296@30 10-bit 2-lane 约 510Mbps/lane，低于 MIPI 1Gbps/lane
     推荐上限；降低 sensor 分辨率主要收益是降低 ISP 输入/DDR 带宽/功耗，
     而不是给 USB 输出腾带宽。

## 5. 模拟增益和曝光控制调研

### 5.1 控制链路

传感器增益/曝光不是 `rk_mpi_uvc` 直接写 I2C，而是：

```text
RKAIQ AE（在 rk_mpi_uvc 进程内）
  → V4L2 subdev control
    （V4L2_CID_EXPOSURE / V4L2_CID_ANALOGUE_GAIN / V4L2_CID_VBLANK）
  → 内核 sc3336.c: sc3336_set_ctrl()
  → i2c_transfer() 写 SC3336 寄存器
```

驱动在 `sc3336_set_ctrl()` 中只有在
`pm_runtime_get_if_in_use(&client->dev)` 为真时才写 I2C：

- 已开流：AE 每次控制更新立即写 sensor；
- 未开流：控制值缓存在 V4L2 ctrl handler，`__sc3336_start_stream()` 中
  通过 `__v4l2_ctrl_handler_setup()` 重新下发。

### 5.2 曝光寄存器

- `V4L2_CID_EXPOSURE` → `sc3336_set_ctrl()` 写 3 个寄存器：
  - `0x3e00`：曝光高 4 bit（`SC3336_FETCH_EXP_H`）
  - `0x3e01`：曝光中间 8 bit（`SC3336_FETCH_EXP_M`）
  - `0x3e02`：曝光低 4 bit 放到高半字节（`SC3336_FETCH_EXP_L`）
- 驱动暴露的曝光范围是 `SC3336_EXPOSURE_MIN=1` 到
  `VTS - 8`（`sc3336_initialize_controls()`），以行为单位；
- 30fps 模式 `vts_def = 0x550 = 1360` 行，最大曝光约 `1352` 行；
- `V4L2_CID_VBLANK` 会写 `0x320e`（VTS_H）/ `0x320f`（VTS_L），并动态
  更新最大曝光范围；
- `sc3336_modify_fps_info()` 用 `cur_vts` 更新内部帧率信息；
- 其他相关控制：
  - `V4L2_CID_HFLIP` / `VFLIP` → 读改写 `0x3221`
  - `V4L2_CID_TEST_PATTERN` → `0x4501` bit3
  - `V4L2_CID_HBLANK` 只读

### 5.3 增益寄存器与映射

`V4L2_CID_ANALOGUE_GAIN` 的控制范围：

```text
SC3336_GAIN_MIN = 0x0080
SC3336_GAIN_MAX = 99614   // 约 48.64 * 16 * 128，即约 778x
```

`sc3336_set_gain_reg()` 的映射：

- 控制值先换算 `gain_factor = gain * 1000 / 128`；
- 模拟 coarse gain 写 `0x3e09`，按增益档位：
  - `0x00`（<1.52x）
  - `0x40`（1.52x 档）
  - `0x48`（3.04x 档）
  - `0x49`（6.08x 档）
  - `0x4b`（12.16x 档）
  - `0x4f`（24.32x 档）
  - `0x5f`（48.64x 模拟上限）
- 超过 48.64x 后使用数字增益：
  - `0x3e06`：粗数字增益（0x00/0x01/0x03/0x07）
  - `0x3e07`：细数字增益（8-bit 整数，按增益因子计算）
  - 数字增益最高约 16x，总增益约 778x

所以回答“模拟增益是不是 I2C 实时改的”：**是**，但同一个
`V4L2_CID_ANALOGUE_GAIN` 控制会在模拟增益达到上限后自动叠加数字增益，
数字增益也通过同一路径写 I2C。

### 5.4 当前自动曝光策略

当前 `rkuvc.ini`：

```ini
[isp.0.exposure]
exposure_mode = auto
gain_mode = auto
auto_exposure_enabled = 1
audo_gain_enabled = 1
exposure_time = 1/6
exposure_gain = 1
```

但当前应用启动流程：

```c
rk_isp_init()
  -> sample_common_isp_init()
  -> rk_aiq_uapi2_sysctl_prepare()
  -> rk_aiq_uapi2_sysctl_start()
  -> rk_isp_set_from_ini()
```

`rk_isp_set_from_ini()` 目前只调用 `rk_isp_set_frame_rate()`（其余对比度、
亮度、曝光等调用被注释）。`rk_isp_set_frame_rate()` 内部：

```c
rk_aiq_user_api2_ae_getExpSwAttr(ctx, &expSwAttr);
expSwAttr.stAuto.stFrmRate.isFpsFix = true;
expSwAttr.stAuto.stFrmRate.FpsValue = 30;
rk_aiq_user_api2_ae_setExpSwAttr(ctx, expSwAttr);
```

因此当前实际行为是：

- RKAIQ 使用 IQ JSON 的自动 AE/AWB 参数；
- AE 根据 ISP 的 AE 统计值实时计算曝光时间和增益；
- 固定 30fps，曝光受 VTS 约束；
- `rkuvc.ini` 里的 `exposure_time = 1/6`、`exposure_gain = 1` 目前没有下发；
- 主机侧 `v4l2-ctl --list-ctrls` 当前只看到 `auto_exposure`（Auto Mode）和
  `brightness`，曝光时间/增益没有完整暴露为 UVC 控制项。

### 5.5 手动/固定曝光接口

`project/solutions/uvc/app/uvc_app/isp/isp.c` 已有 API：

```c
rk_isp_set_exposure_mode(0, "auto" | "manual");
rk_isp_set_gain_mode(0, "auto" | "manual");
rk_isp_set_exposure_time(0, "1/30");   // 字符串，单位秒，支持分数
rk_isp_set_exposure_gain(0, value);    // 增益倍数字符串/数值
```

`camera_pu_control.c` 里也有 UVC 映射：

- `video_record_set_exposure_time()`
- `video_record_set_ae_mode()`
- `video_record_set_gain()`
- `video_record_set_white_balance_temperature*()`
- `video_record_set_frequency_mode()`

但当前：

- 未接入 `rkuvc.ini` 初始化；
- UVC 描述符/控制处理只暴露了部分控制项，没有暴露出完整的曝光时间/增益；
- 手动曝光时间不能超过 `VTS-8` 行，否则驱动会钳到最大；
- 若希望固定曝光/ISO，可把上述接口接到配置或 UVC control，并注意
  `exposure_time` 是秒值（如 `1/30`），不要误用 `rkuvc.ini` 里的 `1/6`
  （30fps 下超过帧周期，仅作为模板值）。

## 6. MPP / RGA / OSD / ISP 图像特效能力

### 6.1 MPP 编码器本身

`MPP`（RK `librockit` / `librockchip_mpp` + 内核 `mpp_vcodec`）主要负责：

- H.264 / H.265 / MJPEG 硬件编码
- 码率控制（CBR/VBR/AVBR/FIXQP 等）
- GOP、ROI、QP map、帧率转换
- 镜像/旋转（VENC 属性）
- 输出码流 MB buffer

它不是通用 GPU 或滤镜库，**不提供**漫画、素描、边缘检测、卷积模糊等
像素级艺术滤镜。

### 6.2 ISP / RKAIQ 能做的基础效果

ISP/RKAIQ 是最适合做实时效果的地方（无用户态帧拷贝）：

`isp.c` 已封装一批接口：

- 亮度/对比度/饱和度/色相/锐度
- 2D/3D 降噪（`noise_reduce_mode`、`spatial_denoise_level`、
  `temporal_denoise_level`）
- 灰度/黑白（`gray_scale_mode`）
- 去雾（`dehaze`）
- 背光/过曝控制（`blc_region`、`hlc`、`hdr_level`、
  `dark_boost_level`）
- 镜头畸变校正（`distortion_correction`、`ldch_level`、`fec_level`）
- 白平衡风格/色温、电源频率防闪烁、镜像/翻转
- 曝光/增益/自动曝光切换

注意：当前只有部分通过 UVC PU 接到主机控制（主机只看到
`brightness`/`auto_exposure` 等），且 `rkuvc.ini` 的 adjustment 参数
除 `fps` 外尚未自动下发；需要在初始化或 UVC handler 里接上才会实际生效。

### 6.3 VPSS / OSD(RGN)

`osd.c` / `uvc_rve_effect.cpp` 使用 `RK_MPI_RGN` 在 VENC 通道叠加 RGBA 图层：

- 支持人脸框、固定/动态统计直方图面板、logo/图片水印、实时 RVE 风格化画面；
- 文本/时间水印需要 CPU 把文字渲染成 RGBA bitmap 后更新 RGN canvas；
- 当前 UVC solution 的 `uvc_mpi_cfg.conf` 中 `osd_cfg.enable` 为 `on`，
  `rve_stats_enable` 为 `on`；`rve_effect` 默认 `off`（开启后会取代 face/stats OSD）；
- RV1106 vendor RGN 的大画布/layer 限制：`u32Layer` 0..7，720p 用 2×2
  `640×368` tile，1080p 用 2×2 `960×544` tile（9 个小 tile 不生效）；
  `RK_FMT_RGBA8888` 在该路径的 `uint32` 字节序是 `0xAABBGGRR`
  （`0xFF000000 | B<<16 | G<<8 | R`），灰度看不出来、彩色会红蓝互换；
- 多 tile 更新先准备全部 canvas 再连续 `UpdateCanvas`，只更新内容变化的 tile，
  固定小面板用独立小 region；详见
  [SoC 加速器最佳实践 §10.9](../reference/soc-acceleration-best-practices.md#10-各加速单元编程要点详解) 和
  [UVC 试跑指南 §4.1–4.3](uvc-app.md)。

### 6.4 VPSS / VENC 几何处理

- VPSS：缩放、裁剪、帧率转换、通道输出
- VENC：`enMirror`、`rotation` 等属性，当前配置里 `mirror=0`、`rotation=0`
- ROI/QP：`RK_MPI_VENC_SetRoiAttr()`、QpMap
- 这些适合构图/编码优化，不是风格滤镜

### 6.5 RGA

板子带 `librga`，可做：

- 缩放、裁剪、旋转、镜像
- YUV/RGB 格式转换
- Alpha 混合、图层叠加、简单合成

RGA 不适合复杂逐像素滤镜（例如强卷积、风格化、任意 256 项 LUT 调色板），
复杂效果需要 RVE（小图）+ CPU 调色板或 NPU 模型。当前 RGA 尚未直接接入 UVC
主链路；库/驱动已随固件提供，接入前按
[SoC 加速器最佳实践 §10.6](../reference/soc-acceleration-best-practices.md#10-各加速单元编程要点详解)
做格式/stride/im2d 状态码（`IM_STATUS_SUCCESS=1`）和 CMA 验证。

### 6.6 RKIVE / RVE

RV1106 带独立的 RKIVE（Rockchip Intelligent Video Engine，节点 `rve@ffad0000`），
SDK 中有 `librve`、`RK_MPI_IVE_*` API 和内核 `rve` 驱动。2026-12-24 在 Pro Max
当前 UVC 固件（非 RT `5.10.160 #13`）上实测：

- `rk_rve_sample_test` 的 HIST 样例多次通过（`pu32Hist[0] = 256`）；
- object tracking 路径的 `STCandiCorner`、`STCorner`、`NCC` 连续运行成功，
  中断计数和 `total_int_cnt` 正常递增，`pd_ref = 0`，无 timeout。

因此 **RVE 当前可用**，不再沿用 2026-12-22 旧固件上“所有算子超时、不可用”的
旧结论。运行前注意设置 `LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib`
（或 `source /etc/profile.d/RkEnv.sh`），否则会报 `can't load library
'librockit.so'`。后续 2026-12-24 又用 `project/app/rve_demo` 实测 DMA/Filter/
Thresh/Morph/Map/OrdStat/LBP/Integral/EqualizeHist/CSC/Canny/MagAndAng/SAD/
Logic/Add/Sub/8BitTo8Bit/NCC/CCL 共 25 项通过，并接入 VI 小通道 + RVE Hist
统计面板和实时相机风格化效果（sketch/neon/comic/thermal/dream）；只读 Y 平面、
零拷贝输入、cache flush 和 spec/枚举差异见
[SoC 加速器最佳实践 §10.7](../reference/soc-acceleration-best-practices.md#10-各加速单元编程要点详解)
与 [RKIVE / RVE 调研与实测记录](ive-rve.md)。GMM/GMM2/LK 光流/Pyramid/
MatchBgModel/NormGrad 等仍待逐项验证。

## 7. 调研来源

### 官方/驱动源码

- Rockchip RV1106 Datasheet（ISP3.2、5MP、HDR 2 帧、3A/LSC/3DNR 等）
- Rockchip camera module support list：
  <https://redmine.rock-chips.com/projects/rockchip_camera_module_support_list>
  （RV1106/1103：ISP3.2，HDR 2 Frames DOL/Staggered；3F 仅 RV1126/RK3588 等）
- Rockchip MPP 开发文档：
  <https://github.com/rockchip-linux/mpp/blob/develop/doc/Rockchip_Developer_Guide_MPP_CN.md>
  （`base:low_delay`、编码器输入零拷贝、输出 MB/Task、码率模式等）
- Linux `sc3336.c`：
  <https://github.com/rockchip-linux/kernel/blob/develop-6.1/drivers/media/i2c/sc3336.c>
- Linux `sc3336p.c`（含 1152x648@60 模式）：
  <https://github.com/rockchip-linux/kernel/blob/develop-6.1/drivers/media/i2c/sc3336p.c>
- 本仓库内核 DTS 摄像头链路：
  `project/boards/rv1106/luckfox-pico-pro-max/dts/rv1106-luckfox-pico-pro-max-ipc.dtsi`
- Luckfox 官方 GStreamer/CSI 示例与 `rk_mpi_vi`/`rk_mpi_vpss`/`rk_mpi_venc`
  头文件：`output/boards/<board-id>/build/work/media/include/`

### SC3336 资料

- SmartSens SC3336 产品 Flyer（2304x1296@30、10-bit RAW、78dB 线性动态范围、
  1/2.8"、MIPI 1/2 lane）：
  <https://smartsens.oss-cn-beijing.aliyuncs.com/web/products/SC3336_V2.0.pdf>
- Ingenic SDK SC3336 驱动（含 1920x1080 和 1152x648 binning 模式寄存器表）：
  <https://raw.githubusercontent.com/thingino/ingenic-sdk/c2a8f9bc2e358388e0e7744e7e94875e226e6430/3.10.14/sensor-src/t31/sc3336.c>
- SC3336 规格汇总（sensor 无 HDR、卷帘快门、78dB 线性 DR 等参考）：
  <https://pdapply.com/archives/sc3336>
  <https://www.camemaker.com/shop/sc3336-smartsens-sc3336-3mp-dsi-2-rolling-30fps-1995>

### 社区排障参考

- `ashbmstu/luckfox-pico-webcam`：
  - troubleshooting：
    <https://github.com/ashbmstu/luckfox-pico-webcam/blob/main/docs/troubleshooting.md>
    （BAY3D 被关闭导致噪点、GAMMA_OUT 在多次 pipeline 重建后丢失）
  - roadmap：
    <https://github.com/ashbmstu/luckfox-pico-webcam/blob/main/docs/roadmap.md>
    （WP7/WP8 及重建 pipeline 的资源问题）
- Luckfox 论坛/Issue：
  - SC3336 IQ 文件与 overexposure/backlight 配置讨论
  - RV1106 RV1103 ISP3.2 2F HDR/WDR 说明

## 8. 当前状态的总结与后续可做项

已完成/确认：

- [x] VI→VPSS→VENC 全硬件绑定，无用户态 YUV 拷贝
- [x] UVC 异步事件/低延迟重构，STREAMON→首帧约 35–41ms
- [x] 3A/ISP 同步复位修复，连续启停后 ISP 模块保持 ON，画质不再掉
- [x] SFC/UBIFS 稳定化：`rockchip,sfc-no-dma` + SPI NAND 50MHz
- [x] 确认 RV1106 ISP3.2 支持 2F HDR，但当前 SC3336 线性 sensor/IQ 不支持
- [x] 确认 SC3336 可做低分辨率 sensor 模式，但当前 Linux 驱动未实现
- [x] 确认 sensor 模拟/数字增益与曝光通过 RKAIQ→V4L2→I2C 实时控制

后续可做（按需）：

- [ ] 接上 `rkuvc.ini` 的 ISP adjustment/曝光参数，或暴露更多 UVC PU 控制
- [ ] 增加手动曝光/固定 ISO 接口（AE/AWB 手动 switch + 参数配置）
- [ ] 增加 UVC 分辨率与 sensor mode 联动：
  - 480p 使用 1152x648 binning（需移植并验证 IQ）
  - 1080p/720p 保持 2304x1296 全读出 + ISP 缩放以保留 FOV
- [ ] 启用 OSD/时间水印或 logo（当前 `osd_cfg.enable=off`）
- [ ] 视需要添加 RGA 旋转/合成；复杂滤镜用 NPU 或 CPU 降分辨率实现
- [ ] 如需 HDR，更换支持 DOL/Staggered 2F 的 sensor 并补驱动/IQ/工作模式

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
