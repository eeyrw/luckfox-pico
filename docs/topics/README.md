# 专题研究

这里收录具体功能或硬件的深入调研、移植记录和实测数据。它们不是入门必读，通常在你需要
做对应功能时再查阅。每个专题相互独立，不需要按顺序阅读。

| 专题 | 内容 | 适合什么时候看 |
| --- | --- | --- |
| [UVC 应用试跑指南](uvc-app.md) | UVC/CDC-NCM/ADB 复合设备、主机验证、延迟和画质排查、RVE 直方图与实时相机效果 | 第一次运行/调试默认 UVC 应用 |
| [WebRTC 浏览器实时摄像头](webrtc-camera.md) | UVC solution 内置 `rk_webrtc` + `rk_mpi_uvc` 共享编码，开启自启并与 USB UVC 同时使用；Chrome 直接打开接收 H.264，含信令/码率切换/实测/排错 | 想让 PC 浏览器直接看摄像头画面或与 UVC 并发 |
| [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md) | 摄像头数据流、ISP/MPP/RGA 能力、SC3336 分辨率/曝光/增益调研 | 改摄像头、画质或图像处理 |
| [音频栈与 ALSA](audio.md) | ALSA/内部 codec、波束形成、AI 降噪现状与测试 | 做音频录音/播放/降噪 |
| [外部 I2S DAC（PCM5102A）](external-i2s-pcm5102.md) | 外部 I2S DAC 硬件接线、设备树和内核配置 | 想接外部 DAC，替换内部 codec |
| [PREEMPT_RT 实时内核](preempt-rt.md) | RT 补丁选择、ARM32 单核适配和验证数据 | 需要实时延迟保证 |
| [FluidSynth 实时合成器](fluidsynth-rt.md) | `fluidsynth_rt` 移植、部署、性能和 RT 测试 | 运行/优化 MIDI 实时合成 |
| [RKIVE / RVE 调研与实测](ive-rve.md) | RVE 硬件/驱动接口、HIST/object tracking/25 项其他算子 demo 实测和早期超时排查记录 | 做视觉硬件加速或排查 RVE 调用 |
| [rk_smart_door 调研](rk-smart-door.md) | Smart Door demo 结构、硬件依赖和平台可行性 | 考虑移植 Smart Door 方案 |
| [双 ST7565 192×64 LCD 调试记录（已放弃）](st7565-dual-lcd.md) | 双控制器 COG 屏接线、DRM 驱动、初始化/寻址、pattern 测试、ST7565 命令差异与放弃原因 | 复用到类似屏幕或查看 ST7565 调试踩坑 |
| [4.2" 300×400 ST7305 反射屏接入与待办](st7305-lcd.md) | ST7305 驱动/DTS/feature/TE 接线、已完成软件验证、当前构建状态和屏幕到货后的测试待办 | 继续接入/调试 ST7305 屏幕前 |
| [ST7305 DRM 驱动代码导读（初学者版）](st7305-driver-code-guide.md) | 从 DRM/SPI/1bpp 基础概念出发，逐段解释 probe、面板 descriptor、初始化、刷新、像素打包、TE、dither 和调试方法 | 第一次阅读或修改 ST7305 驱动代码 |
| [RV1106 U-Boot 2017.09 启动流程与当前行为](uboot-rv1106.md) | idblock/SPL/U-Boot FIT 启动链、EVB DTB 与内核 DTB 切换、envf/分区、boot_fit、bootargs 合并和烧写入口 | 调试 U-Boot 启动、修改 U-Boot 配置/DTS 或排查启动参数来源 |
| [自定义 Bootloader、FIT 与直接启动 Linux 调研](custom-boot.md) | 保留 vendor SPL 的最小样例、硬编码项来源、FIT/update.img 打包边界、BOOT/SPL 直接启动 Linux、Thunder Boot 用法与恢复记录 | 学习裸机启动、替换 U-Boot/FIT、启用 Thunder Boot 或核对寄存器来源 |

使用专题文档时的建议：

1. 先看每篇开头的“结论/适用范围”，确认和你的硬件/软件版本一致；
2. 文中会引用 [入门指南](../getting-started/README.md)、[配置系统](../customization/configuration.md)
   和 [常见问题与排错](../reference/troubleshooting.md)，先熟悉这些通用流程；
3. 专题里的实验性结论会写日期和实测条件，不要默认适用于所有板型。

返回 [文档首页](../README.md)。
