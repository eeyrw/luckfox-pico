# Luckfox Pico SDK 开发文档索引

当前示例环境：RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot。

## 开始使用

```bash
./build.sh lunch      # 选择板级、启动介质、rootfs
./build.sh all        # 完整编译；产物在 output/image/
```

- 首次编译、产物说明、烧写和按修改内容增量重建见 [build-and-flash.md](build-and-flash.md)。
- 不重新烧写、在线更新内核/rootfs 及进入 Loader 见 [debug-update.md](debug-update.md)。

## 配置与移植

- [板级配置文件速查](config-files-reference.md)：各层文件、16 个组合、生成配置、patch/overlay 位置。
- [新增一块板：SDK 移植与配置指南](porting-new-board.md)：完整新板/新介质/新功能移植步骤。
- [设备树与设备树 Overlay](device-tree-overlay.md)：DTS/DTSI、运行时 DTBO。
- [修改内核 defconfig](kernel-defconfig.md)
- [PREEMPT_RT 实时内核移植与验证](preempt-rt.md)
- [修改 Buildroot defconfig](buildroot-defconfig.md)
- [板级/打包流程与输出目录](build-flow.md)：阶段输入/输出、输出树、stage stamp。
- [project/ 目录说明](project-layout.md)
- [应用方案 solution 与 BoardConfig 组合](application-profiles.md)：跨 kernel/DTS/模块/overlay 的方案目录与当前边界
- [`oem` 分区与 `/oem` 目录说明](oem-notes.md)：OEM 含义、实测占用、保留决定与后续简化顺序
- [sysdrv/ 目录说明](sysdrv-layout.md)
- [media/ 媒体 SDK 说明](../media/README.md)：组件、Buildroot 依赖边界与输出

## 应用与驱动调试

- [用户态应用说明](applications.md)：应用包、独立构建/部署、归档列表。
- [uvc_app_tiny 试跑指南](uvc-app.md)：UVC 运行、主机验证、延迟/画质排查。
- [摄像头链路 / ISP / MPP 调研](camera-isp-mpp-notes.md)
- [音频栈、波束形成/AI 降噪与 ALSA 说明](audio-notes.md)
- [外部 I2S DAC（PCM5102A）研究与接入步骤](external-i2s-dac-pcm5102.md)
- [FluidSynth 实时合成器（fluidsynth_rt）移植与 RT 测试](fluidsynth-rt.md)
- [RKIVE / RVE 调研与超时排查](ive-rve-notes.md)
- [rk_smart_door 调研与当前平台可行性分析](rk-smart-door.md)
- [rootfs / oem / userdata 组装说明](build-flow.md#392-rootfs-组装与-oem)
- [`oem` 分区与 `/oem` 目录说明](oem-notes.md)：OEM 定义、当前内容、实测占用和保留决定
- [踩坑记录](pitfalls.md)
- [Buildroot 体积分析工具](buildroot-size-profile.md)

## 记录

- [工程整理 Backlog](backlog.md)
